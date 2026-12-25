//! Streaming large-file log indexer, line-range reader, filter/exporter, and random-access Hex viewer.
//! Inspired by UltraEdit's disk-based multi-GB file engine and EverEdit 5's encoding auto-detection.
//! Uses zero extra third-party crates beyond std + existing `encoding_rs` and `hex`.

use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{BufRead, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Instant, SystemTime};

use encoding_rs::{Encoding, GB18030, UTF_16BE, UTF_16LE, UTF_8, WINDOWS_1252};
use serde::{Deserialize, Serialize};

const CHECKPOINT_STRIDE: usize = 2_000;
const SCAN_BUF_SIZE: usize = 128 * 1024;
const MAX_READ_LINES: usize = 1_000;
const MAX_FILTER_PREVIEW: usize = 2_000;
const MAX_HEX_SLICE: usize = 4_096;
const MAX_CACHED_FILES: usize = 8;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogLineRow {
    pub line_no: usize,
    pub text: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogFileMeta {
    pub path: String,
    pub file_name: String,
    pub size_bytes: u64,
    pub total_lines: usize,
    pub charset: String,
    pub charset_label: String,
    pub is_binary_hint: bool,
    pub preview_lines: Vec<LogLineRow>,
    pub scan_ms: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogLinesPage {
    pub path: String,
    pub start_line: usize,
    pub total_lines: usize,
    pub charset: String,
    pub lines: Vec<LogLineRow>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LogFilterRequest {
    pub path: String,
    pub query: String,
    pub forced_charset: Option<String>,
    pub case_sensitive: Option<bool>,
    pub invert_match: Option<bool>,
    pub max_preview: Option<usize>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogFilterResult {
    pub path: String,
    pub total_scanned: usize,
    pub total_matched: usize,
    pub truncated: bool,
    pub matches: Vec<LogLineRow>,
    pub elapsed_ms: u64,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LogExportRequest {
    pub path: String,
    pub output_path: Option<String>,
    pub query: String,
    pub forced_charset: Option<String>,
    pub case_sensitive: Option<bool>,
    pub invert_match: Option<bool>,
    pub include_line_numbers: Option<bool>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogExportResult {
    pub output_path: String,
    pub matched_lines: usize,
    pub bytes_written: u64,
    pub elapsed_ms: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogHexSlice {
    pub path: String,
    pub file_size: u64,
    pub offset: u64,
    pub length: usize,
    pub raw_hex: String,
    pub utf8_preview: String,
    pub gbk_preview: String,
}

#[derive(Debug, Clone)]
struct CachedIndex {
    size_bytes: u64,
    modified: Option<SystemTime>,
    total_lines: usize,
    charset: String,
    /// Byte offset of line `i * CHECKPOINT_STRIDE + 1` (1-based line numbers).
    checkpoints: Vec<u64>,
    is_utf16: bool,
    last_used: Instant,
}

fn index_cache() -> &'static Mutex<HashMap<String, CachedIndex>> {
    static CACHE: OnceLock<Mutex<HashMap<String, CachedIndex>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn charset_label(cs: &str) -> &'static str {
    match cs {
        "utf-8" => "UTF-8",
        "utf-8-bom" => "UTF-8 BOM",
        "utf-16le" => "UTF-16 LE",
        "utf-16be" => "UTF-16 BE",
        "gb18030" => "GBK / GB18030",
        "iso-8859-1" => "Latin-1",
        _ => "UTF-8",
    }
}

fn normalize_charset(raw: &str) -> String {
    let s = raw.trim().to_ascii_lowercase().replace('_', "-");
    match s.as_str() {
        "utf8" | "utf-8" => "utf-8".to_string(),
        "utf-8-bom" => "utf-8-bom".to_string(),
        "gbk" | "gb2312" | "gb-2312" | "gb18030" | "gb-18030" | "cp936" => "gb18030".to_string(),
        "utf16le" | "utf-16le" => "utf-16le".to_string(),
        "utf16be" | "utf-16be" => "utf-16be".to_string(),
        "latin1" | "latin-1" | "iso-8859-1" => "iso-8859-1".to_string(),
        _ => "utf-8".to_string(),
    }
}

fn encoding_for(cs: &str) -> &'static Encoding {
    match cs {
        "utf-16le" => UTF_16LE,
        "utf-16be" => UTF_16BE,
        "gb18030" => GB18030,
        "iso-8859-1" => WINDOWS_1252,
        _ => UTF_8,
    }
}

pub fn detect_bytes_charset(sample: &[u8]) -> (String, bool) {
    if sample.is_empty() {
        return ("utf-8".to_string(), false);
    }
    if sample.len() >= 3 && sample[0] == 0xEF && sample[1] == 0xBB && sample[2] == 0xBF {
        return ("utf-8-bom".to_string(), false);
    }
    if sample.len() >= 2 && sample[0] == 0xFF && sample[1] == 0xFE {
        return ("utf-16le".to_string(), false);
    }
    if sample.len() >= 2 && sample[0] == 0xFE && sample[1] == 0xFF {
        return ("utf-16be".to_string(), false);
    }

    // Check binary heuristic (NUL bytes without UTF-16 pattern)
    let nul_count = sample.iter().filter(|&&b| b == 0).count();
    let is_binary = nul_count > 0 && (nul_count * 100 / sample.len().max(1)) >= 2;

    // Trim possibly incomplete trailing multi-byte sequence at the end of a 64KB sample
    let mut probe = sample;
    for trim in 0..=3 {
        if probe.len() > trim && std::str::from_utf8(&probe[..probe.len() - trim]).is_ok() {
            return ("utf-8".to_string(), is_binary);
        }
    }
    probe = sample;
    let (_, _, gbk_had_errors) = GB18030.decode(probe);
    if !gbk_had_errors {
        return ("gb18030".to_string(), is_binary);
    }
    ("iso-8859-1".to_string(), is_binary)
}

fn decode_line_bytes(bytes: &[u8], charset: &str) -> String {
    let trimmed = if charset == "utf-16le" {
        let mut s = bytes;
        if s.ends_with(&[0x0A, 0x00]) {
            s = &s[..s.len() - 2];
        }
        if s.ends_with(&[0x0D, 0x00]) {
            s = &s[..s.len() - 2];
        }
        s
    } else if charset == "utf-16be" {
        let mut s = bytes;
        if s.ends_with(&[0x00, 0x0A]) {
            s = &s[..s.len() - 2];
        }
        if s.ends_with(&[0x00, 0x0D]) {
            s = &s[..s.len() - 2];
        }
        s
    } else {
        let mut s = bytes;
        if s.ends_with(b"\n") {
            s = &s[..s.len() - 1];
        }
        if s.ends_with(b"\r") {
            s = &s[..s.len() - 1];
        }
        s
    };

    let enc = encoding_for(charset);
    let (decoded, _, _) = enc.decode(trimmed);
    decoded.trim_start_matches('\u{FEFF}').to_string()
}

fn validate_existing_file(raw_path: &str) -> Result<PathBuf, String> {
    let trimmed = raw_path.trim();
    if trimmed.is_empty() {
        return Err("文件路径不能为空".to_string());
    }
    let path = PathBuf::from(trimmed);
    let meta = fs::metadata(&path).map_err(|e| format!("无法访问文件 `{}`: {}", trimmed, e))?;
    if !meta.is_file() {
        return Err(format!("`{}` 不是普通文件", trimmed));
    }
    Ok(path)
}

fn build_index(path: &Path, forced_charset: Option<&str>) -> Result<(CachedIndex, bool), String> {
    let meta = fs::metadata(path).map_err(|e| format!("读取文件元数据失败: {}", e))?;
    let size_bytes = meta.len();
    let modified = meta.modified().ok();

    let mut file = File::open(path).map_err(|e| format!("打开文件失败: {}", e))?;
    let mut sample = vec![0u8; 64 * 1024];
    let n = file.read(&mut sample).map_err(|e| format!("读取文件头部失败: {}", e))?;
    sample.truncate(n);

    let (detected_cs, is_binary) = detect_bytes_charset(&sample);
    let charset = match forced_charset.map(str::trim).filter(|s| !s.is_empty() && *s != "auto") {
        Some(cs) => normalize_charset(cs),
        None => detected_cs,
    };
    let is_utf16 = charset == "utf-16le" || charset == "utf-16be";

    file.seek(SeekFrom::Start(0))
        .map_err(|e| format!("重置文件偏移失败: {}", e))?;

    let mut checkpoints: Vec<u64> = vec![0];
    let mut total_lines: usize = 0;

    if size_bytes == 0 {
        return Ok((
            CachedIndex {
                size_bytes: 0,
                modified,
                total_lines: 0,
                charset,
                checkpoints,
                is_utf16,
                last_used: Instant::now(),
            },
            false,
        ));
    }

    if is_utf16 {
        let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, file);
        let mut buf = vec![0u8; SCAN_BUF_SIZE];
        let mut offset: u64 = 0;
        let mut carry: Option<u8> = None;
        let mut ends_with_nl = false;
        let le = charset == "utf-16le";

        loop {
            let read_n = reader.read(&mut buf).map_err(|e| format!("扫描文件失败: {}", e))?;
            if read_n == 0 {
                break;
            }
            let mut i = 0usize;
            if let Some(prev) = carry.take() {
                let pair = [prev, buf[0]];
                offset += 2;
                i = 1;
                let is_nl = if le { pair == [0x0A, 0x00] } else { pair == [0x00, 0x0A] };
                ends_with_nl = is_nl;
                if is_nl {
                    total_lines += 1;
                    if total_lines % CHECKPOINT_STRIDE == 0 {
                        checkpoints.push(offset);
                    }
                }
            }
            while i + 1 < read_n {
                let pair = [buf[i], buf[i + 1]];
                offset += 2;
                let is_nl = if le { pair == [0x0A, 0x00] } else { pair == [0x00, 0x0A] };
                ends_with_nl = is_nl;
                if is_nl {
                    total_lines += 1;
                    if total_lines % CHECKPOINT_STRIDE == 0 {
                        checkpoints.push(offset);
                    }
                }
                i += 2;
            }
            if i < read_n {
                carry = Some(buf[i]);
            }
        }
        if !ends_with_nl {
            total_lines += 1;
        }
    } else {
        let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, file);
        let mut buf = vec![0u8; SCAN_BUF_SIZE];
        let mut offset: u64 = 0;
        let mut last_byte: u8 = 0;

        loop {
            let read_n = reader.read(&mut buf).map_err(|e| format!("扫描文件失败: {}", e))?;
            if read_n == 0 {
                break;
            }
            for &b in &buf[..read_n] {
                offset += 1;
                last_byte = b;
                if b == b'\n' {
                    total_lines += 1;
                    if total_lines % CHECKPOINT_STRIDE == 0 {
                        checkpoints.push(offset);
                    }
                }
            }
        }
        if last_byte != b'\n' {
            total_lines += 1;
        }
    }

    Ok((
        CachedIndex {
            size_bytes,
            modified,
            total_lines,
            charset,
            checkpoints,
            is_utf16,
            last_used: Instant::now(),
        },
        is_binary,
    ))
}

fn get_or_build_index(path: &Path, forced_charset: Option<&str>) -> Result<(CachedIndex, bool), String> {
    let key = path.to_string_lossy().to_string();
    let meta = fs::metadata(path).map_err(|e| format!("读取文件元数据失败: {}", e))?;
    let size_bytes = meta.len();
    let modified = meta.modified().ok();
    let forced_norm = forced_charset
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "auto")
        .map(normalize_charset);

    if let Ok(mut guard) = index_cache().lock() {
        if let Some(cached) = guard.get_mut(&key) {
            let charset_ok = match &forced_norm {
                Some(fc) => &cached.charset == fc,
                None => true,
            };
            if cached.size_bytes == size_bytes && cached.modified == modified && charset_ok {
                cached.last_used = Instant::now();
                return Ok((cached.clone(), false));
            }
        }
    }

    let (idx, is_binary) = build_index(path, forced_charset)?;
    if let Ok(mut guard) = index_cache().lock() {
        if guard.len() >= MAX_CACHED_FILES && !guard.contains_key(&key) {
            if let Some(oldest_key) = guard
                .iter()
                .min_by_key(|(_, v)| v.last_used)
                .map(|(k, _)| k.clone())
            {
                guard.remove(&oldest_key);
            }
        }
        guard.insert(key, idx.clone());
    }
    Ok((idx, is_binary))
}

fn read_utf16_line(reader: &mut BufReader<File>, le: bool, out: &mut Vec<u8>) -> Result<usize, String> {
    out.clear();
    let mut pair = [0u8; 2];
    loop {
        match reader.read_exact(&mut pair) {
            Ok(()) => {
                out.extend_from_slice(&pair);
                let is_nl = if le { pair == [0x0A, 0x00] } else { pair == [0x00, 0x0A] };
                if is_nl {
                    return Ok(out.len());
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => {
                return Ok(out.len());
            }
            Err(e) => return Err(format!("读取 UTF-16 行失败: {}", e)),
        }
    }
}

fn read_lines_window(
    path: &Path,
    idx: &CachedIndex,
    start_line: usize,
    line_count: usize,
) -> Result<Vec<LogLineRow>, String> {
    if idx.total_lines == 0 || line_count == 0 {
        return Ok(Vec::new());
    }
    let clamped_start = start_line.max(1);
    if clamped_start > idx.total_lines {
        return Ok(Vec::new());
    }
    let count = line_count.min(MAX_READ_LINES);

    let cp_idx = ((clamped_start - 1) / CHECKPOINT_STRIDE).min(idx.checkpoints.len() - 1);
    let cp_offset = idx.checkpoints[cp_idx];
    let mut cur_line = cp_idx * CHECKPOINT_STRIDE + 1;

    let mut file = File::open(path).map_err(|e| format!("打开文件失败: {}", e))?;
    file.seek(SeekFrom::Start(cp_offset))
        .map_err(|e| format!("定位行偏移失败: {}", e))?;
    let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, file);
    let mut raw = Vec::with_capacity(256);
    let mut rows = Vec::with_capacity(count.min(256));
    let le = idx.charset == "utf-16le";

    while cur_line < clamped_start + count {
        raw.clear();
        let n = if idx.is_utf16 {
            read_utf16_line(&mut reader, le, &mut raw)?
        } else {
            reader
                .read_until(b'\n', &mut raw)
                .map_err(|e| format!("读取文件行失败: {}", e))?
        };
        if n == 0 {
            break;
        }
        if cur_line >= clamped_start {
            rows.push(LogLineRow {
                line_no: cur_line,
                text: decode_line_bytes(&raw, &idx.charset),
            });
        }
        cur_line += 1;
    }

    Ok(rows)
}

pub fn native_log_open(path: String, forced_charset: Option<String>) -> Result<LogFileMeta, String> {
    let t0 = Instant::now();
    let pb = validate_existing_file(&path)?;
    let (idx, is_binary) = get_or_build_index(&pb, forced_charset.as_deref())?;
    let preview_lines = read_lines_window(&pb, &idx, 1, 200)?;
    let file_name = pb
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| path.clone());

    Ok(LogFileMeta {
        path: pb.to_string_lossy().to_string(),
        file_name,
        size_bytes: idx.size_bytes,
        total_lines: idx.total_lines,
        charset_label: charset_label(&idx.charset).to_string(),
        charset: idx.charset,
        is_binary_hint: is_binary,
        preview_lines,
        scan_ms: t0.elapsed().as_millis() as u64,
    })
}

pub fn native_log_read_lines(
    path: String,
    start_line: usize,
    line_count: usize,
    forced_charset: Option<String>,
) -> Result<LogLinesPage, String> {
    let pb = validate_existing_file(&path)?;
    let (idx, _) = get_or_build_index(&pb, forced_charset.as_deref())?;
    let lines = read_lines_window(&pb, &idx, start_line, line_count)?;
    Ok(LogLinesPage {
        path: pb.to_string_lossy().to_string(),
        start_line: start_line.max(1),
        total_lines: idx.total_lines,
        charset: idx.charset,
        lines,
    })
}

fn line_matches_query(text: &str, terms: &[String], case_sensitive: bool) -> bool {
    if terms.is_empty() {
        return true;
    }
    if case_sensitive {
        terms.iter().any(|t| text.contains(t.as_str()))
    } else {
        let lower = text.to_lowercase();
        terms.iter().any(|t| lower.contains(t.as_str()))
    }
}

fn parse_query_terms(query: &str, case_sensitive: bool) -> Vec<String> {
    query
        .split('|')
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .map(|s| if case_sensitive { s.to_string() } else { s.to_lowercase() })
        .collect()
}

pub fn native_log_filter(req: LogFilterRequest) -> Result<LogFilterResult, String> {
    let t0 = Instant::now();
    let pb = validate_existing_file(&req.path)?;
    let (idx, _) = get_or_build_index(&pb, req.forced_charset.as_deref())?;
    let case_sensitive = req.case_sensitive.unwrap_or(false);
    let invert = req.invert_match.unwrap_or(false);
    let cap = req.max_preview.unwrap_or(MAX_FILTER_PREVIEW).min(MAX_FILTER_PREVIEW);
    let terms = parse_query_terms(&req.query, case_sensitive);

    let file = File::open(&pb).map_err(|e| format!("打开文件失败: {}", e))?;
    let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, file);
    let mut raw = Vec::with_capacity(256);
    let mut line_no = 0usize;
    let mut total_matched = 0usize;
    let mut matches = Vec::new();
    let le = idx.charset == "utf-16le";

    loop {
        raw.clear();
        let n = if idx.is_utf16 {
            read_utf16_line(&mut reader, le, &mut raw)?
        } else {
            reader
                .read_until(b'\n', &mut raw)
                .map_err(|e| format!("流式筛选读取失败: {}", e))?
        };
        if n == 0 {
            break;
        }
        line_no += 1;
        let text = decode_line_bytes(&raw, &idx.charset);
        let hit = line_matches_query(&text, &terms, case_sensitive);
        let keep = if invert { !hit } else { hit };
        if keep {
            total_matched += 1;
            if matches.len() < cap {
                matches.push(LogLineRow { line_no, text });
            }
        }
    }

    Ok(LogFilterResult {
        path: pb.to_string_lossy().to_string(),
        total_scanned: line_no,
        total_matched,
        truncated: total_matched > matches.len(),
        matches,
        elapsed_ms: t0.elapsed().as_millis() as u64,
    })
}

pub fn native_log_export_filtered(req: LogExportRequest) -> Result<LogExportResult, String> {
    let t0 = Instant::now();
    let pb = validate_existing_file(&req.path)?;
    let (idx, _) = get_or_build_index(&pb, req.forced_charset.as_deref())?;
    let case_sensitive = req.case_sensitive.unwrap_or(false);
    let invert = req.invert_match.unwrap_or(false);
    let include_ln = req.include_line_numbers.unwrap_or(false);
    let terms = parse_query_terms(&req.query, case_sensitive);

    let out_path = match req.output_path.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(p) => PathBuf::from(p),
        None => {
            let stem = pb
                .file_stem()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "filtered".to_string());
            pb.with_file_name(format!("{}.filtered.log", stem))
        }
    };

    if out_path == pb {
        return Err("导出目标路径不能与源文件相同，以免覆盖原日志".to_string());
    }
    if let Some(parent) = out_path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("创建导出目录失败: {}", e))?;
        }
    }

    let in_file = File::open(&pb).map_err(|e| format!("打开源文件失败: {}", e))?;
    let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, in_file);
    let out_file = File::create(&out_path).map_err(|e| format!("创建导出文件失败: {}", e))?;
    let mut writer = BufWriter::with_capacity(SCAN_BUF_SIZE, out_file);

    let mut raw = Vec::with_capacity(256);
    let mut line_no = 0usize;
    let mut matched_lines = 0usize;
    let mut bytes_written = 0u64;
    let le = idx.charset == "utf-16le";

    loop {
        raw.clear();
        let n = if idx.is_utf16 {
            read_utf16_line(&mut reader, le, &mut raw)?
        } else {
            reader
                .read_until(b'\n', &mut raw)
                .map_err(|e| format!("流式导出读取失败: {}", e))?
        };
        if n == 0 {
            break;
        }
        line_no += 1;
        let text = decode_line_bytes(&raw, &idx.charset);
        let hit = line_matches_query(&text, &terms, case_sensitive);
        let keep = if invert { !hit } else { hit };
        if keep {
            matched_lines += 1;
            let line_out = if include_ln {
                format!("{}: {}\n", line_no, text)
            } else {
                format!("{}\n", text)
            };
            writer
                .write_all(line_out.as_bytes())
                .map_err(|e| format!("写入导出文件失败: {}", e))?;
            bytes_written += line_out.len() as u64;
        }
    }
    writer.flush().map_err(|e| format!("刷新导出文件失败: {}", e))?;

    Ok(LogExportResult {
        output_path: out_path.to_string_lossy().to_string(),
        matched_lines,
        bytes_written,
        elapsed_ms: t0.elapsed().as_millis() as u64,
    })
}

