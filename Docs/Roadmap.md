# TACTIX Forge development roadmap

Updated 23 December 2026. TACTIX Engineering is developing the core editor and workspace in Phase 2. The Phase 1 file editing loop remains part of every release check.

## Phase 1 · Foundation

**Deployment target** · Apple Silicon, macOS 27.0 and later. The development host runs macOS 27.4 with Xcode 27.3 and the macOS 27.3 SDK. The verification plan covers direct tests of the shipping package and a separate launch and interaction check of the signed app.

| Area | Implemented | Verification |
| --- | --- | --- |
| Application | SwiftUI workspace, settings and commands, AppKit file dialogs, input, window and responder integration | Build the arm64 app, check Info.plist, Mach-O minimum OS and local signature |
| Document | Independent Rust rope, UTF-16 coordinates, incremental edits, shared snapshots, saved-state identities, bounded undo and redo | Rust unit and integration tests, Swift bridge and split document tests |
| Interoperability | Versioned C header, explicit releases, per-thread error codes, panic containment, Swift 6 engine module | Invalid inputs, forced panic rollback, concurrent C callers with AddressSanitizer |
| Rendering | Core Text layout, bounded glyph atlases, instanced Metal rendering, visible rows, selection, caret and syntax spans | Read pixels back from offscreen textures, check clipping, cache reuse and Unicode hit testing |
| Persistence | Background open, exclusive creation, staged replacement, external change checks, UTF-8 BOM and line ending handling | Verify saved bytes, permissions, link replacement, invalid inputs and edits arriving during a save |
| Integration | Open through the workspace, type in a SwiftUI-hosted AppKit view, inspect the Metal result, save and reopen | [EditorFlowTests](../Tests/TACTIXForgeTests/EditorFlowTests.swift) runs with external services disabled |
| Measurement | Rust benchmarks, release key and frame timings, Metal API validation, Time Profiler capture | [Reproduction steps and baseline](Performance.md) |

### Verification on macOS 27.0 and later

1. On an Apple Silicon Mac with a display, run `TACTIX_FORGE_TEST_SOURCEKIT=1 ./script/build_and_run.sh --test` and `./script/build_and_run.sh --verify`. Check that the bundle and executable both specify macOS 27.0. Verify the locally built app launches and draws its first window.
2. Use **Open File** with a disposable Swift file. Exercise typing, selection, scrolling, undo, redo, save and reopen. Compare the disk bytes after saving. Confirm an external edit prevents a stale save and a dirty tab prompts on close and quit.
3. Check marked text with a real input method, VoiceOver selection and navigation, keyboard-only operation, light and dark appearances, Retina scaling, full screen and moving between displays.
4. Capture launch, memory, idle and on-display frame measurements. Log OS, hardware, fixture and failures before setting regression budgets. Add a launched-app UI suite for file panels, commands and unsaved-change dialogs.

## Phase 2 · Core editor and workspace

**Implemented**

| Area | Working behavior | Tests |
| --- | --- | --- |
| Native editing | Multiple selections, rectangular drag, per-caret indentation, comments, Unicode movement, distributed paste, one-step undo, optional modal navigation | [Editor](../Tests/TACTIXForgeTests/Phase2EditorTests.swift) and [batch bridge](../Tests/TACTIXForgeEngineTests/BatchTests.swift) |
| Code navigation | Incremental Swift and Rust highlighting, bracket matching, code folds, enclosing declarations, breadcrumbs, file find and replace, project symbol lookup | [Structure](../Core/src/structure.rs) and [symbols](../Tests/TACTIXForgeEngineTests/ProjectSymbolsTests.swift) |
| Metal | Multiple carets and selections, bidirectional ranges, search highlights, whitespace, font and caret choices, windowed long ASCII rows, optional minimap | [Metal](../Tests/TACTIXForgeTests/Phase2MetalTests.swift) and [minimap](../Tests/TACTIXForgeTests/MinimapTests.swift) |
| Workspace | Multiple roots and windows, pinned tabs, right and bottom splits, workspace indentation, live folder monitoring, exclusions, new folders, guarded rename, drag and drop | [Folders](../Tests/TACTIXForgeTests/ProjectScopeTests.swift), [windows](../Tests/TACTIXForgeTests/WindowTests.swift) and [disk changes](../Tests/TACTIXForgeTests/ProjectTests.swift) |
| Project changes | Cancellable indexing, Quick Open, literal search across roots, review before applying per-file unsaved replacements, external change warnings | [Project tests](../Tests/TACTIXForgeTests/ProjectTests.swift) |

**Remaining validation and follow-up**

- Exercise VoiceOver, hardware input methods, mixed-direction code and drag and drop in Finder. Profile long lines containing tabs and complex scripts, and large multi-cursor transactions.
- Expand modal editing and per-root services as needed. Git, the PTY and language servers currently use the primary folder. Workspace grouping and session restoration are separate from the persisted recent-project list.
- Test moves across folders and simultaneous writes before supporting drag-to-move operations inside the navigator. Rename currently stays within the same folder and refuses open items.

## Phase 3 · Developer experience

**Available today** — basic LSP completion and diagnostics, a native SwiftTerm PTY shell and Git status, branch display, diff, stage and unstage. These tools can be tested independently from the editor.

