# TACTIX Forge architecture

TACTIX Forge is a native IDE from TACTIX Engineering for Apple Silicon Macs running macOS 27.0 or later. The native editor must support opening, editing, rendering and saving a file independently of Git, a language server or a shell. Guard newer APIs with availability checks and preserve that path on the minimum release.

## Ownership

```text
TACTIXForge · SwiftUI scenes, commands and settings
  └─ Workspace (main actor)
       ├─ Pane → EditorTab → Document → RustBuffer
       ├─ AppKit CodeView → visible RenderRows → Core Text → Metal
       ├─ ProjectTracking → FSEvents, ProjectIndex and DocumentIO
       └─ LanguageService, Git and PTY sessions

TACTIXForgeEngine · Swift 6, Foundation and Synchronization
  └─ IdeCore (C ABI v1) → ide_core (Rust)
       ├─ Ropey documents, snapshots and literal occurrence search
       ├─ Incremental Tree-sitter highlighting and structure queries
       └─ Filesystem traversal, project search and declaration cache
```

The [app target](../Sources/TACTIXForge/TACTIXForgeApp.swift) uses Swift 5 language mode. The packaged executable is `dist/TACTIX Forge.app/Contents/MacOS/TACTIX Forge` and the bundle identifier is `com.tactixengineering.forge`. Only the engine imports the C module in production. The Rust library has no dependency on AppKit or SwiftUI.

Each SwiftUI window owns an independent workspace. Commands use the focused scene. The app delegate routes Finder requests to workspace windows and checks all open documents before quitting.

Each workspace can show up to two panes, side by side or stacked. Each pane has its own tabs and current selection. Splitting creates a second tab for the same document with a copy of the selections, scroll position and pin state. Joining keeps the focused pane and transfers tabs for documents it lacks. The workspace keys open documents by resolved URL. The last tab to close owns the unsaved-change check for that document.

[Document](../Sources/TACTIXForge/Editor/Document.swift) owns the buffer, undo manager, saved-state identity, diagnostics and outline. Each [EditorTab](../Sources/TACTIXForge/Editor/EditorTab.swift) owns its selections, folds, scroll position, motion mode, find session and completion popup. This lets two views edit the same text without sharing cursor or viewport state.

## Text and interoperability

[IdeCore.h](../Core/include/IdeCore.h) and [IdeStructure.h](../Core/include/IdeStructure.h) define ownership, releases and error reporting. [RustBuffer](../Sources/TACTIXForgeEngine/RustBuffer.swift) checks the ABI version, owns one opaque handle and serializes calls through a mutex. Mutations after opening run on the main actor. The bridge never suspends or performs disk I/O while holding the live handle. A `DocumentSnapshot` owns a copy-on-write rope at a particular revision, without a parser. It can outlive the original buffer.

Offsets are zero-based UTF-16 code units and ranges are half-open. Rust rejects edits that split surrogate pairs. The rope stores UTF-8 and Tree-sitter uses byte offsets and byte columns. Both count lines by LF. Line-end queries exclude LF and CRLF, and line/column lookup clamps to the preceding scalar boundary without copying a row. The renderer converts logical line numbers to one-based gutter labels.

Text crosses the ABI as length-delimited UTF-8. Workspace queries return JSON away from the typing path. Swift checks thread-local failure codes before calling another ABI function. Rust catches unwinding panics at C entry points. Invalid raw pointers and allocator aborts remain outside this contract.

## From input to one undoable edit

AppKit's `CodeView` handles the responder chain, marked text, clipboard, mouse input, accessibility and optional Vim-style motions. The first selection is primary. Secondary ranges stay in document order. Normalization merges overlaps and duplicate carets while keeping adjacent nonempty matches distinct. Rectangular selection produces a set of row selections. AppKit composition uses the primary selection and clears secondary carets. Completion operates on a single selection.

