//! Topplecue: times a domino run so every branch's finale falls on its cue.

pub mod parse;
pub mod physics;
pub mod plan;
pub mod report;

use std::path::Path;

/// Largest file `read_input` accepts.
pub const MAX_FILE_BYTES: u64 = parse::MAX_INPUT_BYTES as u64;

/// Read a run file: regular files only (no symlinks, devices or pipes), size capped.
pub fn read_input(path: &Path) -> Result<String, String> {
    let meta = std::fs::symlink_metadata(path).map_err(|e| format!("cannot open {}: {e}", path.display()))?;
    if !meta.file_type().is_file() {
        return Err(format!("{} is not a regular file", path.display()));
    }
    if meta.len() > MAX_FILE_BYTES {
        return Err(format!("{} is larger than {MAX_FILE_BYTES} bytes", path.display()));
    }
    let bytes = std::fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    if bytes.len() as u64 > MAX_FILE_BYTES {
        return Err("file grew while reading".into());
    }
    String::from_utf8(bytes).map_err(|_| "file is not UTF-8 text".to_string())
}

/// Check where an SVG may be written: a `.svg` name, not a symlink or
/// directory, inside an existing directory.
pub fn check_output(path: &Path) -> Result<(), String> {
    if path.extension().and_then(|e| e.to_str()) != Some("svg") {
        return Err("output file must end in .svg".into());
    }
    if let Ok(meta) = std::fs::symlink_metadata(path) {
        if !meta.file_type().is_file() {
            return Err(format!("{} exists and is not a regular file", path.display()));
        }
    }
    let parent = path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."));
    if !parent.is_dir() {
        return Err(format!("folder {} does not exist", parent.display()));
    }
    Ok(())
}
