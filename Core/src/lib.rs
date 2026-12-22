//! UI-independent editor engine. ffi.rs and structure.rs expose the C interface.
mod ffi;
mod occurrences;
mod structure;
mod symbols;
mod syntax;
mod workspace;

use ropey::{Rope, RopeSlice};
use std::ops::Range;
use syntax::{Edit, Highlighter};
use tree_sitter::{InputEdit, Point};

#[cfg(test)]
thread_local! {
    static PANIC_AFTER_EDIT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

pub struct Document {
    text: Rope,
    revision: u64,
    syntax: Option<Highlighter>,
}

impl Document {
    pub fn new(path: &str, source: &str) -> Self {
        let text = Rope::from_str(source);
        Self {
            syntax: Highlighter::new(path, &text),
            text,
            revision: 1,
        }
    }

    pub fn snapshot(&self) -> Self {
        Self {
            text: self.text.clone(),
            revision: self.revision,
            syntax: None,
        }
    }

    pub fn length(&self) -> usize {
        self.text.len_utf16_cu()
    }

    pub fn line_count(&self) -> usize {
        self.text.len_lines()
    }

    pub fn line_start(&self, line: usize) -> usize {
        line_start(&self.text, line)
    }

    /// End of visible content, before a trailing LF or CRLF. The last line
    /// can be unterminated, and the empty row after a final LF is a real line.
    pub fn line_end(&self, line: usize) -> usize {
        if line >= self.line_count() - 1 {
            return self.length();
        }
        let lf = self.text.line_to_char(line + 1) - 1;
        let crlf = lf > 0 && self.text.char(lf - 1) == '\r';
        self.text.char_to_utf16_cu(lf - usize::from(crlf))
    }

    pub fn line_offset(&self, line: usize, column: usize) -> usize {
        let offset = self
            .line_start(line)
            .saturating_add(column)
            .min(self.line_end(line));
        self.text
            .char_to_utf16_cu(self.text.utf16_cu_to_char(offset))
    }

    pub fn line_for_offset(&self, offset: usize) -> usize {
        line_for_offset(&self.text, offset.min(self.length()))
    }

    // Reject ranges splitting a UTF-16 surrogate pair instead of letting the
    // rope round them down to the preceding scalar and change another character.
    fn chars(&self, range: Range<usize>) -> Option<Range<usize>> {
        if range.start > range.end || range.end > self.length() {
            return None;
        }
        let start = self.text.utf16_cu_to_char(range.start);
        let end = self.text.utf16_cu_to_char(range.end);
        (self.text.char_to_utf16_cu(start) == range.start
            && self.text.char_to_utf16_cu(end) == range.end)
            .then_some(start..end)
    }

    pub fn slice(&self, range: Range<usize>) -> Option<RopeSlice<'_>> {
        Some(self.text.slice(self.chars(range)?))
    }

    pub fn replace(&mut self, range: Range<usize>, replacement: &str) -> bool {
        let Some(chars) = self.chars(range.clone()) else {
            return false;
        };
        let edit = self.apply(range, chars, replacement, self.syntax.is_some());
        self.revision += 1;
        if let Some(parser) = &self.syntax {
            parser.schedule(self.revision, &self.text, edit.as_slice());
        }
        true
    }

    /// Apply all changes in the original UTF-16 coordinate space. Work on a
    /// copy-on-write snapshot and queue exactly one parse of the final rope.
    pub fn replace_many(&mut self, edits: &[(Range<usize>, &str)]) -> bool {
        if edits.is_empty() {
            return true;
        }
        let mut next = self.snapshot();
        let mut changes = Vec::new();
        let mut right = self.length();
        // A replace-all operation can affect thousands of rows. Describe
        // large batches as one enclosing Tree-sitter edit to bound both
        // queued metadata and the number of passes over the old tree.
        let coalesce = self.syntax.is_some() && edits.len() > 64;
        let individual = self.syntax.is_some() && !coalesce;
        // Working right to left keeps all unprocessed offsets unchanged.
        for (range, replacement) in edits.iter().rev() {
            if range.end > right {
                return false;
            }
            right = range.start;
            let Some(chars) = next.chars(range.clone()) else {
                return false;
            };
            if let Some(edit) = next.apply(range.clone(), chars, replacement, individual) {
                changes.push(edit);
            }
        }
        if coalesce {
            // All ranges have now been validated in the original coordinate
            // space. The suffix following the last range is unchanged.
            let range = edits[0].0.start..edits.last().unwrap().0.end;
            let chars = self.chars(range.clone()).unwrap();
            let mut edit = self.syntax_edit(&range, &chars);
            let suffix = self.text.len_bytes() - edit.input.old_end_byte;
            edit.input.new_end_byte = next.text.len_bytes() - suffix;
            edit.input.new_end_position = point(&next.text, edit.input.new_end_byte);
            changes.push(edit);
        }
        let revision = self.revision + 1;
        #[cfg(test)]
        if PANIC_AFTER_EDIT.replace(false) {
            panic!("injected error before batch commit");
        }
        if let Some(parser) = &self.syntax {
            parser.schedule(revision, &next.text, &changes);
        }
        self.text = next.text;
        self.revision = revision;
        true
    }

    fn syntax_edit(&self, range: &Range<usize>, chars: &Range<usize>) -> Edit {
        let start = self.text.char_to_byte(chars.start);
        let end = self.text.char_to_byte(chars.end);
        Edit {
            prefix: range.start,
            suffix: self.length() - range.end,
            input: InputEdit {
                start_byte: start,
                old_end_byte: end,
                new_end_byte: start,
                start_position: point(&self.text, start),
                old_end_position: point(&self.text, end),
                new_end_position: Point::default(),
            },
        }
    }

    fn apply(
        &mut self,
        range: Range<usize>,
        chars: Range<usize>,
        replacement: &str,
        track: bool,
    ) -> Option<Edit> {
        let mut before = track.then(|| self.syntax_edit(&range, &chars));
        if !chars.is_empty() {
            self.text.remove(chars.clone());
        }
        if !replacement.is_empty() {
            self.text.insert(chars.start, replacement);
        }
        if let Some(edit) = &mut before {
            edit.input.new_end_byte = edit.input.start_byte + replacement.len();
            edit.input.new_end_position = point(&self.text, edit.input.new_end_byte);
        }
        before
    }
}

fn line_start(text: &Rope, line: usize) -> usize {
    text.char_to_utf16_cu(text.line_to_char(line.min(text.len_lines())))
}

fn line_for_offset(text: &Rope, offset: usize) -> usize {
    text.char_to_line(text.utf16_cu_to_char(offset))
}

// Tree-sitter counts byte columns and LF line breaks. Ropey's unicode_lines
// and cr_lines features are disabled so that both systems index identically.
fn point(text: &Rope, byte: usize) -> Point {
    let row = text.byte_to_line(byte);
    Point::new(row, byte - text.line_to_byte(row))
}
