# TACTIX Forge performance baseline

## Phase 2 on macOS 27

On 23 December 2026 the release benchmarks passed on an Apple M4 with 16 GiB of unified memory, macOS 27.4 (26D5036g), Swift 6.4.4 and Rust 1.98.0. TACTIX Forge was open during the run. The 1 MiB Swift fixture includes 16,384 lines. The measurements below use 120 samples after 12 warmups. Times are in milliseconds.

| Measurement | Median | 95th percentile |
| --- | ---: | ---: |
| Key handler through document edit | 0.067 | 0.150 |
| Key handler through offscreen Metal completion | 1.560 | 8.272 |
| Cached viewport preparation | 0.279 | 0.386 |
| Changed row preparation | 0.405 | 0.498 |
| Encode, commit, wait and read 64 × 44 pixels | 0.437 | 7.175 |
| GPU command buffer | 0.088 | 0.417 |

The offscreen test excludes event delivery, SwiftUI scheduling, drawable acquisition, compositing and display. Run-to-run variation and background activity affect these numbers. They cannot establish on-screen latency or a frame rate.

## Phase 1 on macOS 27

On 23 December 2026, both release benchmarks passed using the shipping package on macOS 27.4 (26D5036g), Apple M4, 16 GiB and Xcode 27.3. The IDE was open during this run. For 120 simulated key events in the 1 MiB fixture, the median time from key handling to offscreen Metal completion was 1.134 ms and the 95th percentile was 7.659 ms. The test excludes on-screen presentation. The OS and test harness changed, so this single run cannot isolate a performance change.

## Historical macOS 26 measurements

This historical baseline comes from a single release-mode run on 22 December 2026 using an Apple M4 with 16 GiB of unified memory, macOS 26.6.2 (25G83), Xcode 27.3 (27C47), the macOS 27.3 SDK, Swift 6.4.4 and Rust 1.98.0. The Swift benchmarks used a separate library test harness on macOS 26. The Rust benchmark ran independently.

## Reproduce

Use a native arm64 shell on macOS 27.0 or later with Xcode selected and Rust installed. Current Swift benchmarks run directly against the shipping package. Record both the OS and harness changes when comparing with the historical baseline below. Close unrelated CPU or GPU workloads. Keep the power state, OS, device and compiler versions fixed when comparing builds.

```sh
./script/benchmark.sh
./script/benchmark.sh --profile
```

The first command runs the [Rust document benchmark](../Core/benches/document.rs) followed by the [AppKit input test](../Tests/TACTIXForgeTests/EditorLatencyTests.swift) and [Metal component test](../Tests/TACTIXForgeTests/MetalPerformanceTests.swift). The script sets `TACTIX_FORGE_BENCHMARKS=1` for the Swift tests, which emit `TACTIX_FORGE_BENCHMARK` records. Repeat at least three times and inspect the range of results before using a change as evidence of a regression. Debug validation and profilers change timings. Run those separately.

## Input and frames

All times are milliseconds, nearest-rank percentiles over 120 samples after 12 warmups. The target is a 2400 × 1760 pixel offscreen texture at 2× scale.

| Measured interval | p50 | p95 |
| --- | ---: | ---: |
| Key handler through document edit | 0.0195 | 0.0369 |
| Key handler through offscreen Metal completion | 0.8357 | 3.1120 |
| Prepare 40 cached styled rows | 0.2585 | 0.2764 |
| Prepare the same rows with one changed line | 0.3768 | 0.4115 |
| Encode, commit, await and read 64 × 44 pixels | 0.4302 | 2.2205 |
| GPU command buffer timestamps | 0.1139 | 0.2346 |

The first two rows use a 1 MiB Swift file with 16,384 LF-terminated lines. The test waits for the first parse, then inserts one character per iteration on line 8,193. It invokes the native key handler and checks the resulting caret and viewport. The longer interval includes the edit, undo registration, explicit view update, viewport extraction, layout, encoding, commit and wait. Background parsing may overlap edits. Language servers are disabled.

The remaining rows use a separate 14 pt multilingual fixture with syntax, a selection, a diagnostic and a caret. Each sample uses one command buffer in flight for the GPU test. Pixel readback checks that the shader produced colored text. The GPU interval is included in the wall time. Overlapping intervals cannot be summed.

These measurements exclude hardware input, OS event routing, SwiftUI scheduling, drawable acquisition, window compositing and display scanout. They do not establish a refresh rate or physical input-to-display latency.

## Rust document

Times are in **microseconds** per operation. Fixtures use 64-byte UTF-8 rows with decomposed accents, an emoji and Japanese text. The benchmark disables parsing and bypasses the Swift bridge. It runs four warmups and takes 41 samples for bulk operations or 1,001 for interactive operations.

| Measured operation | 1 MiB p50 | 1 MiB p95 | 16 MiB p50 | 16 MiB p95 |
| --- | ---: | ---: | ---: | ---: |
| Warm read and rope construction | 402.041 | 443.541 | 6709.625 | 6956.792 |
| Unicode insertion at the middle | 0.250 | 0.292 | 0.167 | 0.208 |
| Copy 60 consecutive rows | 38.416 | 42.750 | 39.667 | 44.542 |
| First edit while a snapshot is held | 0.416 | 0.458 | 0.417 | 0.459 |
| Export snapshot as UTF-8 | 29.667 | 30.333 | 1285.625 | 1494.458 |
| Export, write and rename | 684.125 | 1081.667 | 6610.125 | 8792.916 |

Insertion timing excludes the inverse deletion. The benchmark also reports snapshot creation and destruction averaged over batches of 128. Very small durations approach timer resolution. File reads use a warm local cache. Writes exclude fsync and the app's file coordination, permissions and conflict checks. Measure a real user save separately.

## Profiling and validation

The profile command launches only the synthetic Rust benchmark under Instruments Time Profiler. It saves a trace and table of contents in `.build/profiles/`. In the first capture, 919 samples had a usable top frame. Memory movement accounted for 256, UTF-8 validation for 158 and Ropey text metadata construction for 94. This trace mixes bulk file operations with edits. Profile those workloads in isolation before attributing costs to typing.

The full verification script enables Metal API validation. The rendering tests compare cold and warm output, inspect colored pixels, exercise atlas eviction and check narrow panes and stacked combining marks. The glyph cache retains up to four 1024 × 1024 RGBA8 textures per renderer (16 MiB of texels). In-flight commands can keep evicted pages alive. This limit excludes layout storage, buffers, Metal driver allocations and other app memory.

On macOS 27 and newer supported releases, measure time to first editable frame, idle CPU with and without focus, resident and peak memory, on-screen typing and scrolling, drawable stalls, and simultaneous parsing, indexing and language server workloads. Use Instruments Allocations and Metal System Trace alongside Time Profiler. Include long lines, mixed scripts, large pastes, two panes and external displays before selecting budgets.