1. `Document.editBatch` reads the old text and builds inverse edits, selection transforms and optional LSP ranges. All input ranges refer to the original revision.
2. A single change uses `ide_replace`. Multiple changes use `RustBuffer.replace([BufferEdit])` and `ide_replace_many`. The latter borrows sorted descriptors into one UTF-8 payload. Consecutive byte-identical replacements can reuse a slice.
3. Rust validates the descriptors and applies non-overlapping edits right to left on a staged rope. Insertions at a shared offset retain input order. An empty batch does nothing. A successful nonempty batch publishes one revision and schedules only its final text. Failed validation discards the staged rope.
4. On success the document registers one inverse batch, updates selections across all tabs, clears folds and stale suggestions, and refreshes find results and the outline. LSP receives the changes right to left in one session queue turn so a timer cannot flush half a batch.

Revisions increase through undo and redo. Separate state identifiers let undo return to the saved state. The document retains up to 300 undo levels.

## Incremental syntax and structure

[Highlighter](../Core/src/syntax.rs) shares a serial worker across open Swift and Rust documents. A weak queue entry points to at most one waiting rope snapshot per document. Later edits replace that waiting snapshot and append their coordinates. The active parse runs outside the state lock. Publication installs its tree, spans and revision together, then drains only the edits it consumed. Edits received during parsing remain for the next pass.

Batches of up to 64 changes supply individual Tree-sitter edits. Larger batches supply one edit spanning the first through last change. This bounds metadata per transaction at the cost of re-querying intervening text. Separate revisions can still accumulate pending edit records faster than the worker consumes them. The worker has no automatic restart after a panic.

The worker reads rope chunks directly. It combines text edits with structural changed ranges, expands to neighboring lines and merges fresh captures with unaffected spans. While parsing is pending the viewport can reuse spans outside the changed interval, shifting the suffix by the length delta. Documents over 4 MiB skip syntax parsing. A published revision alone does not guarantee a tree exists.

Bracket matching requires a tree at the live revision. Outline traversal takes a reference-counted tree snapshot, releases the live handle and walks the tree off the main actor. Swift accepts results only for the requested revision. The outline drives breadcrumbs, sticky declarations and foldable regions. A tab's `FoldMap` hides block interiors while preserving both delimiter rows. Folding changes the mapping between logical and visible rows without editing text.

## Rendering

[CodeView](../Sources/TACTIXForge/Editor/Viewport.swift) prepares visible rows on demand. Each viewport caches text and syntax by document revision, parsed revision and horizontal slice. Selection, caret, bracket, fold and diagnostic overlays are computed for the current frame. AppKit invalidation, caret blink and pending parse checks drive redraws.

Core Text shapes lines and provides glyph positions, fallback fonts and hit testing. Hit testing snaps to grapheme boundaries. Bidirectional selection can paint multiple visual intervals for one logical range. For rows over 4,096 UTF-16 units containing only ASCII without tabs, the viewport shapes a horizontal slice with overscan and disables ligatures and kerning for that slice. Other rows retain full shaping context, so a very long Unicode or tabbed line can still be expensive.

Each [MetalRenderer](../Sources/TACTIXForge/Rendering/MetalRenderer.swift) has its own layout caches, font metrics and glyph atlas. Renderers share the pipeline and command queue. Core Text rasterizes glyphs into append-only texture pages at display scale. The atlas retains up to four 1,024 × 1,024 RGBA pages per renderer, or 16 MiB of texture data. In-flight draws can retain evicted pages. Metal composites clipped, instanced quads and decorations into a `CAMetalLayer`. The renderer prepares the frame before requesting a drawable. Tests can encode the same frame into an offscreen texture.

The optional SwiftUI minimap samples up to 2,048 logical lines and a prefix of up to 96 UTF-16 units per sample. It builds a density path off the main actor and discards stale work when the revision changes.

## Workspace tracking and search

A workspace can include several non-overlapping project folders. [ProjectScope](../Sources/TACTIXForge/Workspace/ProjectScope.swift) maps display paths to URLs. A single root uses relative paths. Multiple roots add a folder prefix and disambiguate repeated names, for example `App/main.swift` and `App (2)/main.swift`. Exclusions are stored relative to each root so changing labels does not alter their meaning. Detaching a secondary root removes it from the index and keeps open buffers and undo history intact.

