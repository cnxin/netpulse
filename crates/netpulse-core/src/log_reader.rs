//! Streaming large-file log indexer, line-range reader, filter/exporter, and random-access Hex viewer.
//! Inspired by UltraEdit's disk-based multi-GB file engine and EverEdit 5's encoding auto-detection.
//! Uses zero extra third-party crates beyond std + existing `encoding_rs` and `hex`.

use std::borrow::Cow;
use std::collections::{HashMap, VecDeque};
use std::fs::{self, File};
use std::io::{BufRead, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use encoding_rs::{Encoding, GB18030, UTF_16BE, UTF_16LE, UTF_8, WINDOWS_1252};
use regex::{Regex, RegexBuilder};
use serde::{Deserialize, Serialize};

const CHECKPOINT_STRIDE: usize = 2_000;
const SCAN_BUF_SIZE: usize = 128 * 1024;
const MAX_READ_LINES: usize = 1_000;
const MAX_FILTER_PREVIEW: usize = 2_000;
const MAX_HEX_SLICE: usize = 4_096;
pub const MAX_EDITABLE_BYTES: u64 = 32 * 1024 * 1024;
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
    /// Match mode: "or" (default, any `|` term), "and" (all `|` terms), or "wildcard" (`*` / `?` / `^` / `$`).
    #[serde(default)]
    pub match_mode: Option<String>,
    /// Number of surrounding context lines (grep -C style, clamped 0..=10).
    #[serde(default)]
    pub context_lines: Option<usize>,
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
    #[serde(default)]
    pub match_mode: Option<String>,
    #[serde(default)]
    pub context_lines: Option<usize>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RecentLogFileEntry {
    pub path: String,
    pub file_name: String,
    pub size_bytes: u64,
    pub modified_ms: u64,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LogConvertRequest {
    pub path: String,
    pub output_path: Option<String>,
    pub source_charset: Option<String>,
    /// Target charset: utf-8 | utf-8-bom | gb18030 | utf-16le
    pub target_charset: String,
    /// Line ending: lf | crlf
    pub line_ending: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LogConvertResult {
    pub output_path: String,
    pub source_charset: String,
    pub target_charset: String,
    pub lines_converted: usize,
    pub bytes_written: u64,
    pub elapsed_ms: u64,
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
                    if total_lines.is_multiple_of(CHECKPOINT_STRIDE) {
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
                    if total_lines.is_multiple_of(CHECKPOINT_STRIDE) {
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
                    if total_lines.is_multiple_of(CHECKPOINT_STRIDE) {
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

/// Zero-dependency wildcard matcher supporting `*` (0+ chars), `?` (1 char), `^` (start), `$` (end).
/// Unanchored patterns match anywhere within the line (implicit leading/trailing `*`).
pub fn wildcard_match(pattern: &str, text: &str) -> bool {
    let mut raw = pattern;
    let anchor_start = if let Some(rest) = raw.strip_prefix('^') {
        raw = rest;
        true
    } else {
        false
    };
    let anchor_end = if let Some(rest) = raw.strip_suffix('$') {
        raw = rest;
        true
    } else {
        false
    };

    let mut pat: Vec<char> = Vec::with_capacity(raw.len() + 2);
    if !anchor_start {
        pat.push('*');
    }
    for ch in raw.chars() {
        if ch == '*' && pat.last() == Some(&'*') {
            continue;
        }
        pat.push(ch);
    }
    if !anchor_end && pat.last() != Some(&'*') {
        pat.push('*');
    }

    let txt: Vec<char> = text.chars().collect();
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star_pi: Option<usize> = None;
    let mut star_ti: usize = 0;

    while ti < txt.len() {
        if pi < pat.len() && (pat[pi] == '?' || pat[pi] == txt[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < pat.len() && pat[pi] == '*' {
            star_pi = Some(pi);
            star_ti = ti;
            pi += 1;
        } else if let Some(sp) = star_pi {
            pi = sp + 1;
            star_ti += 1;
            ti = star_ti;
        } else {
            return false;
        }
    }
    while pi < pat.len() && pat[pi] == '*' {
        pi += 1;
    }
    pi == pat.len()
}

fn line_matches_query(
    text: &str,
    terms: &[String],
    case_sensitive: bool,
    match_mode: &str,
    compiled_re: Option<&Regex>,
) -> bool {
    if let Some(re) = compiled_re {
        return re.is_match(text);
    }
    if terms.is_empty() {
        return true;
    }
    let hay: Cow<'_, str> = if case_sensitive {
        Cow::Borrowed(text)
    } else {
        Cow::Owned(text.to_lowercase())
    };
    match match_mode {
        "and" => terms.iter().all(|t| hay.contains(t.as_str())),
        "wildcard" => terms.iter().any(|t| wildcard_match(t, &hay)),
        _ => terms.iter().any(|t| hay.contains(t.as_str())),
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

fn normalize_match_mode(raw: Option<&str>) -> &'static str {
    match raw.map(str::trim).unwrap_or("or").to_ascii_lowercase().as_str() {
        "and" => "and",
        "wildcard" | "glob" => "wildcard",
        "regex" | "re" => "regex",
        _ => "or",
    }
}

fn compile_optional_regex(
    query: &str,
    match_mode: &str,
    case_sensitive: bool,
) -> Result<Option<Regex>, String> {
    if match_mode != "regex" {
        return Ok(None);
    }
    let q = query.trim();
    if q.is_empty() {
        return Ok(None);
    }
    RegexBuilder::new(q)
        .case_insensitive(!case_sensitive)
        .size_limit(4 * 1024 * 1024)
        .build()
        .map(Some)
        .map_err(|e| format!("正则表达式语法无效: {e}"))
}

pub fn native_log_filter(req: LogFilterRequest) -> Result<LogFilterResult, String> {
    let t0 = Instant::now();
    let pb = validate_existing_file(&req.path)?;
    let (idx, _) = get_or_build_index(&pb, req.forced_charset.as_deref())?;
    let case_sensitive = req.case_sensitive.unwrap_or(false);
    let invert = req.invert_match.unwrap_or(false);
    let cap = req.max_preview.unwrap_or(MAX_FILTER_PREVIEW).min(MAX_FILTER_PREVIEW);
    let match_mode = normalize_match_mode(req.match_mode.as_deref());
    let ctx_lines = req.context_lines.unwrap_or(0).min(10);
    let compiled_re = compile_optional_regex(&req.query, match_mode, case_sensitive)?;
    let terms = if compiled_re.is_some() {
        Vec::new()
    } else {
        parse_query_terms(&req.query, case_sensitive)
    };

    let file = File::open(&pb).map_err(|e| format!("打开文件失败: {}", e))?;
    let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, file);
    let mut raw = Vec::with_capacity(256);
    let mut line_no = 0usize;
    let mut total_matched = 0usize;
    let mut emitted_total = 0usize;
    let mut matches = Vec::new();
    let mut before_buf: VecDeque<LogLineRow> = VecDeque::with_capacity(ctx_lines);
    let mut after_remaining = 0usize;
    let mut last_emitted_line = 0usize;
    let le = idx.charset == "utf-16le";

    let mut emit_row = |row: LogLineRow| {
        if row.line_no <= last_emitted_line {
            return;
        }
        last_emitted_line = row.line_no;
        emitted_total += 1;
        if matches.len() < cap {
            matches.push(row);
        }
    };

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
        let hit = line_matches_query(&text, &terms, case_sensitive, match_mode, compiled_re.as_ref());
        let keep = if invert { !hit } else { hit };
        if keep {
            total_matched += 1;
            while let Some(prev_row) = before_buf.pop_front() {
                emit_row(prev_row);
            }
            emit_row(LogLineRow { line_no, text });
            after_remaining = ctx_lines;
        } else if after_remaining > 0 {
            emit_row(LogLineRow { line_no, text });
            after_remaining -= 1;
        } else if ctx_lines > 0 {
            if before_buf.len() >= ctx_lines {
                before_buf.pop_front();
            }
            before_buf.push_back(LogLineRow { line_no, text });
        }
    }

    Ok(LogFilterResult {
        path: pb.to_string_lossy().to_string(),
        total_scanned: line_no,
        total_matched,
        truncated: emitted_total > matches.len(),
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
    let match_mode = normalize_match_mode(req.match_mode.as_deref());
    let ctx_lines = req.context_lines.unwrap_or(0).min(10);
    let compiled_re = compile_optional_regex(&req.query, match_mode, case_sensitive)?;
    let terms = if compiled_re.is_some() {
        Vec::new()
    } else {
        parse_query_terms(&req.query, case_sensitive)
    };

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
    let mut before_buf: VecDeque<LogLineRow> = VecDeque::with_capacity(ctx_lines);
    let mut after_remaining = 0usize;
    let mut last_written_line = 0usize;
    let le = idx.charset == "utf-16le";

    let mut write_row = |row: &LogLineRow| -> Result<(), String> {
        if row.line_no <= last_written_line {
            return Ok(());
        }
        last_written_line = row.line_no;
        let line_out = if include_ln {
            format!("{}: {}\n", row.line_no, row.text)
        } else {
            format!("{}\n", row.text)
        };
        writer
            .write_all(line_out.as_bytes())
            .map_err(|e| format!("写入导出文件失败: {}", e))?;
        bytes_written += line_out.len() as u64;
        Ok(())
    };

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
        let hit = line_matches_query(&text, &terms, case_sensitive, match_mode, compiled_re.as_ref());
        let keep = if invert { !hit } else { hit };
        if keep {
            matched_lines += 1;
            while let Some(prev_row) = before_buf.pop_front() {
                write_row(&prev_row)?;
            }
            write_row(&LogLineRow { line_no, text })?;
            after_remaining = ctx_lines;
        } else if after_remaining > 0 {
            write_row(&LogLineRow { line_no, text })?;
            after_remaining -= 1;
        } else if ctx_lines > 0 {
            if before_buf.len() >= ctx_lines {
                before_buf.pop_front();
            }
            before_buf.push_back(LogLineRow { line_no, text });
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

fn default_terminal_logs_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    let base = std::env::var_os("USERPROFILE")
        .map(PathBuf::from)
        .map(|p| p.join("Downloads"))
        .unwrap_or_else(std::env::temp_dir);
    #[cfg(not(target_os = "windows"))]
    let base = std::env::var_os("HOME")
        .map(PathBuf::from)
        .map(|p| p.join("Downloads"))
        .unwrap_or_else(std::env::temp_dir);
    base.join("NetPulse-Logs")
}

/// Lists up to 12 most recent terminal/config log files from NetPulse's default log directory.
pub fn native_log_list_recent_logs() -> Vec<RecentLogFileEntry> {
    let dir = default_terminal_logs_dir();
    let Ok(entries) = fs::read_dir(&dir) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        if !matches!(ext.as_str(), "log" | "txt" | "cfg" | "conf" | "out" | "csv") {
            continue;
        }
        let modified_ms = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        let file_name = path
            .file_name()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        out.push(RecentLogFileEntry {
            path: path.to_string_lossy().to_string(),
            file_name,
            size_bytes: meta.len(),
            modified_ms,
        });
    }
    out.sort_by_key(|entry| std::cmp::Reverse(entry.modified_ms));
    out.truncate(12);
    out
}

/// Streams a file line-by-line and converts encoding (e.g. GBK <-> UTF-8 / UTF-8 BOM / UTF-16 LE)
/// plus line endings (LF / CRLF) without loading the whole file into memory.
pub fn native_log_convert_encoding(req: LogConvertRequest) -> Result<LogConvertResult, String> {
    let t0 = Instant::now();
    let pb = validate_existing_file(&req.path)?;
    let (idx, _) = get_or_build_index(&pb, req.source_charset.as_deref())?;
    let target_cs = normalize_charset(&req.target_charset);
    let use_crlf = req
        .line_ending
        .as_deref()
        .is_some_and(|s| s.eq_ignore_ascii_case("crlf"));
    let eol = if use_crlf { "\r\n" } else { "\n" };

    let out_path = match req.output_path.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(p) => PathBuf::from(p),
        None => {
            let stem = pb
                .file_stem()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "converted".to_string());
            let ext = pb
                .extension()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "log".to_string());
            let suffix = target_cs.replace('-', "");
            pb.with_file_name(format!("{}.{}.{}", stem, suffix, ext))
        }
    };
    if out_path == pb {
        return Err("转码输出路径不能与源文件相同".to_string());
    }
    if let Some(parent) = out_path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("创建输出目录失败: {}", e))?;
        }
    }

    let in_file = File::open(&pb).map_err(|e| format!("打开源文件失败: {}", e))?;
    let mut reader = BufReader::with_capacity(SCAN_BUF_SIZE, in_file);
    let out_file = File::create(&out_path).map_err(|e| format!("创建输出文件失败: {}", e))?;
    let mut writer = BufWriter::with_capacity(SCAN_BUF_SIZE, out_file);
    let mut bytes_written = 0u64;

    if target_cs == "utf-8-bom" {
        writer.write_all(&[0xEF, 0xBB, 0xBF]).map_err(|e| format!("写入 BOM 失败: {e}"))?;
        bytes_written += 3;
    } else if target_cs == "utf-16le" {
        writer.write_all(&[0xFF, 0xFE]).map_err(|e| format!("写入 UTF-16 BOM 失败: {e}"))?;
        bytes_written += 2;
    }

    let mut raw = Vec::with_capacity(256);
    let mut lines_converted = 0usize;
    let src_le = idx.charset == "utf-16le";

    loop {
        raw.clear();
        let n = if idx.is_utf16 {
            read_utf16_line(&mut reader, src_le, &mut raw)?
        } else {
            reader
                .read_until(b'\n', &mut raw)
                .map_err(|e| format!("读取源文件失败: {}", e))?
        };
        if n == 0 {
            break;
        }
        lines_converted += 1;
        let text = decode_line_bytes(&raw, &idx.charset);
        let full = format!("{text}{eol}");
        match target_cs.as_str() {
            "gb18030" => {
                let (encoded, _, _) = GB18030.encode(&full);
                writer.write_all(&encoded).map_err(|e| format!("写入失败: {e}"))?;
                bytes_written += encoded.len() as u64;
            }
            "utf-16le" => {
                for u in full.encode_utf16() {
                    writer.write_all(&u.to_le_bytes()).map_err(|e| format!("写入失败: {e}"))?;
                    bytes_written += 2;
                }
            }
            _ => {
                writer.write_all(full.as_bytes()).map_err(|e| format!("写入失败: {e}"))?;
                bytes_written += full.len() as u64;
            }
        }
    }
    writer.flush().map_err(|e| format!("刷新输出文件失败: {e}"))?;

    Ok(LogConvertResult {
        output_path: out_path.to_string_lossy().to_string(),
        source_charset: idx.charset,
        target_charset: target_cs,
        lines_converted,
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

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextFileContent {
    pub path: String,
    pub file_name: String,
    pub content: String,
    pub size_bytes: u64,
    pub charset: String,
    pub charset_label: String,
    pub line_ending: String, // "lf" | "crlf" | "cr"
    pub line_count: usize,
    pub is_binary: bool,
    pub modified_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextWriteRequest {
    pub path: String,
    pub content: String,
    pub charset: Option<String>,
    pub line_ending: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TextWriteResult {
    pub path: String,
    pub file_name: String,
    pub size_bytes: u64,
    pub charset: String,
    pub charset_label: String,
    pub line_ending: String,
    pub line_count: usize,
    pub modified_ms: u64,
}

fn detect_dominant_eol(text: &str) -> &'static str {
    let mut crlf = 0usize;
    let mut lf = 0usize;
    let mut cr = 0usize;
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                crlf += 1;
                i += 2;
                continue;
            }
            cr += 1;
        } else if bytes[i] == b'\n' {
            lf += 1;
        }
        i += 1;
    }
    if crlf > 0 && crlf >= lf && crlf >= cr {
        "crlf"
    } else if cr > 0 && cr > lf {
        "cr"
    } else {
        "lf"
    }
}

fn encode_text_with_charset(content: &str, charset: &str, line_ending: &str) -> Vec<u8> {
    let normalized = content.replace("\r\n", "\n").replace('\r', "\n");
    let with_eol = match line_ending {
        "crlf" => normalized.replace('\n', "\r\n"),
        "cr" => normalized.replace('\n', "\r"),
        _ => normalized,
    };

    let mut out = Vec::with_capacity(with_eol.len() + 4);
    match charset {
        "utf-8-bom" => {
            out.extend_from_slice(&[0xEF, 0xBB, 0xBF]);
            out.extend_from_slice(with_eol.as_bytes());
        }
        "gb18030" => {
            let (encoded, _, _) = GB18030.encode(&with_eol);
            out.extend_from_slice(&encoded);
        }
        "utf-16le" => {
            out.extend_from_slice(&[0xFF, 0xFE]);
            for u in with_eol.encode_utf16() {
                out.extend_from_slice(&u.to_le_bytes());
            }
        }
        "utf-16be" => {
            out.extend_from_slice(&[0xFE, 0xFF]);
            for u in with_eol.encode_utf16() {
                out.extend_from_slice(&u.to_be_bytes());
            }
        }
        "iso-8859-1" => {
            let (encoded, _, _) = WINDOWS_1252.encode(&with_eol);
            out.extend_from_slice(&encoded);
        }
        _ => {
            out.extend_from_slice(with_eol.as_bytes());
        }
    }
    out
}

/// Reads an editable local text/config file (up to 32 MB), auto-detecting encoding & line endings.
pub fn native_text_read_file(
    path: String,
    forced_charset: Option<String>,
) -> Result<TextFileContent, String> {
    let pb = validate_existing_file(&path)?;
    let meta = fs::metadata(&pb).map_err(|e| format!("读取文件属性失败: {e}"))?;
    let size_bytes = meta.len();
    if size_bytes > MAX_EDITABLE_BYTES {
        return Err(format!("FILE_TOO_LARGE:{size_bytes}"));
    }

    let bytes = fs::read(&pb).map_err(|e| format!("读取文件失败: {e}"))?;
    let sample_len = bytes.len().min(64 * 1024);
    let (detected_cs, is_binary) = detect_bytes_charset(&bytes[..sample_len]);
    let charset = match forced_charset.as_deref().map(str::trim) {
        Some(cs) if !cs.is_empty() && !cs.eq_ignore_ascii_case("auto") => normalize_charset(cs),
        _ => detected_cs,
    };

    let body = match charset.as_str() {
        "utf-8-bom" if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) => &bytes[3..],
        "utf-16le" if bytes.starts_with(&[0xFF, 0xFE]) => &bytes[2..],
        "utf-16be" if bytes.starts_with(&[0xFE, 0xFF]) => &bytes[2..],
        _ => &bytes[..],
    };

    let decoded = match charset.as_str() {
        "utf-8" | "utf-8-bom" => String::from_utf8_lossy(body).to_string(),
        _ => {
            let enc = encoding_for(&charset);
            let (cow, _, _) = enc.decode(body);
            cow.to_string()
        }
    };

    let line_ending = detect_dominant_eol(&decoded).to_string();
    let content = decoded.replace("\r\n", "\n").replace('\r', "\n");
    let line_count = content.split('\n').count();
    let modified_ms = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let file_name = pb
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "untitled.txt".to_string());

    Ok(TextFileContent {
        path: pb.to_string_lossy().to_string(),
        file_name,
        content,
        size_bytes,
        charset_label: charset_label(&charset).to_string(),
        charset,
        line_ending,
        line_count,
        is_binary,
        modified_ms,
    })
}

/// Atomically writes text content back to disk using the specified charset & line ending.
pub fn native_text_write_file(req: TextWriteRequest) -> Result<TextWriteResult, String> {
    let raw_path = req.path.trim();
    if raw_path.is_empty() {
        return Err("保存路径不能为空".to_string());
    }
    let pb = PathBuf::from(raw_path);
    if pb.is_dir() {
        return Err("目标路径是目录，无法覆盖写入".to_string());
    }
    if let Some(parent) = pb.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("创建目标目录失败: {e}"))?;
        }
    }

    let charset = normalize_charset(req.charset.as_deref().unwrap_or("utf-8"));
    let line_ending = match req
        .line_ending
        .as_deref()
        .unwrap_or("lf")
        .trim()
        .to_ascii_lowercase()
        .as_str()
    {
        "crlf" => "crlf".to_string(),
        "cr" => "cr".to_string(),
        _ => "lf".to_string(),
    };

    let encoded = encode_text_with_charset(&req.content, &charset, &line_ending);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let tmp_name = format!(".netpulse_save_{}_{}.tmp", std::process::id(), nanos);
    let tmp_path = pb
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .map(|p| p.join(&tmp_name))
        .unwrap_or_else(|| PathBuf::from(&tmp_name));

    {
        let mut f = File::create(&tmp_path).map_err(|e| format!("创建临时保存文件失败: {e}"))?;
        f.write_all(&encoded)
            .map_err(|e| format!("写入临时文件失败: {e}"))?;
        let _ = f.sync_all();
    }

    if let Err(rename_err) = fs::rename(&tmp_path, &pb) {
        if pb.exists() {
            let bak_path = pb.with_extension(format!("np_bak_{}", std::process::id()));
            let _ = fs::remove_file(&bak_path);
            if fs::rename(&pb, &bak_path).is_ok() {
                match fs::rename(&tmp_path, &pb) {
                    Ok(()) => {
                        let _ = fs::remove_file(&bak_path);
                    }
                    Err(e2) => {
                        let _ = fs::rename(&bak_path, &pb);
                        let _ = fs::remove_file(&tmp_path);
                        return Err(format!("替换目标文件失败: {e2}"));
                    }
                }
            } else {
                let write_res = fs::write(&pb, &encoded);
                let _ = fs::remove_file(&tmp_path);
                write_res.map_err(|e2| format!("写入目标文件失败: {e2} (原错: {rename_err})"))?;
            }
        } else {
            let _ = fs::remove_file(&tmp_path);
            return Err(format!("保存文件失败: {rename_err}"));
        }
    }

    if let Ok(mut cache) = index_cache().lock() {
        cache.remove(&pb.to_string_lossy().to_string());
    }

    let meta = fs::metadata(&pb).ok();
    let modified_ms = meta
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let file_name = pb
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "untitled.txt".to_string());
    let line_count = req.content.replace("\r\n", "\n").split('\n').count();

    Ok(TextWriteResult {
        path: pb.to_string_lossy().to_string(),
        file_name,
        size_bytes: encoded.len() as u64,
        charset_label: charset_label(&charset).to_string(),
        charset,
        line_ending,
        line_count,
        modified_ms,
    })
}

