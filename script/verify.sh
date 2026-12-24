#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CARGO_TARGET_DIR="$PWD/Core/target"
export MACOSX_DEPLOYMENT_TARGET="$(sw_vers -productVersion | cut -d. -f1).0"
cargo fmt --manifest-path Core/Cargo.toml -- --check
cargo clippy --manifest-path Core/Cargo.toml --locked --all-targets -- -D warnings
cargo test --manifest-path Core/Cargo.toml --locked
./script/check_abi.sh
unset MACOSX_DEPLOYMENT_TARGET

./script/build_and_run.sh --build-only
APP="$PWD/dist/TACTIX Forge.app"
EXE="$APP/Contents/MacOS/TACTIX Forge"
PLIST="$APP/Contents/Info.plist"
plutil -lint "$PLIST"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    [[ "$(plutil -extract "$key" raw "$PLIST")" == "TACTIX Forge" ]]
done
[[ "$(plutil -extract CFBundleIdentifier raw "$PLIST")" == com.tactixengineering.forge ]]
[[ "$(plutil -extract NSHumanReadableCopyright raw "$PLIST")" == *"TACTIX Engineering"* ]]
ICON="$(plutil -extract CFBundleIconName raw "$PLIST")"
[[ "$(plutil -extract CFBundleIconFile raw "$PLIST")" == "$ICON" ]]
[[ -s "$APP/Contents/Resources/Assets.car" && -s "$APP/Contents/Resources/$ICON.icns" ]]
cmp Support/TACTIXEngineering.png "$APP/Contents/Resources/TACTIXEngineering.png"
[[ "$(plutil -extract LSMinimumSystemVersion raw "$APP/Contents/Info.plist")" == 27.0 ]]
[[ "$(lipo -archs "$EXE")" == arm64 ]]
xcrun vtool -show-build "$EXE" | grep -E '^[[:space:]]*minos 27\.0$'
codesign --verify --deep --strict --verbose=2 "$APP"
echo 'Release bundle verified. Running native tests from the app package.'
MTL_DEBUG_LAYER=1 ./script/host_tests.sh