[ProjectTracking](../Sources/TACTIXForge/Workspace/ProjectTracking.swift) starts an FSEvents monitor for each root before the first walk. It batches notifications, coalesces structural changes during a walk into one follow-up index pass, and falls back to a rescan for lost events or more than 256 paths. Manual refresh also reconciles open files. A changed clean file reloads after identity and state checks. Both panes remap selections by line and column. Dirty or unavailable files keep their open contents and show a warning.

Project operations use Rust's ignore-aware walker, skip symlinks and common build directories, and honor the per-root exclusions in user defaults. Swift starts cancellable background work and passes synchronous cancellation callbacks across the ABI. `ProjectIndex.entries` calls `ide_tree` to include directories, even empty ones, as paths ending in a slash. The navigator builds its tree off the main actor and Quick Open receives only the file paths.

[WorkspaceRegistry](../Sources/TACTIXForge/Workspace/WorkspaceRegistry.swift) keeps weak references to active workspaces and reserves paths during asynchronous file operations. [Navigator operations](../Sources/TACTIXForge/Workspace/NavigatorFiles.swift) create folders and rename closed items within the project using a directory descriptor. A rename checks the source stamp, rejects paths in use by a workspace and requests exclusive destination creation. The navigator reports changes through the same event queue as the filesystem monitor.

| Operation | Source and behavior | Current limits |
| --- | --- | --- |
| Find and select occurrences | Case-sensitive literal, non-overlapping matches on a rope snapshot. The scanner preserves matches spanning chunks. Results must match the live revision. | More than 4,096 matches requires a narrower query. |
| Quick Open | Case-insensitive path filtering over the workspace file list. | Up to 80 matches for a typed query. |
| Project search | Case-insensitive literal search within each line of saved UTF-8 files. Results include exact spelling and UTF-16 ranges. | Files up to 8 MiB and up to 500 hits across all roots. |
| Project symbols | [Tree-sitter declaration lookup](../Core/src/symbols.rs) over saved Swift and Rust files, ranked by exact, prefix and substring matches. | Files up to 4 MiB, 2,048 declarations per file and 100 results ranked across all roots. |

Project symbol queries use their own parser on the calling background thread. A process-wide FIFO cache holds names, lines and file metadata, with limits of 4,096 files and roughly 8 MiB of accounted payload. Cache hits require matching path, device, inode, size and timestamps. The cache retains no file contents or syntax trees.

[Project replacement](../Sources/TACTIXForge/Workspace/ProjectReplacement.swift) freezes the reviewed hits and project scope. Before applying each selected file it rechecks the workspace, resolved path, exclusions, file stamp, open-document state and exact matched bytes. Each accepted file gets one undoable batch in an unsaved buffer. Changed, dirty or unavailable files are skipped and reported. Review is limited to 32 files and a combined 16 MiB budget for input and replacement bytes. Files commit independently and require an explicit save.

## Opening, saving and local services

[DocumentIO](../Sources/TACTIXForgeEngine/DocumentIO.swift) uses separate serial queues for reads and writes. A reader resolves the URL, verifies a regular file, checks its identity before and after reading, rejects binary NULs and invalid UTF-8, and records the BOM and first line ending. Supported LSP documents up to 4 MiB can request a decoded string. Per-pane request tokens and a workspace generation prevent superseded opens from presenting their results. An in-progress Foundation read may still finish.

Saving captures the state identifier, rope snapshot and disk stamp. The writer exports the snapshot with a Rust deallocator, stages the bytes on the destination volume, preserves the BOM and permission bits, and coordinates replacement after checking device, inode, size and timestamps. Only the captured state becomes saved. A concurrent edit remains dirty. Coordination cannot eliminate every race with other processes or guarantee power-loss durability. Automatic unsaved-edit recovery remains open work.

The first folder is the primary root for Git, the terminal and language sessions. Supported files can start SourceKit-LSP or rust-analyzer. Language sessions exchange framed JSON-RPC on separate queues. Git receives process arguments and the SwiftTerm PTY starts on request. Local tools run with the user's permissions. Use trusted projects until a workspace trust mechanism exists.

See [Roadmap](Roadmap.md) for verification and remaining work, [Performance](Performance.md) for reproducible measurements and [Dependency decisions](Dependencies.md) for library choices.
