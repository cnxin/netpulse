//! Cross-platform & Windows end-to-end integration tests for NetPulse self-updater mechanics.
//! Covers Chinese/bracket paths, atomic in-place binary swap, failure rollback, `.old` cleanup,
//! ZIP single-exe extraction, and stale cache pruning.

use std::fs;
use std::io::Write;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

use netpulse_core::updater::{
    cleanup_stale_artifacts, compute_file_sha256, delete_old_siblings, extract_exe_from_zip,
    parse_content_range_total, rollback_binary_swap, swap_binary_in_place,
};

fn unique_test_dir(tag: &str) -> PathBuf {
    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    std::env::temp_dir().join(format!("netpulse_e2e_{}_{}_测试目录[v3]", tag, ts))
}

#[test]
fn e2e_atomic_swap_rollback_and_old_cleanup_in_cjk_bracket_path() {
    let dir = unique_test_dir("swap");
    fs::create_dir_all(&dir).unwrap();

    let current_exe = dir.join("NetPulse.exe");
    let staged_new = dir.join("NetPulse.new.exe");
    let v1_bytes = b"MZ-NETPULSE-OLD-VERSION-20";
    let v2_bytes = b"MZ-NETPULSE-NEW-VERSION-21";
    fs::write(&current_exe, v1_bytes).unwrap();
    fs::write(&staged_new, v2_bytes).unwrap();

    let sha_v2 = compute_file_sha256(&staged_new).unwrap();
    assert_eq!(sha_v2.len(), 64);

    // 1. Atomic swap replaces NetPulse.exe with v2 and keeps NetPulse.exe.old
    let backup_old = swap_binary_in_place(&staged_new, &current_exe).unwrap();
    assert!(backup_old.is_file());
    assert_eq!(fs::read(&current_exe).unwrap(), v2_bytes);
    assert_eq!(fs::read(&backup_old).unwrap(), v1_bytes);

    // 2. Simulated health-check failure rolls back cleanly to v1
    rollback_binary_swap(&current_exe, &backup_old);
    assert_eq!(fs::read(&current_exe).unwrap(), v1_bytes);
    assert!(!backup_old.exists());

    // 3. Re-apply swap and simulate new process startup cleaning sibling .old files
    fs::write(&staged_new, v2_bytes).unwrap();
    let backup_old_2 = swap_binary_in_place(&staged_new, &current_exe).unwrap();
    assert!(backup_old_2.is_file());
    delete_old_siblings(&current_exe);
    assert!(!backup_old_2.exists());
    assert_eq!(fs::read(&current_exe).unwrap(), v2_bytes);

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn e2e_zip_extraction_range_header_and_stale_cache_pruning() {
    let dir = unique_test_dir("zip");
    fs::create_dir_all(&dir).unwrap();

    // Build a real portable zip containing NetPulse.exe
    let zip_path = dir.join("NetPulse-v3.0.0-alpha.21-windows-x64.zip");
    let exe_payload = b"PORTABLE-EXE-BINARY-PAYLOAD-ALPHA-21";
    {
        let file = fs::File::create(&zip_path).unwrap();
        let mut zw = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);
        zw.start_file("NetPulse.exe", opts).unwrap();
        zw.write_all(exe_payload).unwrap();
        zw.finish().unwrap();
    }

    let extracted = dir.join("extracted_netpulse.exe");
    extract_exe_from_zip(&zip_path, &extracted).unwrap();
    assert_eq!(fs::read(&extracted).unwrap(), exe_payload);

    // Verify HTTP 206 Content-Range parser
    assert_eq!(parse_content_range_total("bytes 524288-9720112/9720113"), Some(9_720_113));
    assert_eq!(parse_content_range_total("bytes 0-100/*"), None);

    // Create stale older-version artifacts and ensure cleanup removes <= current version
    let old_pkg = dir.join("NetPulse-v3.0.0-alpha.18-windows-x64.zip");
    let cur_pkg = dir.join("NetPulse-v3.0.0-alpha.21-windows-x64.part");
    let newer_pkg = dir.join("NetPulse-v3.0.0-alpha.25-windows-x64.zip");
    fs::write(&old_pkg, b"old").unwrap();
    fs::write(&cur_pkg, b"part").unwrap();
    fs::write(&newer_pkg, b"newer").unwrap();

    let removed = cleanup_stale_artifacts(Some(&dir), "3.0.0-alpha.21");
    assert!(removed >= 2);
    assert!(!old_pkg.exists());
    assert!(newer_pkg.exists());

    let _ = fs::remove_dir_all(&dir);
}