pub fn native_log_read_hex(path: String, offset: u64, length: usize) -> Result<LogHexSlice, String> {
    let pb = validate_existing_file(&path)?;
    let meta = fs::metadata(&pb).map_err(|e| format!("读取文件大小失败: {}", e))?;
    let file_size = meta.len();
    let clamped_offset = offset.min(file_size);
    let req_len = length.clamp(1, MAX_HEX_SLICE);

    let mut file = File::open(&pb).map_err(|e| format!("打开文件失败: {}", e))?;
    file.seek(SeekFrom::Start(clamped_offset))
        .map_err(|e| format!("定位字节偏移失败: {}", e))?;

    let mut buf = vec![0u8; req_len];
    let n = file.read(&mut buf).map_err(|e| format!("读取字节切片失败: {}", e))?;
    buf.truncate(n);

    let utf8_preview = String::from_utf8_lossy(&buf).to_string();
    let (gbk_decoded, _, _) = GB18030.decode(&buf);

    Ok(LogHexSlice {
        path: pb.to_string_lossy().to_string(),
        file_size,
        offset: clamped_offset,
        length: buf.len(),
        raw_hex: hex::encode(&buf),
        utf8_preview,
        gbk_preview: gbk_decoded.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_file(name: &str) -> PathBuf {
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("netpulse_log_test_{}_{}", ts, name))
    }

    #[test]
    fn opens_seeks_across_checkpoints_and_filters_utf8_file() {
        let p = temp_file("multi_checkpoint.log");
        let mut content = String::new();
        for i in 1..=4_500 {
            if i % 1000 == 0 {
                content.push_str(&format!("LINE-{:04} [ERR] interface Gi0/0/{} down\n", i, i / 1000));
            } else {
                content.push_str(&format!("LINE-{:04} [INFO] heartbeat ok\n", i));
            }
        }
        fs::write(&p, content.as_bytes()).unwrap();

        let meta = native_log_open(p.to_string_lossy().to_string(), None).unwrap();
        assert_eq!(meta.total_lines, 4_500);
        assert_eq!(meta.charset, "utf-8");
        assert_eq!(meta.preview_lines.len(), 200);
        assert_eq!(meta.preview_lines[0].line_no, 1);

        // Random seek past 2nd checkpoint (line 4000)
        let page = native_log_read_lines(p.to_string_lossy().to_string(), 3999, 5, None).unwrap();
        assert_eq!(page.lines.len(), 5);
        assert_eq!(page.lines[0].line_no, 3999);
        assert!(page.lines[1].text.contains("LINE-4000 [ERR]"));

        // Stream filter (keep matches + invert match)
        let filtered = native_log_filter(LogFilterRequest {
            path: p.to_string_lossy().to_string(),
            query: "[ERR]".to_string(),
            forced_charset: None,
            case_sensitive: Some(true),
            invert_match: Some(false),
            max_preview: Some(100),
        })
        .unwrap();
        assert_eq!(filtered.total_scanned, 4_500);
        assert_eq!(filtered.total_matched, 4);
        assert_eq!(filtered.matches[0].line_no, 1000);
        assert_eq!(filtered.matches[3].line_no, 4000);

        // Stream export filtered
        let out_p = temp_file("exported.log");
        let exp = native_log_export_filtered(LogExportRequest {
            path: p.to_string_lossy().to_string(),
            output_path: Some(out_p.to_string_lossy().to_string()),
            query: "[ERR]".to_string(),
            forced_charset: None,
            case_sensitive: Some(true),
            invert_match: Some(false),
            include_line_numbers: Some(true),
        })
        .unwrap();
        assert_eq!(exp.matched_lines, 4);
        let exported_txt = fs::read_to_string(&out_p).unwrap();
        assert!(exported_txt.contains("1000: LINE-1000 [ERR]"));

        // Hex random offset slice
        let hex_slice = native_log_read_hex(p.to_string_lossy().to_string(), 0, 16).unwrap();
        assert_eq!(hex_slice.length, 16);
        assert!(hex_slice.utf8_preview.starts_with("LINE-0001"));

        let _ = fs::remove_file(&p);
        let _ = fs::remove_file(&out_p);
    }

    #[test]
    fn auto_detects_gbk_chinese_switch_log_without_mojibake() {
        let p = temp_file("gbk_switch.cfg");
        let text = "sysname 核心交换机-01\ninterface GigabitEthernet0/0/1\n description 上联核心防火墙\n";
        let (gbk_bytes, _, _) = GB18030.encode(text);
        fs::write(&p, &gbk_bytes).unwrap();

        let meta = native_log_open(p.to_string_lossy().to_string(), None).unwrap();
        assert_eq!(meta.charset, "gb18030");
        assert_eq!(meta.total_lines, 3);
        assert_eq!(meta.preview_lines[0].text, "sysname 核心交换机-01");
        assert_eq!(meta.preview_lines[2].text, " description 上联核心防火墙");

        let _ = fs::remove_file(&p);
    }
}
