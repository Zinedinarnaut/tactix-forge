# Building TACTIX Forge

Use a native arm64 shell, Xcode 27 and a Rust toolchain with Cargo. The app targets macOS 27.0. Run the script from the repository root. The first build downloads dependencies from the Swift and Rust lockfiles.

```sh
./script/build_and_run.sh
```

The script builds the Rust static library, links the Swift executable, copies the resources and signs `dist/TACTIX Forge.app` for local use. To work in Xcode, run the script once, then open `Package.swift`. Rerun it after changing the Rust code.

To adjust the app icon, open [TACTIXForge.icon](../Support/TACTIXForge.icon) in Icon Composer. The build compiles the layered icon and the standalone `.icns` file from that document. The TACTIX Engineering wordmark is a separate asset.

The bundle identifier is `com.tactixengineering.forge`. On first launch, the app imports previous editor settings, keyboard shortcuts, folder exclusions and recent projects without overwriting existing choices.

| Command | Behavior |
| --- | --- |
| `./script/build_and_run.sh --build-only` | Build and sign without launching |
| `./script/build_and_run.sh --verify` | Build, launch and verify the process |
| `./script/build_and_run.sh --logs` | Stream the launched app's unified logs |
| `./script/build_and_run.sh --debug` | Start LLDB with the staged executable |
| `TACTIX_FORGE_TEST_SOURCEKIT=1 ./script/build_and_run.sh --test` | Check Rust formatting and Clippy, exercise the ABI, verify the release app and run native tests with Metal API validation and live SourceKit-LSP |
| `cargo test --locked --manifest-path Core/Cargo.toml` | Run the independent core tests |
| `./script/benchmark.sh` | Run optimized document, editor input and Metal benchmarks |
| `./script/benchmark.sh --profile` | Record the Rust workload with Instruments Time Profiler |
| `cargo audit --file Core/Cargo.lock` | Check Rust advisories with cargo-audit installed |

The GPU tests require a Metal device. The terminal integration test runs a login shell in a temporary directory. Omit `TACTIX_FORGE_TEST_SOURCEKIT=1` to skip the live language server test.

Native tests run directly from the app's Swift package on macOS 27 or later and link the same arm64 Rust archive as the release build. The two timing tests run separately in release mode with `./script/benchmark.sh`.

## Focused tests

The end-to-end test edits a digit in a Swift file, compares its pixels before and after the edit, saves, then reopens the file and checks the bytes. Use these commands for native integration or sanitizer checks.

```sh
./script/host_tests.sh --filter EditorFlowTests
./script/host_tests.sh --sanitize thread --filter 'BridgeTests|DocumentIOTests|EditorFlowTests'
MTL_DEBUG_LAYER=1 ./script/host_tests.sh --sanitize address --filter 'BridgeTests|DocumentIOTests|EditorFlowTests|MetalTests'
./script/check_abi.sh
```

Sanitizers cover the Swift test builds and the C test caller as selected. The linked Rust library uses the ordinary stable toolchain. The C harness exercises independent snapshots from four threads. A separate Rust test compares 512 deterministic edits against a flat reference string.
