#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon is required.' >&2; exit 1; }
export CARGO_TARGET_DIR="$PWD/Core/target"
export MACOSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion | cut -d. -f1).0"
sw_vers
sysctl -n machdep.cpu.brand_string hw.memsize
swift --version
rustc --version
if [[ "${1:-}" == --profile ]]; then
    # Profile the synthetic native benchmark only. Do not sample unrelated processes.
    mkdir -p .build/profiles
    TRACE="$PWD/.build/profiles/document-$(date +%Y%m%d-%H%M%S).trace"
    EXE=$(cargo bench --locked --manifest-path Core/Cargo.toml --bench document --no-run --message-format=json |
        python3 -c 'import json,sys
print(next(m["executable"] for m in map(json.loads,sys.stdin) if m.get("executable") and m["target"]["name"] == "document"))')
    xcrun xctrace record --no-prompt --template 'Time Profiler' --time-limit 30s --output "$TRACE" --launch -- "$EXE"
    xcrun xctrace export "$TRACE" --toc --output "$TRACE.xml"
    echo "Instruments trace: $TRACE"
    exit
fi
cargo bench --locked --manifest-path Core/Cargo.toml --bench document
unset MACOSX_DEPLOYMENT_TARGET
TACTIX_FORGE_BENCHMARKS=1 ./script/host_tests.sh -c release --filter 'MetalPerformanceTests|EditorLatencyTests'
