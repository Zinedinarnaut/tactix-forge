use super::*;
use std::fs;
use std::time::{Duration, Instant};

#[test]
fn c_abi_preserves_unicode_and_embedded_nuls() {
    let source = "A🧭\0\r\nβ\n";
    unsafe {
        let handle = ide_new(c"foo.txt".as_ptr(), source.as_ptr().cast(), source.len());
        assert!(!handle.is_null());
        let doc = &mut *handle;
        assert_eq!(ide_length(Some(doc)), 8);
        assert_eq!(ide_line_count(Some(doc)), 3);
        assert_eq!(ide_line_start(Some(doc), 1), 6);
        assert_eq!(ide_line_start(Some(doc), usize::MAX), 8);
        assert_eq!(ide_line_for_offset(Some(doc), 8), 2);
        assert_eq!(ide_line_for_offset(Some(doc), 5), 0);
        assert!(ide_text(Some(doc), 1, 2, None).is_null());
        assert!(!ide_replace(Some(doc), 2, 3, ptr::null(), 0));
        assert!(!ide_replace(Some(doc), 9, 9, ptr::null(), 0));
        assert!(!ide_replace(Some(doc), 0, 1, [0xffu8].as_ptr().cast(), 1));
        assert_eq!(ide_revision(Some(doc)), 1);
        let mut size = 0;
        let text = ide_text(Some(doc), 0, 8, Some(&mut size));
        assert_eq!(
            slice::from_raw_parts(text.cast::<u8>(), size),
            source.as_bytes()
        );
        assert_eq!(*text.add(size), 0);
        ide_string_free(text);
        assert!(ide_replace(Some(doc), 1, 3, c"abc".as_ptr(), 3));
        assert!(ide_replace(Some(doc), 4, 5, ptr::null(), 0));
        assert_eq!(ide_revision(Some(doc)), 3);
        assert_eq!(ide_parsed_revision(Some(doc)), 3);
        assert_eq!(doc.slice(0..8).unwrap(), "Aabc\r\nβ\n");
        ide_free(handle);
    }
}

fn parsed(doc: &Document) -> Vec<Span> {
    let start = Instant::now();
    while ide_parsed_revision(Some(doc)) != ide_revision(Some(doc)) {
        assert!(
            start.elapsed() < Duration::from_secs(15),
            "Parser timed out"
        );
        std::thread::sleep(Duration::from_millis(1));
    }
    let mut count = 0;
    let ptr = ide_highlights(Some(doc), 0, doc.length(), Some(&mut count));
    if ptr.is_null() {
        assert_eq!(count, 0);
        return vec![];
    }
    let result = unsafe { slice::from_raw_parts(ptr, count) }.to_vec();
    unsafe { ide_spans_free(ptr, count) };
    assert!(result.windows(2).all(|s| s[0].end <= s[1].start));
    assert!(
        result
            .iter()
            .all(|s| s.start < s.end && s.end <= doc.length())
    );
    result
}

#[test]
fn swift_and_rust_queries_highlight_by_utf16_offsets() {
    for (path, source, keyword) in [
        ("Main.swift", "// 🐱\nfunc foo() { let x = 17 }", "func"),
        ("file.rs", "// 🐱\nfn foo() { let x = 17; }", "fn"),
    ] {
        let doc = Document::new(path, source);
        let all = parsed(&doc);
        for (text, kind) in [(keyword, 1), ("// 🐱", 3), ("foo", 6), ("17", 4)] {
            assert!(
                all.iter()
                    .any(|s| s.kind == kind && doc.slice(s.start..s.end).unwrap() == text),
                "{path}: missing {text:?} in {all:?}"
            );
        }
        let mut count = 0;
        let ptr = ide_highlights(Some(&doc), 6, 7, Some(&mut count));
        assert_eq!(count, 1);
        assert_eq!(unsafe { (*ptr).start }, 6);
        unsafe { ide_spans_free(ptr, count) };
    }
}

