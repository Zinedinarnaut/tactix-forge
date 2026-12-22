use crate::{line_for_offset, line_start};
use ropey::Rope;
use std::ops::Range;
use std::path::Path;
use std::sync::{Arc, LazyLock, Mutex, OnceLock, Weak, mpsc};
use tree_sitter::{InputEdit, Language, Node, Parser, Query, QueryCursor, StreamingIterator, Tree};

pub(super) const MAX_PARSE_BYTES: usize = 4 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Span {
    pub start: usize,
    pub end: usize,
    pub kind: u32,
}

#[derive(Clone, Copy)]
pub struct Edit {
    // Lengths of the unchanged text on either side, measured in UTF-16.
    pub prefix: usize,
    pub suffix: usize,
    pub input: InputEdit,
}

#[derive(Clone, Copy)]
pub(super) enum Grammar {
    Rust,
    Swift,
}

impl Grammar {
    pub(super) fn detect(path: &Path) -> Option<Self> {
        let extension = path.extension()?.to_str()?;
        if extension.eq_ignore_ascii_case("swift") {
            Some(Self::Swift)
        } else if extension.eq_ignore_ascii_case("rs") {
            Some(Self::Rust)
        } else {
            None
        }
    }

    pub(super) fn language(self) -> Language {
        match self {
            Self::Rust => tree_sitter_rust::LANGUAGE.into(),
            Self::Swift => tree_sitter_swift::LANGUAGE.into(),
        }
    }

    fn load(self) -> Option<(Language, &'static Query)> {
        static RUST: OnceLock<Option<Query>> = OnceLock::new();
        static SWIFT: OnceLock<Option<Query>> = OnceLock::new();
        let language = self.language();
        let (source, cache) = match self {
            Self::Rust => (tree_sitter_rust::HIGHLIGHTS_QUERY, &RUST),
            Self::Swift => (tree_sitter_swift::HIGHLIGHTS_QUERY, &SWIFT),
        };
        let query = cache.get_or_init(|| Query::new(&language, source).ok());
        Some((language, query.as_ref()?))
    }
}

#[derive(Default)]
struct Published {
    revision: u64,
    length: usize,
    spans: Vec<Span>,
}

struct State {
    grammar: Grammar,
    tree: Option<Tree>,
    published: Arc<Published>,
    // At most one waiting rope snapshot per document. Do not lose any of
    // the intervening edit coordinates needed to reuse the previous tree.
    queued: Option<(u64, Rope)>,
    pending: Vec<Edit>,
}

pub struct Highlighter(Arc<Mutex<State>>);
type Job = Weak<Mutex<State>>;

// A single serial parser owns mutable trees. No idle native thread per tab.
// Queue weak references so closing a document discards its waiting work.
static WORKER: LazyLock<Option<mpsc::Sender<Job>>> = LazyLock::new(|| {
    let (sender, jobs) = mpsc::channel::<Job>();
    std::thread::Builder::new()
        .name("ide.parser".into())
        .spawn(move || {
            for job in jobs {
                if let Some(handle) = job.upgrade() {
                    parse(handle);
                }
            }
        })
        .ok()?;
    Some(sender)
});

impl Highlighter {
    pub fn new(path: &str, text: &Rope) -> Option<Self> {
        let grammar = Grammar::detect(Path::new(path))?;
        WORKER.as_ref()?;
        let parser = Self(Arc::new(Mutex::new(State {
            grammar,
            tree: None,
            published: Arc::default(),
            queued: None,
            pending: vec![],
        })));
        parser.schedule(1, text, &[]);
        Some(parser)
    }

    pub fn schedule(&self, revision: u64, text: &Rope, changes: &[Edit]) {
        let mut state = self.0.lock().unwrap();
        state.pending.extend_from_slice(changes);
        if state.queued.replace((revision, text.clone())).is_none() {
            let _ = WORKER.as_ref().unwrap().send(Arc::downgrade(&self.0));
        }
    }

    pub fn revision(&self) -> u64 {
        self.0.lock().unwrap().published.revision
    }

    pub(super) fn current_tree(&self, revision: u64) -> Option<Tree> {
        let state = self.0.lock().unwrap();
        if state.published.revision != revision {
            return None;
        }
        state.tree.clone()
    }

    pub fn spans(&self, range: Range<usize>, length: usize) -> Vec<Span> {
        if range.is_empty() {
            return vec![];
        }
        // While a parse is pending, keep rendering known-good regions.
        // Don't recolor changed characters with outdated syntax.
        let state = self.0.lock().unwrap();
        let published = state.published.clone();
        let dirty = dirty_region(&state.pending, length);
        drop(state);
        let mut result = Vec::new();
        if let Some(dirty) = dirty {
            append_outside(&mut result, &published, range, dirty, length, &[]);
        } else {
            let first = published.spans.partition_point(|s| s.end <= range.start);
            let last = published.spans.partition_point(|s| s.start < range.end);
            result.extend_from_slice(&published.spans[first..last]);
        }
        result
    }
}

fn dirty_region(edits: &[Edit], length: usize) -> Option<Range<usize>> {
    let prefix = edits.iter().map(|e| e.prefix).min()?;
    let suffix = edits.iter().map(|e| e.suffix).min()?;
    Some(prefix..length - suffix)
}

