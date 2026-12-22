use super::*;
use std::fs;

struct Fixture(std::path::PathBuf);

impl Fixture {
    fn new(key: &str) -> Self {
        let path = std::env::temp_dir().join(format!("ide-symbols-{key}-{}", std::process::id()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }

    fn search(&self, query: &str) -> Vec<Symbol> {
        search(
            self.0.to_str().unwrap(),
            query,
            vec!["ignored".into()],
            || false,
        )
        .unwrap()
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn declarations_use_syntax_and_workspace_filters() {
    let folder = Fixture::new("syntax");
    let root = &folder.0;
    fs::write(
        root.join("A.swift"),
        concat!(
            "\u{feff}// func hidden() {}\r\n",
            "struct EditorView {\r\n",
            "  let visible = \"func fake() {}\"\r\n",
            "  func openEditor() { let local = 42 }\r\n",
            "}\r\n"
        ),
    )
    .unwrap();
    fs::write(
        root.join("b.rs"),
        concat!(
            "pub struct Editor;\n",
            "impl Editor { pub fn edit(&self) {} }\n",
            "enum Mode { Read, Write }\n"
        ),
    )
    .unwrap();
    fs::create_dir(root.join("ignored")).unwrap();
    fs::write(root.join("ignored/temp.rs"), "fn hidden() {}").unwrap();
    fs::write(root.join(".gitignore"), "skipped.rs\n").unwrap();
    fs::write(root.join("skipped.rs"), "fn hidden() {}").unwrap();
    fs::write(root.join("binary.rs"), b"fn hidden() {}\0").unwrap();
    fs::write(root.join("unknown.txt"), "fn hidden() {}").unwrap();
    std::os::unix::fs::symlink(root.join("b.rs"), root.join("alias.rs")).unwrap();
    fs::File::create(root.join("huge.rs"))
        .unwrap()
        .set_len(MAX_PARSE_BYTES as u64 + 1)
        .unwrap();
    assert!(folder.search("hidden").is_empty());
    assert!(folder.search("fake").is_empty());
    assert!(folder.search("local").is_empty());
    assert_eq!(folder.search("visible")[0].line, 2);
    assert_eq!(folder.search("write")[0].title, "Write");
    let hits = folder.search("eDItOR");
    let actual: Vec<_> = hits
        .iter()
        .map(|hit| (hit.path.as_str(), hit.line, hit.title.as_str()))
        .collect();
    assert_eq!(
        actual,
        [
            ("b.rs", 0, "Editor"),
            ("A.swift", 1, "EditorView"),
            ("A.swift", 3, "openEditor")
        ]
    );
}

#[test]
fn unchanged_paths_share_declarations_and_atomic_replacements_invalidate() {
    let folder = Fixture::new("cache");
    let file = folder.0.join("lib.rs");
    fs::write(&file, "fn old() {}").unwrap();
    let mut parser = Parser::new();
    let first = declarations(&file, &mut parser, &|| false).unwrap();
    let second = declarations(&file, &mut parser, &|| false).unwrap();
    assert!(Arc::ptr_eq(&first, &second));
    let stage = folder.0.join("stage");
    fs::write(&stage, "fn new() {}").unwrap();
    fs::rename(&stage, &file).unwrap();
    assert!(folder.search("old").is_empty());
    assert_eq!(folder.search("new")[0].title, "new");
    fs::remove_file(&file).unwrap();
    assert!(folder.search("").is_empty());
}

#[test]
fn cancellation_and_result_limits() {
    let folder = Fixture::new("limits");
    let source: String = (0..2300).map(|i| format!("fn test_{i}() {{}}\n")).collect();
    let file = folder.0.join("lib.rs");
    fs::write(&file, &source).unwrap();
    let root = folder.0.to_str().unwrap();
    assert!(search(root, "", vec![], || true).unwrap().is_empty());
    let mut parser = Parser::new();
    assert!(parse(&mut parser, Grammar::Rust, &source, &|| true).is_none());
    let found = folder.search("");
    assert_eq!(found.len(), RESULTS);
    assert_eq!(found[RESULTS - 1].title, format!("test_{}", RESULTS - 1));
    let declarations = declarations(&file, &mut parser, &|| false).unwrap();
    assert_eq!(declarations.len(), MAX_DECLARATIONS);
}

#[test]
fn cache_evicts_old_entries_with_bounded_memory() {
    let folder = Fixture::new("eviction");
    let stamp = fs::metadata(&folder.0).unwrap();
    let mut cache = Cache::default();
    let entries: Arc<[Declaration]> = vec![Declaration {
        title: "A".repeat(MAX_TITLE_BYTES).into(),
        folded: "a".repeat(MAX_TITLE_BYTES).into(),
        line: 0,
    }]
    .into();
    for i in 0..=MAX_FILES {
        cache.insert(
            &folder.0.join(i.to_string()),
            Stamp::from(&stamp),
            Arc::clone(&entries),
        );
    }
    assert_eq!(cache.order.len(), MAX_FILES);
    assert_eq!(cache.entries.len(), MAX_FILES);
    assert!(!cache.entries.contains_key(folder.0.join("0").as_path()));
    assert!(cache.bytes <= MAX_CACHE_BYTES);
}
