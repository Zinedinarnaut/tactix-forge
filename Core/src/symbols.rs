//! On-disk declaration index. File traversal and parsing run on the caller's
//! background thread, separate from the live document's highlighting worker.
use crate::{
    syntax::{Grammar, MAX_PARSE_BYTES},
    workspace,
};
use serde::Serialize;
use std::{
    collections::{HashMap, VecDeque},
    fs::{Metadata, OpenOptions},
    io::Read,
    ops::ControlFlow,
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
    sync::{Arc, LazyLock, Mutex},
};
use tree_sitter::{Node, ParseOptions, ParseState, Parser};

const RESULTS: usize = 100;
const MAX_DECLARATIONS: usize = 2048;
const MAX_TITLE_BYTES: usize = 256;
const MAX_FILES: usize = 4096;
const MAX_CACHE_BYTES: usize = 8 * 1024 * 1024;

#[derive(Serialize)]
pub(super) struct Symbol {
    path: String,
    line: usize,
    title: String,
}

struct Declaration {
    line: usize,
    title: Box<str>,
    folded: Box<str>,
}

#[derive(Eq, PartialEq)]
struct Stamp {
    device: u64,
    inode: u64,
    bytes: u64,
    modified: (i64, i64),
    changed: (i64, i64),
}

impl From<&Metadata> for Stamp {
    fn from(info: &Metadata) -> Self {
        Self {
            device: info.dev(),
            inode: info.ino(),
            bytes: info.len(),
            modified: (info.mtime(), info.mtime_nsec()),
            changed: (info.ctime(), info.ctime_nsec()),
        }
    }
}

struct Cached {
    stamp: Stamp,
    symbols: Arc<[Declaration]>,
    bytes: usize,
}

#[derive(Default)]
struct Cache {
    entries: HashMap<Arc<Path>, Cached>,
    order: VecDeque<Arc<Path>>,
    bytes: usize,
}

impl Cache {
    fn get(&self, path: &Path, stamp: &Stamp) -> Option<Arc<[Declaration]>> {
        self.entries
            .get(path)
            .filter(|entry| entry.stamp == *stamp)
            .map(|entry| Arc::clone(&entry.symbols))
    }

    fn insert(&mut self, path: &Path, stamp: Stamp, symbols: Arc<[Declaration]>) {
        let bytes = path.as_os_str().len()
            + size_of::<Cached>()
            + std::mem::size_of_val(&*symbols)
            + symbols
                .iter()
                .map(|item| item.title.len() + item.folded.len())
                .sum::<usize>();
        if bytes > MAX_CACHE_BYTES {
            return;
        }
        if let Some(old) = self.entries.remove(path) {
            self.bytes -= old.bytes;
            self.order.retain(|p| p.as_ref() != path);
        }
        while self.entries.len() >= MAX_FILES || self.bytes + bytes > MAX_CACHE_BYTES {
            let oldest = self.order.pop_front().unwrap();
            self.bytes -= self.entries.remove(&oldest).unwrap().bytes;
        }
        let path: Arc<Path> = path.into();
        self.order.push_back(Arc::clone(&path));
        self.entries.insert(
            path,
            Cached {
                stamp,
                symbols,
                bytes,
            },
        );
        self.bytes += bytes;
    }
}

// Never retain source text or syntax trees. The cache stores paths and
// declaration names only. No lock is held across I/O, parsing or filtering.
static CACHE: LazyLock<Mutex<Cache>> = LazyLock::new(Mutex::default);

