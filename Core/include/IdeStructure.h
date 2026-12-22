#ifndef IDE_STRUCTURE_H
#define IDE_STRUCTURE_H
bool ide_ascii_line(const IdeDocument *doc, size_t line);

// Include through IdeCore.h. Bracket endpoints are absolute UTF-16 offsets.
// False with IDE_OK means no adjacent matched pair or a pending parse.
typedef struct { size_t opening, closing; } IdePair;
bool ide_brackets(const IdeDocument *doc, size_t offset, IdePair *pair);

// A snapshot owns a reference-counted tree. It can outlive the source and
// may be enumerated off-thread. Release exactly once after enumeration.
// NULL with IDE_OK means the document has no current syntax tree.
typedef struct IdeOutline IdeOutline;
IdeOutline *ide_outline_snapshot(const IdeDocument *doc);
// Calls visit synchronously in source order. first and last are inclusive
// zero-based lines. kind 0 denotes a fold, 1 type, 2 function, 3 declaration.
// Returning false from visit stops enumeration. The context is never retained.
bool ide_outline_visit(const IdeOutline *outline, void *context,
                       bool (*visit)(void *, size_t first, size_t last, uint32_t kind));
void ide_outline_free(IdeOutline *outline);
#endif