**Next work** — establish workspace trust before expanding project-driven process execution. Add a configurable language registry, request cancellation, lifecycle recovery, semantic tokens, symbols, navigation, hover, rename, signature help, inlay hints, formatting and reviewable code actions. Then add task and test execution and DAP sessions with breakpoint, stepping, stack, watch and variable controls. Expand terminal profiles, sessions, search and splits. Add Git history, blame, commits, branches, worktrees, remotes, stash and conflict resolution with explicit user actions.

## Phase 4 · Advanced infrastructure

**Planned.** Start with local history, unsaved buffer recovery and versioned session snapshots. Test recovery against conflicting disk edits and interrupted writes. Persist layouts and cursor positions. Restore terminal context only where safe, without replaying commands.

Define an isolated, versioned WebAssembly host with capability grants, resource limits and crash containment. Design remote SSH and container workspaces around file identity, transport failure and credential isolation. Index symbols and dependencies incrementally before adding project visualizations. Introduce database, HTTP and structured log tools independently.

AI is optional. Require explicit approval for repository transmission and sensitive actions, Keychain-backed credentials, provider-specific context limits and reviewable patches. Keep local editing functional with every provider and MCP connection disabled. No AI or extension runtime ships in this milestone.

## Phase 5 · Production readiness

**Planned.** Validate performance against representative projects and a range of Apple Silicon devices. Cover startup, idle behavior, ProMotion, allocator pressure, device loss, prolonged editing and service failures. Build the performance inspector from measured signals. Validate assistive technology, Reduce Motion, localization, menu access and keyboard focus. Evaluate Quick Look, Spotlight, Services, App Intents and security-scoped access for the chosen distribution model.

Audit all dependencies and notices, file access, subprocesses, credential and trust boundaries, recovery data and privacy-preserving logs. Keep telemetry opt-in. Complete hardened signing, notarization, clean-machine installation, updates and rollback before public distribution.

## Verification record

### Phase 2 and TACTIX Engineering identity

On 23 December 2026 the locally signed TACTIX Forge app launched on macOS 27.4 (26D5036g) on Apple M4. The executable contains only arm64 code. Its Mach-O and bundle minimum versions are both 27.0. The selected SDK reports 27.3 through `xcrun`, while `vtool` reports an SDK field of 27.0 in the linked binary. The release script checks the name, executable, icon, company attribution, bundle identifier and signature before running native tests.

All 22 Rust tests and 73 functional Swift tests passed, including the live SourceKit-LSP test. Both optimized timing tests passed separately. The C caller completed 4,000 snapshot edit cycles under AddressSanitizer. The known debug SwiftTerm resource warning was present. The release contains the SwiftTerm bundle and license.

The running app displayed the product and parent company in the welcome window and About panel. The previous recent project appeared on first launch. A disposable Swift file opened in the workspace. Two occurrences changed in one operation, and undo and redo affected both. The saved UTF-8 bytes matched the expected text. Stacked panes, search highlights, a second workspace window and project symbol navigation were checked in the app. The temporary file was closed and removed.

### Phase 1 macOS 27.0 deployment

On 23 December 2026 the locally signed arm64 app launched on macOS 27.4 (26D5036g) and displayed the updated `Package.swift` with syntax highlighting. The package manifest, app bundle and Mach-O executable all specify a minimum OS of 27.0. Runtime testing on 27.0 itself remains open.

All 12 Rust tests and 29 functional Swift tests passed, including live SourceKit-LSP and the native edit, render, save and reopen workflow. Metal API validation was enabled. Both release benchmark tests passed separately. The C ABI check completed 4,000 snapshot edit cycles across four threads. SwiftPM still emitted the SwiftTerm debug resource warning described below.

### Temporary macOS 26.0 deployment

On 22 December 2026 the signed arm64 app launched on macOS 26.6.2 with an Apple M4. The bundle and executable both reported a minimum OS of 26.0. A disposable Swift file opened in the native workspace, displayed highlighted code, accepted keyboard edits and saved with Command-S. The file on disk matched the expected UTF-8 bytes.

The shipping Swift package passed 29 functional tests with Metal API validation, including the editor round trip and live SourceKit-LSP, plus two separate release timing tests. Rust passed 10 unit and two integration tests. The C ABI harness passed 4,000 snapshot edit cycles on four threads. The SwiftTerm debug resource warning described below persisted. That run did not cover macOS 26.0 itself or assistive technology.

### Original macOS 27.0 cross-build

The original bundle targeted macOS 27.0. On the macOS 26.6.2 build host, a separate Swift library harness ran the test sources without the app entry point.

On 22 December 2026 the full check passed 10 Rust unit tests, two Rust integration tests and 29 functional Swift tests, including the live SourceKit-LSP test. Both release timing tests ran separately and passed. The C ABI harness completed 4,000 snapshot edit cycles on four threads. Focused runs passed 10 Swift tests with Thread Sanitizer and 17 with AddressSanitizer, including the offscreen editor round trip. Metal API validation was enabled for the functional suite and the Swift address checks. The stable Rust archive was not compiled with sanitizer instrumentation.

That development bundle passed local signature verification, the arm64 slice check and both minimum OS checks for 27.0. SwiftPM emitted a debug-build warning about the generated SwiftTerm resource bundle's Contents/MacOS directory. The resource bundle and license were present in the staged app. The host could not launch that earlier build.

See [the build guide](../README.md) for commands and [performance measurements](Performance.md) for the workload boundaries.
