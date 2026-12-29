#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SwiftClash"
APP_DIR="$ROOT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building ${APP_NAME} (release)..."
cd "$ROOT_DIR"
swift build --disable-sandbox -c release

BIN_DIR="$(swift build --disable-sandbox -c release --show-bin-path)"
EXECUTABLE="$BIN_DIR/${APP_NAME}"

if [[ ! -x "$EXECUTABLE" ]]; then
    echo "ERROR: Built executable not found at $EXECUTABLE" >&2
    exit 1
fi

echo "==> Assembling ${APP_DIR}..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/${APP_NAME}"
chmod 755 "$MACOS_DIR/${APP_NAME}"

MIHOMO_SRC=""
for candidate in \
    "$ROOT_DIR/vendor/mihomo" \
    "$HOME/Library/Application Support/SwiftClash/bin/mihomo" \
    "/opt/homebrew/bin/mihomo" \
    "/usr/local/bin/mihomo" \
    "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo"; do
    if [[ -f "$candidate" && -x "$candidate" ]]; then
        MIHOMO_SRC="$candidate"
        break
    fi
done

if [[ -n "$MIHOMO_SRC" ]]; then
    echo "==> Embedding mihomo kernel from $MIHOMO_SRC..."
    cp "$MIHOMO_SRC" "$RESOURCES_DIR/mihomo"
    chmod 755 "$RESOURCES_DIR/mihomo"
    codesign --force --sign - "$RESOURCES_DIR/mihomo"
else
    echo "WARNING: No mihomo binary found to embed." >&2
fi

if [[ -f "$ROOT_DIR/Assets/AppIcon.icns" ]]; then
    echo "==> Embedding AppIcon.icns..."
    cp "$ROOT_DIR/Assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

for db in Country.mmdb geoip.dat geosite.dat ASN.mmdb; do
    for src_dir in "$ROOT_DIR/vendor" "/Applications/Clash Verge.app/Contents/Resources/resources"; do
        if [[ -f "$src_dir/$db" ]]; then
            echo "==> Embedding $db from $src_dir..."
            cp "$src_dir/$db" "$RESOURCES_DIR/$db"
            break
        fi
    done
done

cat > "$CONTENTS_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>SwiftClash</string>
    <key>CFBundleIdentifier</key>
    <string>com.swiftclash.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SwiftClash</string>
    <key>CFBundleDisplayName</key>
    <string>SwiftClash</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing ${APP_DIR}..."
codesign --force --deep --sign - "$APP_DIR"

echo "==> Done: ${APP_DIR}"
echo "Launch with: open \"$APP_DIR\""