/// Opens the native OS file picker to select an existing file (Desktop only).
pub fn native_pick_open_file(prompt: Option<String>) -> Result<Option<String>, String> {
    let title_str = prompt
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("打开文件")
        .to_string();

    #[cfg(target_os = "windows")]
    {
        use std::ffi::OsString;
        use std::os::windows::ffi::{OsStrExt, OsStringExt};
        use windows_sys::Win32::UI::Controls::Dialogs::{
            GetOpenFileNameW, OFN_EXPLORER, OFN_FILEMUSTEXIST, OFN_NOCHANGEDIR, OFN_PATHMUSTEXIST,
            OPENFILENAMEW,
        };

        let mut file_buf = vec![0u16; 4096];
        let filter: Vec<u16> = OsString::from(
            "文本/配置/扩展包\0*.txt;*.cfg;*.conf;*.log;*.json;*.yaml;*.yml;*.toml;*.ini;*.xml;*.md;*.sh;*.ps1;*.py;*.csv;*.nppkg;*.zip\0所有文件 (*.*)\0*.*\0\0",
        )
        .encode_wide()
        .collect();
        let title: Vec<u16> = OsString::from(format!("{title_str}\0")).encode_wide().collect();

        let mut ofn: OPENFILENAMEW = unsafe { std::mem::zeroed() };
        ofn.lStructSize = std::mem::size_of::<OPENFILENAMEW>() as u32;
        ofn.lpstrFilter = filter.as_ptr();
        ofn.lpstrFile = file_buf.as_mut_ptr();
        ofn.nMaxFile = file_buf.len() as u32;
        ofn.lpstrTitle = title.as_ptr();
        ofn.Flags = OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;

        let ok = unsafe { GetOpenFileNameW(&mut ofn) };
        if ok == 0 {
            return Ok(None);
        }
        let end = file_buf.iter().position(|&c| c == 0).unwrap_or(file_buf.len());
        let picked = OsString::from_wide(&file_buf[..end])
            .to_string_lossy()
            .to_string();
        Ok((!picked.trim().is_empty()).then_some(picked))
    }

    #[cfg(target_os = "macos")]
    {
        let out = std::process::Command::new("/usr/bin/osascript")
            .args([
                "-e",
                "on run argv",
                "-e",
                "POSIX path of (choose file with prompt (item 1 of argv))",
                "-e",
                "end run",
                "--",
                &title_str,
            ])
            .output()
            .map_err(|e| format!("拉起系统文件选择框失败: {e}"))?;
        if !out.status.success() {
            return Ok(None);
        }
        let path = String::from_utf8_lossy(&out.stdout).trim().to_string();
        Ok((!path.is_empty()).then_some(path))
    }

    #[cfg(target_os = "linux")]
    {
        if let Ok(out) = std::process::Command::new("zenity")
            .args(["--file-selection", &format!("--title={title_str}")])
            .output()
        {
            if out.status.success() {
                let p = String::from_utf8_lossy(&out.stdout).trim().to_string();
                return Ok((!p.is_empty()).then_some(p));
            }
            return Ok(None);
        }
        if let Ok(out) = std::process::Command::new("kdialog")
            .args(["--getopenfilename", ".", "所有文件 (*)"])
            .output()
        {
            if out.status.success() {
                let p = String::from_utf8_lossy(&out.stdout).trim().to_string();
                return Ok((!p.is_empty()).then_some(p));
            }
            return Ok(None);
        }
        Ok(None)
    }

    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        let _ = title_str;
        Ok(None)
    }
}

