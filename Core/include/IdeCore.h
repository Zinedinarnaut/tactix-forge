#ifndef IDE_CORE_H
#define IDE_CORE_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Compare the linked library's version with IDE_CORE_ABI_VERSION before use.
// Breaking changes to signatures, layout, ownership or units bump this value.
// New functions and error codes may be added without changing existing ones.
#define IDE_CORE_ABI_VERSION 1u
uint32_t ide_abi_version(void);

#define IDE_OK                 0u
#define IDE_INVALID_ARGUMENT   1u
#define IDE_INVALID_UTF8       2u
#define IDE_INVALID_RANGE      3u
#define IDE_IO_ERROR           4u
#define IDE_ALLOCATION_FAILURE 5u
#define IDE_INTERNAL_ERROR     6u

// Status of the last call on this thread, including free calls. Query it
// immediately, before switching threads or calling another API. Only
// ide_last_error and ide_abi_version preserve it. Success sets IDE_OK.
// Failure returns NULL, false or zero and zeroes any supplied output count.
// Unwinding Rust panics produce IDE_INTERNAL_ERROR. The contract cannot
// recover from process aborts (e.g. an allocator abort) or invalid pointers.
uint32_t ide_last_error(void);

// Non-null input pointers must be valid for the entire call. All input
// strings are borrowed. Paths and project queries are NUL-terminated UTF-8.
// Document text and occurrence needles are length-delimited UTF-8 and may
// contain embedded NULs.
// A null text pointer is valid only with zero bytes. Output counts must be
// writable and not overlap other arguments. No input pointer is retained.
//
// Each successful constructor returns a new owning handle. Serialize access
// to a given handle, including its destruction. Release exactly once with
// ide_free. Passing a null handle fails with IDE_INVALID_ARGUMENT, except
// that all free functions accept NULL as a no-op. Do not reuse freed pointers.
typedef struct IdeDocument IdeDocument;
// A null path creates an untitled document without syntax analysis.
IdeDocument *ide_new(const char *path, const char *utf8, size_t bytes);
// Independent copy-on-write view with the same revision and no parser. The
// snapshot may be read on another thread while editing or closing the source.
IdeDocument *ide_snapshot(const IdeDocument *doc);
void ide_free(IdeDocument *doc);

// Offsets are absolute UTF-16 code units. Lines are zero-based and split on
// LF. Ranges are half-open [start, end). Text and edit endpoints must fall
// on Unicode scalar boundaries and lie within the document.
size_t ide_length(const IdeDocument *doc);
size_t ide_line_count(const IdeDocument *doc);
size_t ide_line_start(const IdeDocument *doc, size_t line); // EOF if past last
size_t ide_line_end(const IdeDocument *doc, size_t line); // excludes LF/CRLF, EOF if past last
size_t ide_line_offset(const IdeDocument *doc, size_t line, size_t column); // clamps to line and preceding scalar
size_t ide_line_for_offset(const IdeDocument *doc, size_t offset); // clamps to EOF
uint64_t ide_revision(const IdeDocument *doc); // starts at 1
uint64_t ide_parsed_revision(const IdeDocument *doc); // equals revision when ready
// Failure preserves the text and revision. An internal panic may disable
// highlighting for this handle, but editing, snapshots and saves still work.
bool ide_replace(IdeDocument *doc, size_t start, size_t end, const char *utf8, size_t bytes);

// A batch uses sorted, non-overlapping ranges in the original document.
// Multiple insertions at the same position appear in input order. Each
// replacement is the slice [offset, offset + bytes) of one shared, borrowed
// UTF-8 payload. Slices may be reused. Both pointers are borrowed for this
// call only. A NULL edits pointer is valid only for count 0 (a no-op).
// One nonempty batch advances the revision once. Failure preserves the text,
// revision and published parser state. Neither intermediate text nor parser
// jobs are visible to other consumers.
typedef struct { size_t start, end, offset, bytes; } IdeEdit;
bool ide_replace_many(IdeDocument *doc, const IdeEdit *edits, size_t count,
                      const uint8_t *utf8, size_t bytes);

// Case-sensitive non-overlapping literal search in document order. Pass
// the needle's UTF-8 byte count. Returns absolute UTF-16 start offsets.
// Empty query, zero limit, no matches and cancellation return NULL with
// count 0 and IDE_OK. The optional callback is
// invoked synchronously and is never retained. It must not throw, unwind or
// re-enter the document. Run on a snapshot off the UI thread. Release each
// non-NULL result with ide_offsets_free and the returned count (required).
size_t *ide_occurrences(const IdeDocument *doc, const char *needle, size_t bytes,
                        size_t limit, bool (*cancelled)(void), size_t *count);
void ide_offsets_free(size_t *offsets, size_t count);

// Text and JSON buffers are independent of document lifetime. Release each
// exactly once with ide_string_free. Even empty text returns a non-null
// allocation on success. out_bytes is optional and excludes the appended NUL.
char *ide_text(const IdeDocument *doc, size_t start, size_t end, size_t *out_bytes);
void ide_string_free(char *string);

// Sorted absolute spans intersecting the requested viewport. Kinds are
// 1 keyword, 2 string, 3 comment, 4 number, 5 type, 6 function, 7 constant,
// 8 property, 9 operator, 10 attribute. Pending edits may omit changed spans.
// count is required. No spans returns NULL with count 0 and IDE_OK. Release
// non-null arrays exactly once with ide_spans_free and the original count.
typedef struct { size_t start, end; uint32_t kind; } IdeSpan;
IdeSpan *ide_highlights(const IdeDocument *doc, size_t start, size_t end, size_t *count);
void ide_spans_free(IdeSpan *spans, size_t count);

// Blocking operations. Run off the UI thread. Paths are relative to root.
// Index returns JSON ["src/file.rs", ...]. Search returns a JSON array of
// {"path":string,"line":int,"column":int,"length":int,"preview":string,"matched":string}.
// Line and column are zero-based. Column and length are UTF-16.
// Search is case-insensitive and literal. Inaccessible entries are skipped.
char *ide_index(const char *root);
// Optional cancellation callback runs synchronously on the calling thread.
// It must not throw or unwind. It is never retained. Cancellation returns [].
char *ide_search(const char *root, const char *query, size_t limit, bool (*cancelled)(void));
// Same results and cancellation behavior, with a NUL-terminated JSON array
// of UTF-8 strings supplying additional workspace exclusions.
char *ide_index_filtered(const char *root, const char *excluded_json, bool (*cancelled)(void));
// Same as ide_index_filtered with directory paths ending in '/', including empty folders.
char *ide_tree(const char *root, const char *excluded_json, bool (*cancelled)(void));
char *ide_search_filtered(const char *root, const char *query, size_t limit,
                          const char *excluded_json, bool (*cancelled)(void));
// Search on-disk Swift and Rust declarations using the same exclusions.
// Returns up to 100 JSON objects {"path":string,"line":int,"title":string},
// ranked by exact, prefix and substring matches. Empty query lists symbols.
char *ide_symbols(const char *root, const char *query, const char *excluded_json,
                  bool (*cancelled)(void));

#include "IdeStructure.h"

#ifdef __cplusplus
}
#endif
#endif
