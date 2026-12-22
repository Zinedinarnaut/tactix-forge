#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# This host-only test does not change the deployment target of the application.
export CARGO_TARGET_DIR="$PWD/Core/target"
export MACOSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion | cut -d. -f1).0"
cargo build --locked --release --manifest-path Core/Cargo.toml

# ASan instruments the C caller and intercepts process allocations. The
# release Rust archive itself is compiled with the ordinary stable toolchain.
output=Core/target/release/abi-check
xcrun --sdk macosx clang -std=c11 -Wall -Wextra -Werror -pthread \
  -O1 -g -fno-omit-frame-pointer -fsanitize=address -ICore/include \
  Core/tests/abi.c Core/target/release/libide_core.a -o "$output"
"$output"
