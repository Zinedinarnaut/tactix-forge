use crate::Document;

impl Document {
    /// Non-overlapping literal matches in document order, as UTF-16 offsets.
    /// Search bounded blocks of the rope, retaining only the unresolved tail.
    /// The window grows with unusually long needles so each byte is scanned
    /// at most twice even for needles spanning many rope leaves.
    pub fn occurrences(
        &self,
        needle: &str,
        limit: usize,
        cancelled: impl Fn() -> bool,
    ) -> Vec<usize> {
        if needle.is_empty() || limit == 0 || needle.len() > self.text.len_bytes() {
            return vec![];
        }
        let threshold = (16 * 1024).max(needle.len().saturating_mul(2));
        let mut window = String::new();
        let mut chunks = self.text.chunks().peekable();
        let mut matches = Vec::new();
        let width = needle.encode_utf16().count();
        let mut offset = 0;
        while let Some(chunk) = chunks.next() {
            if cancelled() {
                return vec![];
            }
            window.push_str(chunk);
            let last = chunks.peek().is_none();
            if window.len() < threshold && !last {
                continue;
            }
            let mut through = 0;
            for (start, _) in window.match_indices(needle) {
                offset += window[through..start].encode_utf16().count();
                matches.push(offset);
                if matches.len() == limit {
                    return matches;
                }
                through = start + needle.len();
                offset += width;
            }
            if !last {
                // A crossing match can start only in the last needle.len()-1
                // bytes, at a scalar boundary after the last complete match.
                let cutoff = window.ceil_char_boundary(window.len() - (needle.len() - 1));
                let drain = cutoff.max(through);
                offset += window[through..drain].encode_utf16().count();
                window.drain(..drain);
            }
        }
        matches
    }
}
