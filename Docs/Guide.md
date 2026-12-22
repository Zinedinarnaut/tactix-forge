# Using TACTIX Forge

Open a folder, select a file in the navigator, or use Quick Open. Use **File → Add Folder to Workspace** to search and edit several projects together. Use the **Editor** and **Workspace** menus to discover commands. Change appearance, fonts, caret style, ligatures, whitespace, minimap, Vim navigation and shortcuts in **TACTIX Forge → Settings**.

## Keyboard shortcuts

| Default shortcut | Action |
| --- | --- |
| ⇧⌘O / ⌘O | Open folder / open file |
| ⌘N / ⌘S / ⌘W | Create, save or close a tab |
| ⇧⌘N | New workspace window |
| ⌘P | Find a file by name or path |
| ⇧⌘P | Run a command |
| ⌘T | Go to a Swift or Rust declaration in the workspace |
| ⌘F / ⌥⌘F | Find or replace literal text in the active file |
| ⌘G / ⇧⌘G | Next or previous match |
| ⇧⌘F | Search saved files across workspace folders and review replacements |
| ⌘D / ⇧⌘L | Select the next occurrence or all occurrences |
| ⌥⌘↑ / ⌥⌘↓ | Add a cursor above or below |
| ⌘/ | Toggle line comments |
| ⌃⌘M | Go to the matching bracket |
| ⌥⌘[ / ⌥⌘] | Toggle a fold or expand all folds |
| ⌃⌘P | Pin or unpin the active tab |
| ⌘1 / ⌘2 / ⌘3 | Show files, source control or issues |
| ⌘\\ | Split right or merge side-by-side panes |
| ⇧⌘\\ | Split below or merge stacked panes |
| ⌃` | Show or hide the project shell |
| ⌥Esc | Request language server completions |
| ⇧⌘R | Refresh the project index and Git state |

## Editing

Option-click to add or remove a caret. Shift-Option-drag selects a rectangle. Paste one line per selection to distribute text in document order. Undo reverses the entire edit. Escape returns to one selection. Marked text from an input method continues at the primary selection.

Click the gutter triangle to fold a block. Use the breadcrumb menu to navigate declarations and the sticky heading to jump back to the enclosing declaration. The optional minimap scrolls independently of the caret. The status bar’s spaces menu overrides indentation for the current workspace. Optional Vim navigation supports Insert, Normal and Visual modes, basic motions, `gg`, `G`, `dd`, `yy`, `p`, `x`, `u` and `%`.

## Workspaces

Drag files into the window to open them. Dropping a folder opens it as a project. The navigator supports dragging items to Finder, creating files and folders and renaming closed items. Use a folder’s context menu to exclude it from navigation and search. The filter menu restores excluded folders. Removing an additional workspace folder leaves its open tabs intact.

In project search, enter text to find and a replacement, then choose **Review**. Select the files to update. Each accepted file opens with one undoable change. Review the tabs and save the changes you want to keep. Modified, missing or stale files are skipped.

## Language support

Swift and Rust have Tree-sitter highlighting. Other UTF-8 files open as plain text. Xcode supplies SourceKit-LSP for Swift. For Rust completions and diagnostics, install `rust-analyzer` with `rustup component add rust-analyzer` or provide the binary on PATH. TACTIX Forge also searches the user's Cargo bin directory, `/opt/homebrew/bin` and `/usr/local/bin`. Language servers start lazily. Completion also triggers after a dot. Use the arrows and Return or Tab to accept a suggestion, or Escape to dismiss it.

## Terminal and Git

The integrated terminal uses SwiftTerm's native AppKit view and a real PTY. Hiding it keeps the shell alive. Restarting it, switching projects or quitting ends the session. The app runs outside the App Sandbox with the user's normal filesystem permissions. Open trusted projects and review shell commands before running them.

Source Control shows branch, staged and unstaged changes. Open a diff with the plus/minus icon and use **+** or **−** to stage or unstage a file. Git operates on the bytes on disk. Save edits before staging. Use the terminal for commits, merges and remotes.

## Current limits

- Each window has up to two independent panes. Both panes share documents and undo history. Separate windows have separate buffers and check disk changes on save. Git, language services and the shell use the primary folder. Recent projects, editor preferences and exclusions persist. Additional roots, open tabs and unsaved contents are session-only.
- The file editor accepts regular UTF-8 files, including an optional byte order mark. It rejects NUL bytes on open and insertion. New lines use the file's first LF or CRLF style.
- The explorer includes empty folders alongside indexed files. Indexing respects ignore rules and skips symbolic links, `.git`, `.build`, `target`, `node_modules` and `DerivedData`. Live file monitoring reloads clean buffers. Use Refresh if monitoring is unavailable. If a modified file changed on disk, save refuses to overwrite it. Copy any local edits before closing and reopening the file.
- Tree-sitter skips files over 4 MiB. Language services attach to supported files up to 4 MiB at open time. Long fixed-width ASCII rows use a visible slice. Other very long lines still need full shaping. Ligatures depend on the chosen font and are disabled for sliced rows.
- In-file search is case-sensitive and literal, with up to 4,096 matches. Multi-edit transactions can insert up to 32 MiB. Indent and comment operations accept up to 16,384 lines.
- Project search is case-insensitive and literal. It returns up to 500 matches and skips binary files, invalid UTF-8 and files over 8 MiB. Review accepts up to 32 files and a 16 MiB combined budget for input and replacements. Quick Open shows up to 80 matching paths. Symbol search returns up to 100 saved Swift and Rust declarations from files up to 4 MiB.
- The app is signed for local development. Distribution signing and notarization are outside this build.
