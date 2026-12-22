//! Exercise only the public engine, independent of platform UI and parser.
use ide_core::Document;

#[test]
fn mixed_utf16_edits_agree_with_a_flat_string() {
    let mut text = "let x = \"👩🏽‍💻e\u{301}\"\r\n東京\n".repeat(256);
    let mut doc = Document::new("fixture.txt", &text);
    let replacements = [
        "",
        "z",
        "\n",
        "\r\n",
        "👩🏽‍💻",
        "e\u{301}",
        "אב",
        "\0",
        "☁️",
        "x\ny",
    ];
    // A fixed seed makes failures reproducible. Derive offsets from the
    // reference String, never from the implementation being checked.
    let mut state = 0x197a_b94d_u32;
    let mut choose = |n: usize| {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        state as usize % n
    };
    for step in 0..512 {
        let start_char = choose(text.chars().count() + 1);
        let start = text
            .char_indices()
            .nth(start_char)
            .map_or(text.len(), |(i, _)| i);
        let end = text[start..]
            .char_indices()
            .nth(choose(4))
            .map_or(text.len(), |(i, _)| start + i);
        let offset = text[..start].encode_utf16().count();
        let removed = text[start..end].encode_utf16().count();
        let replacement = replacements[choose(replacements.len())];
        assert!(
            doc.replace(offset..offset + removed, replacement),
            "edit {step}"
        );
        text.replace_range(start..end, replacement);

        assert_eq!(doc.length(), text.encode_utf16().count(), "edit {step}");
        assert_eq!(doc.line_count(), text.split('\n').count(), "edit {step}");
        let expected_row = text[..start].bytes().filter(|&b| b == b'\n').count();
        assert_eq!(doc.line_for_offset(offset), expected_row, "edit {step}");
        let line_byte = text[..start].rfind('\n').map_or(0, |i| i + 1);
        assert_eq!(
            doc.line_start(expected_row),
            text[..line_byte].encode_utf16().count(),
            "edit {step}"
        );
        assert_eq!(
            doc.slice(0..doc.length()).unwrap(),
            text.as_str(),
            "edit {step}"
        );
    }
}

#[test]
fn multi_megabyte_single_line_retains_snapshot_across_split_and_join() {
    let side = "a🔥中".repeat(131_072);
    let source = format!("{side}🌐{side}");
    let mut doc = Document::new("one-line.txt", &source);
    let snapshot = doc.snapshot();
    let middle = side.encode_utf16().count();
    assert_eq!(doc.line_count(), 1);
    assert!(!doc.replace(middle + 1..middle + 2, ""));
    assert!(doc.slice(middle..middle + 1).is_none());
    assert!(doc.replace(middle..middle + 2, "\r\n"));
    assert_eq!(doc.line_count(), 2);
    assert_eq!(doc.line_start(1), middle + 2);
    assert_eq!(doc.line_for_offset(middle + 1), 0);
    assert_eq!(doc.line_for_offset(middle + 2), 1);
    assert_eq!(doc.slice(middle + 2..doc.length()).unwrap(), side.as_str());
    assert!(doc.replace(middle..middle + 2, ""));
    assert_eq!(doc.line_count(), 1);
    assert_eq!(doc.length(), 2 * middle);
    assert_eq!(doc.slice(middle - 1..middle + 1).unwrap(), "中a");
    assert_eq!(
        snapshot.slice(0..snapshot.length()).unwrap(),
        source.as_str()
    );
}
