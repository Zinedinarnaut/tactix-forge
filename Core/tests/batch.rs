use ide_core::Document;
use std::cell::Cell;

#[test]
fn nonoverlapping_occurrences_match_a_flat_reference_across_rope_boundaries() {
    let repeated = "e\u{301} 🌏\r\nfoofoofooA\0א".repeat(3_500);
    let long = "🤝ab".repeat(4_000);
    let source = format!("{}{}{}{}", repeated, long, long, repeated);
    let doc = Document::new("fixture.txt", &source);
    for query in [
        "foofoo",
        "foo",
        "🌏\r\nf",
        "\r\n",
        "A\0אe",
        "é",
        "אe\u{301}",
        &long,
    ] {
        let mut expected = vec![];
        let mut through = 0;
        let mut offset = 0;
        for (i, _) in source.match_indices(query) {
            offset += source[through..i].encode_utf16().count();
            through = i;
            expected.push(offset);
        }
        let actual = doc.occurrences(query, usize::MAX, || false);
        assert_eq!(actual, expected);
        assert_eq!(
            doc.occurrences(query, 2, || false),
            expected[..expected.len().min(2)]
        );
    }
    assert!(doc.occurrences("", 2, || false).is_empty());
    assert!(doc.occurrences("foo", 0, || false).is_empty());
    let polls = Cell::new(0);
    let cancelled = doc.occurrences("foo", usize::MAX, || {
        polls.set(polls.get() + 1);
        polls.get() == 40
    });
    assert_eq!(polls.get(), 40);
    assert!(cancelled.is_empty(), "partial matches must be discarded");
}

#[test]
fn adjacent_and_tied_insertions_keep_their_order_and_original_offsets() {
    let source = "🌏 test\r\n\nend";
    let mut doc = Document::new("file.txt", source);
    let old = doc.snapshot();
    assert_eq!(doc.line_end(0), 7);
    assert_eq!(doc.line_end(1), 9);
    assert_eq!(doc.line_offset(0, 1), 0);
    assert_eq!(doc.line_offset(0, 7), 7);
    assert_eq!(doc.line_offset(1, usize::MAX), 9);
    assert_eq!(doc.line_offset(usize::MAX, usize::MAX), doc.length());
    assert!(doc.replace_many(&[]));
    for bad in [
        [(3..4, ""), (1..2, "")],
        [(3..6, ""), (5..5, "x")],
        [(1..1, ""), (7..8, "")],
        [(4..4, "x"), (usize::MAX..usize::MAX, "y")],
    ] {
        assert!(!doc.replace_many(&bad));
        assert_eq!(doc.slice(0..doc.length()).unwrap(), source);
    }
    assert!(doc.replace_many(&[
        (0..2, "é"),
        (2..2, "1"),
        (2..2, "2"),
        (2..3, "!"),
        (3..7, "🙂"),
        (7..9, "\n"),
        (13..13, "終"),
    ]));
    assert_eq!(doc.slice(0..doc.length()).unwrap(), "é12!🙂\n\nend終");
    assert_eq!(old.slice(0..old.length()).unwrap(), source);
}
