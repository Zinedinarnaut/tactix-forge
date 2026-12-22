#!/bin/bash
# Test the app package against the same arm64 Rust library as the release.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 ]] || { echo 'An arm64 Mac is required.' >&2; exit 1; }
MIN_OS="$(plutil -extract LSMinimumSystemVersion raw Support/Info.plist)"
if (( $(sw_vers -productVersion | cut -d. -f1) < ${MIN_OS%%.*} )); then
    echo "TACTIX Forge tests require macOS $MIN_OS or later." >&2
    exit 1
fi
MACOSX_DEPLOYMENT_TARGET="$MIN_OS" CARGO_TARGET_DIR="$PWD/Core/target" cargo build --locked --release \
    --target aarch64-apple-darwin --manifest-path Core/Cargo.toml
exec swift test --force-resolved-versions --arch arm64 "$@"
