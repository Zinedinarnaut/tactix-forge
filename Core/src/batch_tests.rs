use super::*;

#[test]
fn failed_batch_preserves_text_revision_and_tree() {
    let source = "let 🐈 = 1\r\n";
    let mut doc = Document::new("file.swift", source);
    let original = parsed(&doc);
    assert!(!original.is_empty());
    let valid = IdeEdit {
        start: 9,
        end: 10,
        offset: 0,
        bytes: 1,
    };
    let mut edits = [
        IdeEdit {
            start: 5,
            end: 6,
            offset: 0,
            bytes: 1,
        }, // inside surrogate pair
        valid,
    ];
    let mut attempt = |edits: &[IdeEdit], input: &[u8], error: Error| {
        unsafe {
            assert!(!ide_replace_many(
                Some(&mut doc),
                edits.as_ptr(),
                edits.len(),
                input.as_ptr(),
                input.len()
            ));
        }
        assert_eq!(ide_last_error(), error as u32);
        assert_eq!(doc.revision, 1);
        assert_eq!(doc.slice(0..doc.length()).unwrap(), source);
        assert_eq!(parsed(&doc), original);
        assert!(doc.syntax.as_ref().unwrap().current_tree(1).is_some());
    };
    attempt(&edits, b"k", Error::InvalidRange);
    edits[0].start = 3;
    edits[0].end = 10;
    attempt(&edits, b"k", Error::InvalidRange);
    edits[0].end = 4;
    attempt(&edits, &[0xff], Error::InvalidUtf8);
    attempt(&edits, "é".as_bytes(), Error::InvalidArgument);
    edits[0].offset = usize::MAX;
    attempt(&edits, b"k", Error::InvalidArgument);
    edits[0].offset = 0;
    PANIC_AFTER_EDIT.set(true);
    attempt(&edits, b"k", Error::Internal);

    assert!(doc.replace_many(&[(0..3, "var"), (9..10, "42")]));
    assert_eq!(doc.revision, 2);
    assert_eq!(doc.slice(0..doc.length()).unwrap(), "var 🐈 = 42\r\n");
    let expected = parsed(&Document::new("file.swift", &doc.text.to_string()));
    assert_eq!(parsed(&doc), expected);
}

#[test]
fn multi_row_batches_match_full_parse_even_after_coalescing() {
    for (path, line) in [
        ("file.swift", "let x = 1 // 🐈\r\n"),
        ("file.rs", "let x = 1; // 🐈\n"),
    ] {
        let mut doc = Document::new(path, &line.repeat(128));
        assert!(!parsed(&doc).is_empty());
        for iteration in 0..12 {
            let mut edits = Vec::new();
            let name = if iteration % 2 == 0 { "naïve" } else { "x" };
            let removed = if iteration % 2 == 0 { 1 } else { 5 };
            for row in (3..122).step_by(3) {
                let start = doc.line_start(row) + 4;
                edits.push((start..start + removed, name));
                edits.push((start + removed + 3..start + removed + 4, "7"));
            }
            assert!(doc.replace_many(&edits));
            assert_eq!(doc.revision, iteration + 2);
        }
        let first = doc.line_start(11);
        let last = doc.line_start(100);
        assert!(doc.replace_many(&[(first..first, "/*\n"), (last..last, "\n*/")]));
        let expected = parsed(&Document::new(path, &doc.text.to_string()));
        assert_eq!(parsed(&doc), expected);
    }
}

#[test]
fn c_abi_batch_and_search_validate_borrowed_inputs() {
    let mut doc = Document::new("", "abab");
    let mut count = 8;
    unsafe {
        assert!(ide_replace_many(
            Some(&mut doc),
            ptr::null(),
            0,
            ptr::null(),
            0
        ));
        assert_eq!(ide_revision(Some(&doc)), 1);
        assert!(!ide_replace_many(
            Some(&mut doc),
            ptr::null(),
            1,
            ptr::null(),
            0
        ));
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
        assert!(!ide_replace_many(None, ptr::null(), 0, ptr::null(), 0));
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
        assert!(ide_occurrences(Some(&doc), ptr::null(), 2, 8, None, Some(&mut count)).is_null());
        assert_eq!(count, 0);
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
        assert!(ide_occurrences(Some(&doc), c"ab".as_ptr(), 2, 8, None, None).is_null());
        assert_eq!(ide_last_error(), Error::InvalidArgument as u32);
        extern "C" fn cancel() -> bool {
            true
        }
        assert!(
            ide_occurrences(
                Some(&doc),
                c"ab".as_ptr(),
                2,
                8,
                Some(cancel),
                Some(&mut count)
            )
            .is_null()
        );
        assert_eq!(ide_last_error(), Error::Ok as u32);
        assert_eq!(count, 0);
        ide_offsets_free(ptr::null_mut(), 0);
    }
}