fn identifier(node: Node<'_>) -> Option<Node<'_>> {
    match node.kind() {
        "function_declaration"
        | "protocol_function_declaration"
        | "class_declaration"
        | "protocol_declaration"
        | "typealias_declaration"
        | "associatedtype_declaration"
        | "function_item"
        | "function_signature_item"
        | "struct_item"
        | "enum_item"
        | "trait_item"
        | "mod_item"
        | "union_item"
        | "type_item"
        | "macro_definition"
        | "const_item"
        | "static_item"
        | "enum_variant" => node.child_by_field_name("name"),
        "property_declaration"
            if matches!(
                node.parent()?.kind(),
                "source_file" | "class_body" | "enum_class_body" | "protocol_body"
            ) =>
        {
            node.child_by_field_name("name")
        }
        _ => None,
    }
}

fn parse(
    parser: &mut Parser,
    grammar: Grammar,
    source: &str,
    cancelled: &impl Fn() -> bool,
) -> Option<Arc<[Declaration]>> {
    parser.set_language(&grammar.language()).ok()?;
    let mut progress = |_: &ParseState| {
        if cancelled() {
            ControlFlow::Break(())
        } else {
            ControlFlow::Continue(())
        }
    };
    let tree = parser.parse_with_options(
        &mut |offset, _| source.as_bytes().get(offset..).unwrap_or_default(),
        None,
        Some(ParseOptions::new().progress_callback(&mut progress)),
    )?;
    let mut result = Vec::new();
    let mut cursor = tree.walk();
    let mut visits = 0;
    loop {
        visits += 1;
        if visits % 256 == 0 && cancelled() {
            return None;
        }
        let node = cursor.node();
        if let Some(id) = identifier(node)
            && (1..=MAX_TITLE_BYTES).contains(&id.byte_range().len())
            && let Some(title) = source.get(id.byte_range())
            && !title.contains(['\n', '\r'])
        {
            result.push(Declaration {
                line: id.start_position().row,
                title: title.into(),
                folded: title.to_lowercase().into_boxed_str(),
            });
            if result.len() == MAX_DECLARATIONS {
                break;
            }
        }
        if !matches!(node.kind(), "function_body" | "block" | "statements")
            && cursor.goto_first_child()
        {
            continue;
        }
        while !cursor.goto_next_sibling() {
            if !cursor.goto_parent() {
                return Some(result.into());
            }
        }
    }
    Some(result.into())
}

fn declarations(
    path: &Path,
    parser: &mut Parser,
    cancelled: &impl Fn() -> bool,
) -> Option<Arc<[Declaration]>> {
    let grammar = Grammar::detect(path)?;
    let info = path.symlink_metadata().ok()?;
    if !info.is_file() || info.len() > MAX_PARSE_BYTES as u64 {
        return None;
    }
    let stamp = Stamp::from(&info);
    if let Some(symbols) = CACHE.lock().ok()?.get(path, &stamp) {
        return Some(symbols);
    }
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .ok()?;
    let mut source = String::new();
    file.take(MAX_PARSE_BYTES as u64 + 1)
        .read_to_string(&mut source)
        .ok()?;
    if source.len() > MAX_PARSE_BYTES
        || source.as_bytes().contains(&0)
        || stamp != Stamp::from(&path.symlink_metadata().ok()?)
        || cancelled()
    {
        return None;
    }
    let text = source.strip_prefix('\u{feff}').unwrap_or(&source);
    let symbols = parse(parser, grammar, text, cancelled)?;
    CACHE.lock().ok()?.insert(path, stamp, Arc::clone(&symbols));
    Some(symbols)
}

pub(super) fn search(
    root: &str,
    query: &str,
    excluded: Vec<String>,
    cancelled: impl Fn() -> bool,
) -> Option<Vec<Symbol>> {
    let mut parser = Parser::new();
    let query = query.to_lowercase();
    let mut ranked = [Vec::new(), Vec::new(), Vec::new()];
    'files: for path in workspace::files(root, excluded, &cancelled)? {
        let Some(symbols) = declarations(&path, &mut parser, &cancelled) else {
            continue;
        };
        let Some(relative) = workspace::relative(root, &path) else {
            continue;
        };
        for item in symbols.iter() {
            let rank = if query.is_empty() || *item.folded == query {
                0
            } else if item.folded.starts_with(&query) {
                1
            } else if item.folded.contains(&query) {
                2
            } else {
                continue;
            };
            if ranked[rank].len() < RESULTS {
                ranked[rank].push(Symbol {
                    path: relative.clone(),
                    line: item.line,
                    title: item.title.to_string(),
                });
            }
            if ranked[0].len() == RESULTS {
                break 'files;
            }
        }
    }
    if cancelled() {
        return Some(Vec::new());
    }
    Some(ranked.into_iter().flatten().take(RESULTS).collect())
}

#[cfg(test)]
#[path = "symbol_tests.rs"]
mod tests;