#[test]
fn coalesced_edits_and_multiline_changes_match_full_reparse() {
    let source = "let x = 1\nlet text = \"🌐\"\nlet p = 54\n".repeat(60);
    let mut doc = Document::new("app.swift", &source);
    assert!(!parsed(&doc).is_empty());
    for n in 0..120 {
        let pos = doc.line_start(5) + 4;
        assert!(doc.replace(pos..pos, if n % 2 == 0 { "a" } else { "ü" }));
        let mut count = 0;
        let spans = ide_highlights(
            Some(&doc),
            doc.line_start(31),
            doc.line_start(40),
            Some(&mut count),
        );
        assert!(count > 0);
        unsafe { ide_spans_free(spans, count) };
    }
    for (line, removed, replacement) in [
        (6, 0, "/* 🧑🏽‍💻 comment\n"),
        (10, 0, " */\n"),
        (8, 3, "multiline"),
        (6, 2, "//"),
        (10, 3, ""),
        (1, 1, "var foo = 42\n// "),
        (178, 0, "// last"),
    ] {
        let pos = doc.line_start(line);
        assert!(doc.replace(pos..pos + removed, replacement));
        let actual = parsed(&doc);
        let source = doc.text.to_string();
        let expected = parsed(&Document::new("app.swift", &source));
        assert_eq!(actual, expected, "failed incremental edit on line {line}");
    }
    assert!(doc.replace(0..doc.length(), ""));
    assert!(parsed(&doc).is_empty());
    assert_eq!(doc.line_count(), 1);
}