/// Opens the native OS save-as file dialog (Desktop only).
pub fn native_pick_save_file(
    suggested_name: Option<String>,
    default_dir: Option<String>,
) -> Result<Option<String>, String> {
    let default_name = suggested_name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("config.txt")
        .to_string();

    #[cfg(target_os = "windows")]
    {
        use std::ffi::OsString;
        use std::os::windows::ffi::{OsStrExt, OsStringExt};
        use windows_sys::Win32::UI::Controls::Dialogs::{
            GetSaveFileNameW, OFN_EXPLORER, OFN_NOCHANGEDIR, OFN_OVERWRITEPROMPT,
            OFN_PATHMUSTEXIST, OPENFILENAMEW,
        };

        let mut file_buf = vec![0u16; 4096];
        let name_wide: Vec<u16> = OsString::from(&default_name).encode_wide().collect();
        let copy_len = name_wide.len().min(file_buf.len() - 1);
        file_buf[..copy_len].copy_from_slice(&name_wide[..copy_len]);

        let init_dir_wide: Option<Vec<u16>> = default_dir
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|d| OsString::from(format!("{d}\0")).encode_wide().collect());
        let filter: Vec<u16> = OsString::from(
            "文本与配置文件 (*.txt;*.cfg;*.conf;*.log;*.json;*.yaml)\0*.txt;*.cfg;*.conf;*.log;*.json;*.yaml;*.yml;*.ini;*.md\0所有文件 (*.*)\0*.*\0\0",
        )
        .encode_wide()
        .collect();
        let title: Vec<u16> = OsString::from("另存为\0").encode_wide().collect();

        let mut ofn: OPENFILENAMEW = unsafe { std::mem::zeroed() };
        ofn.lStructSize = std::mem::size_of::<OPENFILENAMEW>() as u32;
        ofn.lpstrFilter = filter.as_ptr();
        ofn.lpstrFile = file_buf.as_mut_ptr();
        ofn.nMaxFile = file_buf.len() as u32;
        if let Some(ref d) = init_dir_wide {
            ofn.lpstrInitialDir = d.as_ptr();
        }
        ofn.lpstrTitle = title.as_ptr();
        ofn.Flags = OFN_EXPLORER | OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;

        let ok = unsafe { GetSaveFileNameW(&mut ofn) };
        if ok == 0 {
            return Ok(None);
        }
        let end = file_buf.iter().position(|&c| c == 0).unwrap_or(file_buf.len());
        let picked = OsString::from_wide(&file_buf[..end])
            .to_string_lossy()
            .to_string();
        Ok((!picked.trim().is_empty()).then_some(picked))
    }

    #[cfg(target_os = "macos")]
    {
        let _ = default_dir;
        let out = std::process::Command::new("/usr/bin/osascript")
            .args([
                "-e",
                "on run argv",
                "-e",
                r#"POSIX path of (choose file name with prompt "另存为" default name (item 1 of argv))"#,
                "-e",
                "end run",
                "--",
                &default_name,
            ])
            .output()
            .map_err(|e| format!("拉起保存对话框失败: {e}"))?;
        if !out.status.success() {
            return Ok(None);
        }
        let path = String::from_utf8_lossy(&out.stdout).trim().to_string();
        Ok((!path.is_empty()).then_some(path))
    }

    #[cfg(target_os = "linux")]
    {
        let seed = default_dir
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|d| PathBuf::from(d).join(&default_name).to_string_lossy().to_string())
            .unwrap_or_else(|| default_name.clone());
        if let Ok(out) = std::process::Command::new("zenity")
            .args([
                "--file-selection",
                "--save",
                "--confirm-overwrite",
                "--title=另存为",
                &format!("--filename={seed}"),
            ])
            .output()
        {
            if out.status.success() {
                let p = String::from_utf8_lossy(&out.stdout).trim().to_string();
                return Ok((!p.is_empty()).then_some(p));
            }
            return Ok(None);
        }
        if let Ok(out) = std::process::Command::new("kdialog")
            .args(["--getsavefilename", &seed])
            .output()
        {
            if out.status.success() {
                let p = String::from_utf8_lossy(&out.stdout).trim().to_string();
                return Ok((!p.is_empty()).then_some(p));
            }
            return Ok(None);
        }
        Ok(None)
    }

    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        let _ = (default_name, default_dir);
        Ok(None)
    }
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
            match_mode: None,
            context_lines: None,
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
            match_mode: None,
            context_lines: None,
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

    #[test]
    fn supports_and_wildcard_and_context_lines_filtering() {
        let p = temp_file("ctx_wildcard.log");
        let content = [
            "line 1 boot",
            "line 2 interface Gi0/0/1 up",
            "line 3 [ERR] interface Gi0/0/2 down",
            "line 4 [ERR] interface Gi0/0/3 down",
            "line 5 recovery started",
            "line 6 all clear",
        ]
        .join("\n");
        fs::write(&p, content.as_bytes()).unwrap();

        assert!(wildcard_match("gi0/0/?*down$", "line 3 [err] interface gi0/0/2 down"));
        assert!(!wildcard_match("^interface*", "line 2 interface gi0/0/1 up"));
        assert!(wildcard_match("^line 2*", "line 2 interface gi0/0/1 up"));

        // AND mode requires both terms
        let and_res = native_log_filter(LogFilterRequest {
            path: p.to_string_lossy().to_string(),
            query: "ERR | Gi0/0/3".to_string(),
            forced_charset: None,
            case_sensitive: Some(false),
            invert_match: Some(false),
            max_preview: Some(100),
            match_mode: Some("and".to_string()),
            context_lines: Some(0),
        })
        .unwrap();
        assert_eq!(and_res.total_matched, 1);
        assert_eq!(and_res.matches[0].line_no, 4);

        // Wildcard + ±1 context lines around adjacent lines 3 and 4 -> lines 2,3,4,5 without duplicates
        let ctx_res = native_log_filter(LogFilterRequest {
            path: p.to_string_lossy().to_string(),
            query: "gi0/0/?*down$".to_string(),
            forced_charset: None,
            case_sensitive: Some(false),
            invert_match: Some(false),
            max_preview: Some(100),
            match_mode: Some("wildcard".to_string()),
            context_lines: Some(1),
        })
        .unwrap();
        assert_eq!(ctx_res.total_matched, 2);
        let line_nos: Vec<usize> = ctx_res.matches.iter().map(|r| r.line_no).collect();
        assert_eq!(line_nos, vec![2, 3, 4, 5]);

        // Regex mode
        let re_res = native_log_filter(LogFilterRequest {
            path: p.to_string_lossy().to_string(),
            query: r"Gi0/0/[23]\s+down$".to_string(),
            forced_charset: None,
            case_sensitive: Some(false),
            invert_match: Some(false),
            max_preview: Some(100),
            match_mode: Some("regex".to_string()),
            context_lines: Some(0),
        })
        .unwrap();
        assert_eq!(re_res.total_matched, 2);

        // Encoding conversion: UTF-8 -> GBK
        let gbk_out = temp_file("converted_gbk.log");
        let conv = native_log_convert_encoding(LogConvertRequest {
            path: p.to_string_lossy().to_string(),
            output_path: Some(gbk_out.to_string_lossy().to_string()),
            source_charset: None,
            target_charset: "gb18030".to_string(),
            line_ending: Some("crlf".to_string()),
        })
        .unwrap();
        assert_eq!(conv.lines_converted, 6);
        assert_eq!(conv.target_charset, "gb18030");
        let _ = fs::remove_file(&gbk_out);

        let _ = fs::remove_file(&p);
    }

    #[test]
    fn reads_and_atomically_writes_text_files_preserving_encoding_and_eol() {
        let p = temp_file("editor_roundtrip.cfg");
        let sample = "sysname 核心-SW01\ninterface GigabitEthernet0/0/1\n description 办公区上联\n";

        let written = native_text_write_file(TextWriteRequest {
            path: p.to_string_lossy().to_string(),
            content: sample.to_string(),
            charset: Some("gb18030".to_string()),
            line_ending: Some("crlf".to_string()),
        })
        .unwrap();
        assert_eq!(written.charset, "gb18030");
        assert_eq!(written.line_ending, "crlf");

        let read_back = native_text_read_file(p.to_string_lossy().to_string(), None).unwrap();
        assert_eq!(read_back.charset, "gb18030");
        assert_eq!(read_back.line_ending, "crlf");
        assert_eq!(read_back.content, sample);

        let written2 = native_text_write_file(TextWriteRequest {
            path: p.to_string_lossy().to_string(),
            content: "hostname CORE-R1\nno ip http server\n".to_string(),
            charset: Some("utf-8-bom".to_string()),
            line_ending: Some("lf".to_string()),
        })
        .unwrap();
        assert_eq!(written2.charset, "utf-8-bom");
        assert_eq!(written2.line_ending, "lf");

        let read_back2 = native_text_read_file(p.to_string_lossy().to_string(), None).unwrap();
        assert_eq!(read_back2.charset, "utf-8-bom");
        assert_eq!(read_back2.line_ending, "lf");
        assert_eq!(read_back2.content, "hostname CORE-R1\nno ip http server\n");

        let _ = fs::remove_file(&p);
    }
}
