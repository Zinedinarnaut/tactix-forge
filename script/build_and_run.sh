#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-run}"
NAME="$(plutil -extract CFBundleName raw Support/Info.plist)"
EXECUTABLE="$(plutil -extract CFBundleExecutable raw Support/Info.plist)"
APP="$PWD/dist/$NAME.app"
EXE="$APP/Contents/MacOS/$EXECUTABLE"
case "$MODE" in
  run|--logs|--debug|--verify|--build-only|--test) ;;
  *) echo "Usage: $0 [--build-only|--test|--logs|--debug|--verify]" >&2; exit 2 ;;
esac
if [[ "$(uname -m)" != arm64 ]]; then
  echo "$NAME requires an Apple Silicon Mac and a native arm64 shell." >&2
  exit 1
fi
if [[ "$MODE" == --test ]]; then exec ./script/verify.sh; fi
MIN_OS="$(plutil -extract LSMinimumSystemVersion raw Support/Info.plist)"
if [[ "$MODE" != --build-only ]]; then
  if (( $(sw_vers -productVersion | cut -d. -f1) < ${MIN_OS%%.*} )); then
    echo "$NAME requires macOS $MIN_OS or later. Use --build-only to cross-compile." >&2
    exit 1
  fi
  # Ask only this checkout's running app to quit, honoring unsaved changes.
  if pgrep -fx "$EXE" >/dev/null; then
    osascript -e "tell application \"$APP\" to quit"
    for _ in {1..40}; do pgrep -fx "$EXE" >/dev/null || break; sleep 0.1; done
    if pgrep -fx "$EXE" >/dev/null; then echo "$NAME is still running." >&2; exit 1; fi
  fi
fi
export CARGO_TARGET_DIR="$PWD/Core/target"
MACOSX_DEPLOYMENT_TARGET="$MIN_OS" cargo build --locked --manifest-path Core/Cargo.toml --target aarch64-apple-darwin --release
swift build --force-resolved-versions --product TACTIXForge -c release --arch arm64
BIN="$(swift build --show-bin-path -c release --arch arm64)"
# Stage a complete new bundle. SwiftPM checkouts include read-only files,
# and copying over an old signature would leave stale resources behind.
mkdir -p "$PWD/dist"
STAGE="$(mktemp -d "$PWD/dist/.tactix-forge.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
BUNDLE="$STAGE/$NAME.app"
mkdir -p "$BUNDLE/Contents/"{MacOS,Resources}
cp "$BIN/TACTIXForge" "$BUNDLE/Contents/MacOS/$EXECUTABLE"
if [[ -d "$BIN/SwiftTerm_SwiftTerm.bundle" ]]; then
  ditto "$BIN/SwiftTerm_SwiftTerm.bundle" "$BUNDLE/Contents/Resources/SwiftTerm_SwiftTerm.bundle"
fi
cp .build/checkouts/SwiftTerm/LICENSE "$BUNDLE/Contents/Resources/SwiftTerm-LICENSE.txt"
cp Support/Info.plist "$BUNDLE/Contents/Info.plist"
cp Support/TACTIXEngineering.png "$BUNDLE/Contents/Resources/"
# Build the layered system icon and standalone Finder sizes from the same artwork.
ICON="$(plutil -extract CFBundleIconName raw Support/Info.plist)"
xcrun actool "$PWD/Support/$ICON.icon" --compile "$BUNDLE/Contents/Resources" \
  --platform macosx --target-device mac --minimum-deployment-target "$MIN_OS" \
  --app-icon "$ICON" --standalone-icon-behavior all \
  --output-partial-info-plist "$STAGE/Icon.plist" --output-format human-readable-text
codesign --force --sign - "$BUNDLE"
codesign --verify --deep --strict "$BUNDLE"
[[ "$(lipo -archs "$BUNDLE/Contents/MacOS/$EXECUTABLE")" == arm64 ]]
if [[ -e "$APP" ]]; then
  mv "$APP" "$STAGE/Previous.app"
fi
if ! mv "$BUNDLE" "$APP"; then
  if [[ -e "$STAGE/Previous.app" ]]; then mv "$STAGE/Previous.app" "$APP"; fi
  exit 1
fi
rm -rf "$STAGE"
trap - EXIT
echo "Built $APP"
case "$MODE" in
  --build-only) exit ;;
  --debug) exec lldb -- "$EXE" ;;
  --verify) /usr/bin/open -n "$APP"; sleep 2; pgrep -fx "$EXE" ;;
  --logs) /usr/bin/open -n "$APP"; exec /usr/bin/log stream --info --style compact --predicate 'process == "TACTIX Forge"' ;;
  run) /usr/bin/open -n "$APP" ;;
esac