#[test]
fn workspace_search_obeys_ignore_rules_binary_detection_and_limits() {
    let root = std::env::temp_dir().join(format!(
        "ide-core-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::create_dir_all(root.join("src")).unwrap();
    fs::create_dir_all(root.join("target")).unwrap();
    fs::write(root.join(".gitignore"), "ignored.txt\n").unwrap();
    fs::write(root.join(".ignore"), "omit.txt\n").unwrap();
    fs::write(root.join("ignored.txt"), "a.*b").unwrap();
    fs::write(root.join("omit.txt"), "a.*b").unwrap();
    fs::write(root.join("target/output.bin"), "a.*b").unwrap();
    fs::write(root.join("src/binary"), "a.*b\0").unwrap();
    fs::write(root.join("src/a.txt"), "test\r\n🌐 A.*b  a.*B").unwrap();
    std::os::unix::fs::symlink(root.join("src/a.txt"), root.join("link")).unwrap();
    let path = std::ffi::CString::new(root.to_str().unwrap()).unwrap();
    unsafe fn decode(ptr: *mut c_char) -> serde_json::Value {
        let data = unsafe { CStr::from_ptr(ptr) }.to_bytes();
        let value = serde_json::from_slice(data).unwrap();
        unsafe { ide_string_free(ptr) };
        value
    }
    let index = unsafe { decode(ide_index(path.as_ptr())) };
    let search =
        |limit| unsafe { decode(ide_search(path.as_ptr(), c"a.*b".as_ptr(), limit, None)) };
    assert_eq!(
        index,
        serde_json::json!([".gitignore", ".ignore", "src/a.txt", "src/binary"])
    );
    extern "C" fn stop() -> bool {
        true
    }
    let canceled = unsafe { decode(ide_search(path.as_ptr(), c"a.*b".as_ptr(), 10, Some(stop))) };
    assert_eq!(canceled, serde_json::json!([]));
    let hits = search(10);
    assert_eq!(hits.as_array().unwrap().len(), 2);
    assert_eq!(
        hits[0],
        serde_json::json!({"path":"src/a.txt","line":1,"column":3,"length":4,"preview":"🌐 A.*b  a.*B","matched":"A.*b"})
    );
    assert_eq!(hits[1]["column"], 9);
    assert_eq!(search(1).as_array().unwrap().len(), 1);
    unsafe {
        let hidden = c"[\"src\"]".as_ptr();
        let empty = c"[]".as_ptr();
        assert_eq!(
            decode(ide_index_filtered(path.as_ptr(), hidden, None)),
            serde_json::json!([".gitignore", ".ignore"])
        );
        assert_eq!(
            decode(ide_index_filtered(path.as_ptr(), empty, Some(stop))),
            serde_json::json!([])
        );
        for (rules, cancel) in [
            (hidden, None),
            (empty, Some(stop as extern "C" fn() -> bool)),
        ] {
            assert_eq!(
                decode(ide_search_filtered(
                    path.as_ptr(),
                    c"a.*b".as_ptr(),
                    5,
                    rules,
                    cancel
                )),
                serde_json::json!([])
            );
        }
        assert!(ide_index_filtered(path.as_ptr(), c"{}".as_ptr(), None).is_null());
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn saving_snapshot_survives_further_edits_and_document_close() {
    let source = "let greeting = \"Hello, 世界!\"\n".repeat(400);
    let mut doc = Document::new("app.swift", &source);
    assert!(doc.replace(0..3, "var"));
    let saved = unsafe { Box::from_raw(ide_snapshot(Some(&doc))) };
    assert_eq!(ide_revision(Some(&saved)), ide_revision(Some(&doc)));
    assert!(saved.syntax.is_none());
    let save = std::thread::spawn(move || {
        let mut size = 0;
        let ptr = ide_text(Some(&saved), 0, saved.length(), Some(&mut size));
        let result = unsafe { slice::from_raw_parts(ptr.cast::<u8>(), size) }.to_vec();
        unsafe { ide_string_free(ptr) };
        result
    });
    assert!(doc.replace(0..doc.length(), "let b = 9"));
    drop(doc);
    assert_eq!(
        save.join().unwrap(),
        source.replacen("let", "var", 1).as_bytes()
    );
}

#[test]
fn abi_numbers_and_span_layout_match_header() {
    let header = include_str!("../include/IdeCore.h");
    for (name, value) in [
        ("IDE_CORE_ABI_VERSION", ide_abi_version()),
        ("IDE_OK", Error::Ok as u32),
        ("IDE_INVALID_ARGUMENT", Error::InvalidArgument as u32),
        ("IDE_INVALID_UTF8", Error::InvalidUtf8 as u32),
        ("IDE_INVALID_RANGE", Error::InvalidRange as u32),
        ("IDE_IO_ERROR", Error::Io as u32),
        ("IDE_ALLOCATION_FAILURE", Error::Allocation as u32),
        ("IDE_INTERNAL_ERROR", Error::Internal as u32),
    ] {
        let literal = format!("{value}u");
        assert!(
            header
                .lines()
                .any(|line| line.split_whitespace().eq(["#define", name, &literal])),
            "ABI drift for {name}"
        );
    }
    assert_eq!(ide_abi_version(), 1);
    assert_eq!(size_of::<Span>(), 24);
    assert_eq!(std::mem::offset_of!(Span, start), 0);
    assert_eq!(std::mem::offset_of!(Span, end), 8);
    assert_eq!(std::mem::offset_of!(Span, kind), 16);
}

#[test]
fn null_handles_and_invalid_inputs_fail_without_returning_stale_counts() {
    assert_eq!(ide_length(None), 0);
    assert_eq!(ide_line_count(None), 0);
    assert_eq!(ide_line_start(None, 5), 0);
    assert_eq!(ide_line_for_offset(None, 5), 0);
    assert_eq!(ide_revision(None), 0);
    assert_eq!(ide_parsed_revision(None), 0);
    assert!(ide_snapshot(None).is_null());
    assert_eq!(ide_last_error(), Error::InvalidArgument as u32);

    let mut bytes = usize::MAX;
    assert!(ide_text(None, 0, 1, Some(&mut bytes)).is_null());
    assert_eq!(bytes, 0);
    assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
    let mut count = usize::MAX;
    assert!(ide_highlights(None, 0, 1, Some(&mut count)).is_null());
    assert_eq!(count, 0);

    unsafe {
        assert!(!ide_replace(None, 0, 0, ptr::null(), 0));
        assert!(ide_index(ptr::null()).is_null());
        assert!(ide_search(c".".as_ptr(), ptr::null(), 1, None).is_null());
        assert!(ide_new(ptr::null(), ptr::null(), 1).is_null());
        assert!(ide_new(ptr::null(), c"a".as_ptr(), usize::MAX).is_null());
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
        assert!(ide_new(c"\xff".as_ptr(), ptr::null(), 0).is_null());
        assert_eq!(ide_last_error(), Error::InvalidUtf8 as u32);

        let handle = ide_new(ptr::null(), ptr::null(), 0);
        assert!(!handle.is_null());
        assert_eq!(ide_last_error(), Error::Ok as u32);
        let doc = &*handle;
        assert!(ide_highlights(Some(doc), 0, 0, None).is_null());
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
        assert!(ide_highlights(Some(doc), 0, 0, Some(&mut count)).is_null());
        assert_eq!(ide_last_error(), Error::Ok as u32);
        assert!(ide_text(Some(doc), 0, 1, Some(&mut bytes)).is_null());
        assert_eq!(ide_last_error(), Error::InvalidRange as u32);
        let empty = ide_text(Some(doc), 0, 0, Some(&mut bytes));
        ide_free(handle);
        assert!(!empty.is_null());
        assert_eq!(bytes, 0);
        assert_eq!(*empty, 0);
        ide_string_free(empty);
        ide_free(ptr::null_mut());
        ide_string_free(ptr::null_mut());
        ide_spans_free(ptr::null_mut(), 0);
        assert_eq!(ide_last_error(), Error::Ok as u32);
    }
}

#[test]
fn error_is_thread_local_and_cleared_on_success() {
    let doc = Document::new("file.txt", "abc");
    assert!(ide_text(Some(&doc), 4, 0, None).is_null());
    let _ = ide_abi_version();
    assert_eq!(ide_last_error(), Error::InvalidRange as u32);
    std::thread::spawn(|| {
        assert_eq!(ide_last_error(), Error::Ok as u32);
        assert!(ide_snapshot(None).is_null());
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
    })
    .join()
    .unwrap();
    assert_eq!(ide_last_error(), Error::InvalidRange as u32);
    assert_eq!(ide_length(Some(&doc)), 3);
    assert_eq!(ide_last_error(), Error::Ok as u32);
}

#[test]
fn unwinding_edit_preserves_unsaved_text_revision_and_future_saves() {
    let mut doc = Document::new("file.rs", "fn main() {}");
    unsafe {
        assert!(ide_replace(Some(&mut doc), 3, 7, c"changed".as_ptr(), 7));
        let revision = ide_revision(Some(&doc));
        assert!(!ide_replace(Some(&mut doc), 3, 99, ptr::null(), 0));
        assert_eq!(ide_last_error(), Error::InvalidRange as u32);
        assert!(doc.syntax.is_some());

        PANIC_AFTER_EDIT.set(true);
        assert!(!ide_replace(Some(&mut doc), 3, 10, c"lost".as_ptr(), 4));
        assert_eq!(ide_last_error(), Error::Internal as u32);
        assert_eq!(ide_revision(Some(&doc)), revision);
        assert_eq!(ide_parsed_revision(Some(&doc)), revision);
        assert!(doc.syntax.is_none());

        let snapshot = ide_snapshot(Some(&doc));
        assert!(!snapshot.is_null());
        assert!(ide_replace(Some(&mut doc), 3, 10, c"next".as_ptr(), 4));
        assert_eq!(ide_revision(Some(&doc)), revision + 1);
        assert_eq!(doc.slice(0..doc.length()).unwrap(), "fn next() {}");
        let saved = ide_text(Some(&*snapshot), 0, ide_length(Some(&*snapshot)), None);
        ide_free(snapshot);
        assert!(!saved.is_null());
        assert_eq!(CStr::from_ptr(saved), c"fn changed() {}");
        ide_string_free(saved);
    }
}

#[test]
fn unwind_during_error_cleanup_is_contained() {
    struct Payload;
    impl Drop for Payload {
        fn drop(&mut self) {
            panic!("error while destroying a panic payload");
        }
    }
    let result: bool = boundary(|| std::panic::panic_any(Payload));
    assert!(!result);
    assert_eq!(ide_last_error(), Error::Internal as u32);
}

#[path = "batch_tests.rs"]
mod batch;
