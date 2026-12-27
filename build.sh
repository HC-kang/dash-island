#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="DashIsland"
DISPLAY_NAME="Dash Island"
BUNDLE_ID="dev.dashisland.DashIsland"
VERSION="$(cat VERSION)"
# Build identity for logs and bug reports: short commit, "+dirty" with local edits.
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
if [ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]; then COMMIT="$COMMIT+dirty"; fi
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: VERSION must be X.Y.Z (got '$VERSION')" >&2
  exit 1
fi

# scripts/release.sh sets SIGN_IDENTITY. Notarization needs the hardened runtime and a
# secure timestamp. Without it (local and PR builds) the signature stays ad hoc.
# Sign nested code first: the app seals the signatures inside it.
sign() {
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@"
  else
    codesign --force --sign - --timestamp=none "$@"
  fi
}

MODE="${1:-}"
BUILD_DIR="./build"
DEPLOYMENT_TARGET="13.0"
SWIFT_FLAGS="-O"
RELEASE=false
SPLIT=false  # The island draws in a helper process, IslandView.app, linked with resident/session.rs.
case "$MODE" in
  --release)
    # Keep a locally running build/DashIsland.app intact while packaging.
    RELEASE=true
    BUILD_DIR="./build-release"
    if [[ "${DASHISLAND_PYTHON_ONLY:-0}" == 1 ]]; then
      echo "Release builds require the native collector." >&2
      exit 1
    fi
    ;;
  --on-demand | --compact)
    SPLIT=true
    BUILD_DIR="./experiments/resident/out/${MODE#--}"
    SWIFT_FLAGS="-j 6 -O -D ISLAND_RESIDENT -D ISLAND_SPLIT"
    if [[ "$MODE" == --compact ]]; then SWIFT_FLAGS="$SWIFT_FLAGS -D ISLAND_COMPACT"; fi
    ;;
  --resident)
    # Same executable identity, settings, pollers and database. Stage away from
    # the running bundle. Only the drawing backend is experimental.
    BUILD_DIR="./experiments/resident/out/live"
    SWIFT_FLAGS="-j 6 -O -D ISLAND_RESIDENT"
    ;;
  --preview)
    APP_NAME="DashIslandPreview"
    DISPLAY_NAME="Dash Island Preview"
    BUNDLE_ID="dev.dashisland.Preview"
    BUILD_DIR="./build-preview"
    SWIFT_FLAGS="-O -D ISLAND_PREVIEW"
    ;;
  --dashboard)
    APP_NAME="DashIslandDashboard"
    DISPLAY_NAME="Dash Island Dashboard"
    BUNDLE_ID="dev.dashisland.Dashboard"
    BUILD_DIR="./build-dashboard"
    SWIFT_FLAGS="-O -D ISLAND_PREVIEW -D ISLAND_DASHBOARD"
    ;;
esac
if [[ "$BUILD_DIR" == ./experiments/* ]] &&
  ps -x -o comm= | grep -F "$PWD/${BUILD_DIR#./}/DashIsland.app/Contents/" >/dev/null; then
  echo "Stop the staged build before rebuilding it." >&2
  exit 1
fi
APP_DIR="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

rm -rf "$BUILD_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# Vendor logo PNGs (white marks for dark island chrome).
if [ -d Sources/Resources/VendorLogos ]; then
  mkdir -p "$RES_DIR/VendorLogos"
  cp -f Sources/Resources/VendorLogos/*.png "$RES_DIR/VendorLogos/" 2>/dev/null || true
fi

cp Sources/Resources/usage-prices.json "$RES_DIR/"
# UI translations (English is the development language; keys are the English copy).
for lproj in Sources/Resources/*.lproj; do
  [ -d "$lproj" ] && cp -R "$lproj" "$RES_DIR/"
done
# App icon (regenerate with: swift scripts/make-icon.swift).
cp Sources/Resources/AppIcon.icns "$RES_DIR/"
cp LICENSE "$RES_DIR/"
cp THIRD_PARTY_NOTICES.md "$RES_DIR/"
if [[ "$APP_NAME" == DashIsland ]]; then
  cp scripts/usage-collector.py scripts/connect-usage.py scripts/account-cli.py scripts/collector-runtime.py "$RES_DIR/"
  if [[ "${DASHISLAND_PYTHON_ONLY:-0}" != 1 ]]; then
    mkdir -p "$CONTENTS/Helpers"
    if $RELEASE; then
      # Cargo embeds absolute crate paths in panic messages, even after stripping.
      export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"$'\x1f'"--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo"$'\x1f'"--remap-path-prefix=$PWD=."
    fi
    MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" cargo build --locked --release --manifest-path collector/Cargo.toml --target-dir collector/target
    if $RELEASE; then
      cargo metadata --locked --offline --format-version 1 --filter-platform aarch64-apple-darwin \
        --manifest-path collector/Cargo.toml | python3 scripts/collector-notices.py > "$RES_DIR/Collector-Licenses.txt"
    fi
    cp collector/target/release/dash-island-collector "$CONTENTS/Helpers/"
    sign --identifier dev.dashisland.usage-collector "$CONTENTS/Helpers/dash-island-collector"
  fi
fi

SWIFT_SOURCES=$(find Sources -name '*.swift' | sort)

EXTRA=()
if $SPLIT; then
  MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" "${SESSION_RUSTC:-${RUSTC:-rustc}}" --edition 2021 --crate-type staticlib -O -C panic=abort \
    resident/session.rs -o "$BUILD_DIR/libsession.a"
  EXTRA=(-import-objc-header resident/session.h "$BUILD_DIR/libsession.a")
fi

swiftc \
  ${EXTRA[@]+"${EXTRA[@]}"} \
  -target "arm64-apple-macos${DEPLOYMENT_TARGET}" \
  $SWIFT_FLAGS \
  -parse-as-library \
  -framework SwiftUI \
  -framework AppKit \
  -framework Combine \
  -framework Security \
  -framework ServiceManagement \
  -framework CoreGraphics \
  -o "$MACOS_DIR/$APP_NAME" \
  $SWIFT_SOURCES

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
  <key>DashIslandCommit</key><string>$COMMIT</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>$DEPLOYMENT_TARGET</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF

if $SPLIT; then
  VIEW="$CONTENTS/Helpers/IslandView.app"
  mkdir -p "$VIEW/Contents/"{MacOS,Resources}
  cp "$MACOS_DIR/$APP_NAME" "$VIEW/Contents/MacOS/IslandView"
  cp -R "$RES_DIR"/{VendorLogos,*.lproj,AppIcon.icns,usage-prices.json} "$VIEW/Contents/Resources/"
  cp "$CONTENTS/Info.plist" "$VIEW/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string dev.dashisland.View "$VIEW/Contents/Info.plist"
  plutil -replace CFBundleExecutable -string IslandView "$VIEW/Contents/Info.plist"
  plutil -replace CFBundleName -string IslandView "$VIEW/Contents/Info.plist"
  sign "$VIEW"
fi

sign "$APP_DIR"

echo "✓ built $APP_DIR ($VERSION, $COMMIT)"
