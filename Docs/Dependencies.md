# TACTIX Forge dependency decisions

Reviewed 22 December 2026. [Cargo.lock](../Core/Cargo.lock) and [Package.resolved](../Package.resolved) identify the exact inputs. Versions in the deferred table are examples of upstream activity. TACTIX Forge does not depend on those candidates.

On that date, `cargo audit --file Core/Cargo.lock` reported no advisories for the 40 locked crate dependencies it scanned. This check covers known RustSec advisories. It does not evaluate Swift packages, external tools, licenses or application behavior.

Rust classifies [Apple Silicon macOS as Tier 1](https://doc.rust-lang.org/rustc/platform-support/apple-darwin.html). The [build script](../script/build_and_run.sh) targets `aarch64-apple-darwin` and Swift `arm64` with macOS 27.0 as the minimum OS. The development host runs macOS 27.4 with Xcode 27.3 and the macOS 27.3 SDK. Check dependency updates against the deployment minimum, including any native code they compile or link.

## Included in the build

The Rust licenses below come from the locked package manifests. These are direct dependencies. Before distribution, review the complete resolved graph and bundle the applicable notices.

| Dependency and license | Maintenance and decision |
| --- | --- |
| [Ropey 1.6.1](https://docs.rs/crate/ropey/latest) · MIT | The stable release dates to 2023 and the 2.0 line has a beta. Keep 1.6.1 for UTF-16 indexing, local edits and shared snapshots. Check Unicode correctness and benchmark any migration. |
| [tree-sitter 0.27.3](https://github.com/tree-sitter/tree-sitter/releases), [tree-sitter-rust 0.24.2](https://github.com/tree-sitter/tree-sitter-rust/releases), [tree-sitter-swift 0.7.4](https://docs.rs/crate/tree-sitter-swift/0.7.4) · MIT | The runtime and both grammars published updates in 2026. Their native C code builds for arm64. Test each upgrade by comparing incremental highlighting with a fresh parse. |
| [ripgrep](https://github.com/BurntSushi/ripgrep/releases) `ignore` 0.4.35 · Unlicense OR MIT, [regex 1.13.2](https://docs.rs/crate/regex/1.13.2) · MIT OR Apache-2.0 | Both projects published November updates. Keep ignore-aware traversal and escaped literal matching. Benchmark ripgrep’s streaming search crates if reading each candidate file becomes a bottleneck. |
| [Serde 1.0.230](https://github.com/serde-rs/serde/releases) and [serde_json 1.0.157](https://github.com/serde-rs/json/releases) · MIT OR Apache-2.0 | Both released in December. Use JSON for workspace results. Document edits and viewport reads use typed C calls. |
| [libc 0.2.192](https://github.com/rust-lang/libc/releases) · MIT OR Apache-2.0 | The 0.2 branch received a December update. Keep allocation and release of exported strings paired inside Rust. |
| [SwiftTerm 1.21.0](https://github.com/migueldeicaza/SwiftTerm/releases/tag/v1.21.0) · MIT | **Shipped in the local app** with its resources and license. Its AppKit PTY view is separate from the editor. [Newer releases](https://github.com/migueldeicaza/SwiftTerm/releases) warrant PTY and input regression tests before updating. |

SwiftPM also resolves Swift Argument Parser 1.8.2 (Apache-2.0) for SwiftTerm’s [separate Termcast executable](https://github.com/migueldeicaza/SwiftTerm/blob/v1.21.0/Package.swift). TACTIX Forge links only the SwiftTerm library product.

## Deferred

These assessments concern target fit. None of the following libraries has been integrated or run in TACTIX Forge.

| Candidate and license | Maintenance, platform fit and trigger to revisit |
| --- | --- |
| [Tokio](https://github.com/tokio-rs/tokio/releases) · [MIT](https://github.com/tokio-rs/tokio/blob/tokio-1.55.0/tokio/Cargo.toml) | 1.55 shipped in December. An arm64 Rust runtime would add another scheduler alongside Swift concurrency and the parser worker. Revisit for concurrent Rust network services. |
| [git2](https://github.com/rust-lang/git2-rs/blob/main/CHANGELOG.md) · [MIT OR Apache-2.0](https://github.com/rust-lang/git2-rs/blob/main/Cargo.toml) | 0.21 shipped in May. [libgit2](https://libgit2.org/) supports macOS and uses GPLv2 with a linking exception. Verify the native arm64 build and transport dependencies if Git process overhead warrants embedding it. |
| [gix](https://raw.githubusercontent.com/GitoxideLabs/gitoxide/main/gix/CHANGELOG.md) · [MIT OR Apache-2.0](https://github.com/GitoxideLabs/gitoxide/blob/main/gix/Cargo.toml) | 0.91 shipped in November. Prefer a small Rust feature set for an arm64 read-only experiment. Compare status and diff behavior with the current `/usr/bin/git` integration first. |
| [SQLite](https://sqlite.org/changes.html) · [public domain](https://sqlite.org/copyright.html) | Upstream released 3.55 in December. The macOS 27.3 SDK’s 3.54.0 header passed an arm64 compiler check. Prefer the system library once a persistent index justifies migrations and invalidation. Check runtime capabilities separately. |
| [Wasmtime](https://docs.wasmtime.dev/stability-release.html) · [Apache-2.0 WITH LLVM-exception](https://github.com/bytecodealliance/wasmtime/blob/main/crates/wasmtime/Cargo.toml) | Upstream maintains LTS lines. [Cranelift supports AArch64 and Wasmtime supports macOS](https://docs.wasmtime.dev/stability-platform-support.html). Define extension permissions and resource budgets, then evaluate executable memory and signing on the hardened app. |
| [notify](https://github.com/notify-rs/notify/releases) · [CC0-1.0](https://github.com/notify-rs/notify/blob/notify-9.0.1/notify/Cargo.toml) | 9.0.1 shipped in December. Its [macOS FSEvents backend](https://docs.rs/notify/latest/notify/) fits workspace monitoring. TACTIX Forge already uses FSEvents directly from Swift. Revisit this crate if monitoring moves into the Rust core. |
| [tracing](https://docs.rs/crate/tracing/latest) · [MIT](https://github.com/tokio-rs/tracing/blob/tracing-0.1.45/tracing/Cargo.toml) | 0.1.45 shipped in December. Rust spans can run independently of AppKit. Add them when cross-thread performance analysis needs more than the document benchmarks, with explicit redaction before forwarding to macOS logs. |
