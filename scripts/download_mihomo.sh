#!/usr/bin/env bash
set -euo pipefail

DEST_DIR="$HOME/Library/Application Support/SwiftClash/bin"
DEST_BIN="$DEST_DIR/mihomo"
ARCH="$(uname -m)"

case "$ARCH" in
    arm64) MIHOMO_ARCH="arm64" ;;
    x86_64) MIHOMO_ARCH="amd64" ;;
    *)
        echo "Unsupported architecture: $ARCH" >&2
        exit 1
        ;;
esac

echo "==> Querying latest MetaCubeX/mihomo release for darwin-${MIHOMO_ARCH}..."
JSON="$(curl -fsSL "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")"

URL="$(echo "$JSON" | python3 -c "
import json, sys
data = json.load(sys.stdin)
arch = '${MIHOMO_ARCH}'
prefix = f'mihomo-darwin-{arch}-'
assets = [a for a in data.get('assets', []) if a['name'].startswith(prefix) and a['name'].endswith('.gz')]
preferred = [a for a in assets if 'compatible' not in a['name'] and 'go1' not in a['name']]
chosen = (preferred or assets)[0]
print(chosen['browser_download_url'])
")"

if [[ -z "$URL" ]]; then
    echo "ERROR: Could not locate darwin-${MIHOMO_ARCH} release asset." >&2
    exit 1
fi

mkdir -p "$DEST_DIR"
TMP_GZ="$(mktemp -t mihomo.XXXXXX.gz)"
trap 'rm -f "$TMP_GZ"' EXIT

echo "==> Downloading $URL..."
curl -fL "$URL" -o "$TMP_GZ"

echo "==> Extracting to $DEST_BIN..."
gunzip -c "$TMP_GZ" > "$DEST_BIN"
chmod 755 "$DEST_BIN"

echo "==> Installed:"
"$DEST_BIN" -v
