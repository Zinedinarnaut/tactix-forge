use ignore::WalkBuilder;
use regex::RegexBuilder;
use serde::Serialize;
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

fn entries<'a>(
    root: &str,
    excluded: Vec<String>,
    cancelled: &'a impl Fn() -> bool,
) -> Option<impl Iterator<Item = ignore::DirEntry> + 'a> {
    fs::read_dir(root).ok()?;
    let excluded: HashSet<_> = excluded
        .into_iter()
        .map(|path| Path::new(root).join(path))
        .collect();
    let walker = WalkBuilder::new(root)
        .hidden(false)
        .require_git(false)
        .follow_links(false)
        .sort_by_file_name(Ord::cmp)
        .filter_entry(move |entry| {
            if entry.depth() == 0 {
                return true;
            }
            let name = entry.file_name().to_str().unwrap_or("");
            !matches!(name, ".git" | ".DS_Store")
                && !(entry.file_type().is_some_and(|ty| ty.is_dir())
                    && (matches!(name, ".build" | "target" | "node_modules" | "DerivedData")
                        || excluded.contains(entry.path())))
        })
        .build();
    Some(walker.take_while(|_| !cancelled()).filter_map(Result::ok))
}

pub(super) fn files<'a>(
    root: &str,
    excluded: Vec<String>,
    cancelled: &'a impl Fn() -> bool,
) -> Option<impl Iterator<Item = PathBuf> + 'a> {
    Some(
        entries(root, excluded, cancelled)?
            .filter(|entry| entry.file_type().is_some_and(|ty| ty.is_file()))
            .map(|entry| entry.into_path()),
    )
}

/// Slash-terminated directory entries preserve empty folders without a second walk.
pub fn tree(
    root: &str,
    excluded: Vec<String>,
    cancelled: impl Fn() -> bool,
) -> Option<Vec<String>> {
    let paths = entries(root, excluded, &cancelled)?
        .filter(|entry| entry.depth() > 0)
        .filter_map(|entry| {
            let kind = entry.file_type()?;
            let mut path = relative(root, entry.path())?;
            if kind.is_dir() {
                path.push('/');
            } else if !kind.is_file() {
                return None;
            }
            Some(path)
        })
        .collect();
    Some(if cancelled() { vec![] } else { paths })
}

pub(super) fn relative(root: &str, path: &Path) -> Option<String> {
    Some(path.strip_prefix(root).ok()?.to_str()?.to_owned())
}

pub fn index(root: &str) -> Option<Vec<String>> {
    index_filtered(root, vec![], || false)
}

pub fn index_filtered(
    root: &str,
    excluded: Vec<String>,
    cancelled: impl Fn() -> bool,
) -> Option<Vec<String>> {
    let paths = files(root, excluded, &cancelled)?
        .filter_map(|path| relative(root, &path))
        .collect();
    Some(if cancelled() { vec![] } else { paths })
}

#[derive(Serialize)]
pub struct Hit {
    path: String,
    line: usize,
    column: usize,
    length: usize,
    preview: String,
    matched: String,
}

pub fn search(
    root: &str,
    query: &str,
    limit: usize,
    cancelled: impl Fn() -> bool,
) -> Option<Vec<Hit>> {
    search_filtered(root, query, limit, vec![], cancelled)
}

pub fn search_filtered(
    root: &str,
    query: &str,
    limit: usize,
    excluded: Vec<String>,
    cancelled: impl Fn() -> bool,
) -> Option<Vec<Hit>> {
    let mut hits = vec![];
    if query.is_empty() || limit == 0 {
        return Some(hits);
    }
    let matcher = RegexBuilder::new(&regex::escape(query))
        .case_insensitive(true)
        .build()
        .ok()?;
    for path in files(root, excluded, &cancelled)? {
        if fs::metadata(&path)
            .ok()
            .is_none_or(|meta| meta.len() > 8 * 1024 * 1024)
        {
            continue;
        }
        let Some(name) = relative(root, &path) else {
            continue;
        };
        let Ok(text) = fs::read_to_string(&path) else {
            continue;
        };
        if text.as_bytes().contains(&0) {
            continue;
        }
        // The editor strips an optional BOM. Keep search offsets in its coordinates.
        let source_text = text.strip_prefix('\u{feff}').unwrap_or(&text);
        for (line, source) in source_text.lines().enumerate() {
            if line % 1024 == 0 && cancelled() {
                return Some(Vec::new());
            }
            let mut start = 0;
            let mut column = 0;
            for found in matcher.find_iter(source) {
                column += source[start..found.start()].encode_utf16().count();
                let length = found.as_str().encode_utf16().count();
                // Show context near hits even on very long or minified lines.
                let from = source.ceil_char_boundary(found.start().saturating_sub(100));
                let to = source.floor_char_boundary((found.start() + 220).min(source.len()));
                hits.push(Hit {
                    path: name.clone(),
                    line,
                    column,
                    length,
                    preview: source[from..to].trim().to_owned(),
                    matched: found.as_str().to_owned(),
                });
                if hits.len() == limit {
                    return Some(hits);
                }
                start = found.end();
                column += length;
            }
        }
    }
    Some(if cancelled() { vec![] } else { hits })
}