// Both endpoints of a replacement may have moved. The unchanged suffix
// remains at exactly the same distance from EOF in both coordinate systems.
fn append_outside(
    result: &mut Vec<Span>,
    old: &Published,
    viewport: Range<usize>,
    dirty: Range<usize>,
    length: usize,
    fresh: &[Span],
) {
    let spans = &old.spans;
    let first = spans.partition_point(|s| s.end <= viewport.start);
    let last = spans.partition_point(|s| s.start < viewport.end && s.end <= dirty.start);
    if last > first {
        result.extend_from_slice(&spans[first..last]);
    }
    result.extend_from_slice(fresh);
    let delta = length as isize - old.length as isize;
    let right = dirty.end.saturating_add_signed(-delta);
    let lower = viewport.start.saturating_add_signed(-delta);
    let upper = viewport.end.saturating_add_signed(-delta);
    let first = spans.partition_point(|s| s.start < right || s.end <= lower);
    let last = spans.partition_point(|s| s.start < upper);
    if last > first {
        result.extend(spans[first..last].iter().map(|span| Span {
            start: span.start.saturating_add_signed(delta),
            end: span.end.saturating_add_signed(delta),
            kind: span.kind,
        }));
    }
}

fn parse(handle: Arc<Mutex<State>>) {
    let mut state = handle.lock().unwrap();
    let Some((revision, text)) = state.queued.take() else {
        return;
    };
    let mut prior = state.tree.take();
    let old = state.published.clone();
    let grammar = state.grammar;
    let edits = state.pending.clone();
    drop(state);

    let length = text.len_utf16_cu();
    let mut result = Published {
        revision,
        length,
        spans: vec![],
    };
    let tree = if text.len_bytes() <= MAX_PARSE_BYTES
        && let Some((language, query)) = grammar.load()
    {
        let mut parser = Parser::new();
        if let Some(tree) = &mut prior {
            for edit in &edits {
                tree.edit(&edit.input);
            }
        }
        let tree = parser.set_language(&language).ok().and_then(|_| {
            parser.parse_with_options(
                &mut |byte, _| {
                    if byte >= text.len_bytes() {
                        return &[][..];
                    }
                    let (chunk, start, ..) = text.chunk_at_byte(byte);
                    &chunk.as_bytes()[byte - start..]
                },
                prior.as_ref(),
                None,
            )
        });
        if let Some(next) = &tree {
            let mut dirty = 0..length;
            if let (Some(previous), Some(mut changed)) = (&prior, dirty_region(&edits, length)) {
                // Include both textual changes (e.g. an identifier changed
                // case) and all structural changes (e.g. a newly opened
                // multiline comment). Re-query neighboring lines for context.
                for area in previous.changed_ranges(next) {
                    changed.start = changed.start.min(utf16(&text, area.start_byte));
                    changed.end = changed.end.max(utf16(&text, area.end_byte));
                }
                let first = line_for_offset(&text, changed.start).saturating_sub(1);
                let last = line_for_offset(&text, changed.end) + 2;
                dirty = line_start(&text, first)..line_start(&text, last);
            }
            let fresh = captures(query, next, &text, dirty.clone());
            if dirty == (0..length) {
                result.spans = fresh;
            } else {
                result.spans.reserve(old.spans.len());
                append_outside(&mut result.spans, &old, 0..length, dirty, length, &fresh);
            }
        }
        tree
    } else {
        None
    };

    let mut state = handle.lock().unwrap();
    state.tree = tree;
    state.published = Arc::new(result);
    state.pending.drain(..edits.len());
}

fn utf16(text: &Rope, byte: usize) -> usize {
    text.char_to_utf16_cu(text.byte_to_char(byte))
}

fn captures(query: &Query, tree: &Tree, text: &Rope, dirty: Range<usize>) -> Vec<Span> {
    let mut cursor = QueryCursor::new();
    let byte = |offset| text.char_to_byte(text.utf16_cu_to_char(offset));
    let bytes = byte(dirty.start)..byte(dirty.end);
    if bytes.is_empty() {
        return vec![];
    }
    cursor.set_byte_range(bytes.clone());
    let mut captures = cursor.captures(query, tree.root_node(), |node: Node| {
        text.byte_slice(node.byte_range())
            .chunks()
            .map(str::as_bytes)
    });
    let mut spans: Vec<Span> = Vec::new();
    while let Some((item, index)) = captures.next() {
        let capture = item.captures()[*index];
        let node = capture.node;
        if node.start_byte() >= bytes.end
            || node.end_byte() <= bytes.start
            || node.byte_range().is_empty()
        {
            continue;
        }
        let name = query.capture_names()[capture.index as usize];
        let kind = match name.split('.').next().unwrap_or_default() {
            "keyword" => 1,
            "string" | "escape" => 2,
            "comment" => 3,
            "number" => 4,
            "type" | "constructor" => 5,
            "function" => 6,
            "constant" if matches!(node.kind(), "integer_literal" | "float_literal") => 4,
            "variable" if name == "variable.builtin" => 7,
            "constant" | "boolean" => 7,
            "property" | "variable" if name == "variable.member" || name == "property" => 8,
            "operator" => 9,
            "attribute" => 10,
            _ => continue,
        };
        let start = utf16(text, node.start_byte());
        let end = utf16(text, node.end_byte());
        if let Some(last) = spans.last_mut()
            && start < last.end
        {
            // Specializations such as function.call supersede identifiers.
            // Keep an outer capture (e.g. an entire attribute) for nesting.
            if (start, end) == (last.start, last.end) {
                last.kind = kind;
            }
            continue;
        }
        spans.push(Span { start, end, kind });
    }
    spans
}
