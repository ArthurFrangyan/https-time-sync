#!/usr/bin/env bash
# Build version-separated single-file CLI and GUI deliverables into dist/v<VERSION>/.
#
# Outputs:
#   dist/v<VERSION>/https-time-sync-cli-v<VERSION>.sh    (All-in-one CLI manager)
#   dist/v<VERSION>/HTTPS-Time-Sync-v<VERSION>.desktop   (Double-click single-file GUI app)
#   dist/v<VERSION>/SHA256SUMS.txt                       (Release checksums)
#
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_BASE="${REPO_ROOT}/dist"

usage() {
    cat <<'EOF'
Usage: bash scripts/build.sh [OPTIONS]

Build version-separated single-file release artifacts into dist/v<VERSION>/.

Options:
      --out-dir DIR     Override base dist directory (default: ./dist)
  -h, --help            Show this help message and exit
EOF
}

while (( $# > 0 )); do
    case "$1" in
        --out-dir)
            if (( $# < 2 )); then
                echo "ERROR: --out-dir requires a path argument." >&2
                exit 2
            fi
            shift
            OUT_BASE="$1"
            ;;
        --out-dir=*)
            OUT_BASE="${1#*=}"
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option: $1 (try --help)" >&2
            exit 2
            ;;
    esac
    shift
done

for cmd in tar base64 tr mktemp; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: Required build tool '$cmd' is missing." >&2
        exit 1
    fi
done

extract_version() {
    local file="$1"
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ ^(readonly[[:space:]]+)?VERSION=\"([^\"]+)\" ]]; then
            printf '%s' "${BASH_REMATCH[2]}"
            return 0
        fi
    done < "$file"
    return 1
}

VERSION="$(extract_version "${REPO_ROOT}/bin/https-time-sync")"
if [[ -z "$VERSION" ]]; then
    echo "ERROR: Could not extract VERSION from bin/https-time-sync." >&2
    exit 1
fi

GIT_SHA="nogit"
if command -v git >/dev/null 2>&1 && git -C "$REPO_ROOT" rev-parse --short HEAD >/dev/null 2>&1; then
    GIT_SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"
fi

OUT_DIR="${OUT_BASE}/v${VERSION}"
mkdir -p "$OUT_DIR"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

STAGE_DIR="${WORK_DIR}/payload"
mkdir -p "$STAGE_DIR"

PAYLOAD_FILES=(
    "bin/https-time-sync"
    "cli/menu.sh"
    "gui/https-time-sync-gui.py"
    "desktop/https-time-sync.desktop"
    "etc/https-time-sync.conf"
    "hooks/90-https-time-sync-nm"
    "hooks/90-https-time-sync-dhcpcd"
    "hooks/90-https-time-sync-networkd"
    "systemd/https-time-sync.service"
    "install.sh"
    "uninstall.sh"
    "README.md"
    "LICENSE"
)

echo "==> Staging payload for v${VERSION} (${GIT_SHA})..."
for rel in "${PAYLOAD_FILES[@]}"; do
    src="${REPO_ROOT}/${rel}"
    dst="${STAGE_DIR}/${rel}"
    if [[ ! -f "$src" ]]; then
        echo "ERROR: Missing required source file: $rel" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$dst")"
    # Strip CR to guarantee pure LF inside every release bundle
    tr -d '\r' < "$src" > "$dst"
    case "$rel" in
        bin/*|cli/*|gui/*|install.sh|uninstall.sh|hooks/90-https-time-sync-nm|hooks/90-https-time-sync-networkd)
            chmod 0755 "$dst"
            ;;
        *)
            chmod 0644 "$dst"
            ;;
    esac
done

TAR_GZ="${WORK_DIR}/payload.tar.gz"
B64_FILE="${WORK_DIR}/payload.b64"
(cd "$STAGE_DIR" && tar -czf "$TAR_GZ" "${PAYLOAD_FILES[@]}")
base64 "$TAR_GZ" | tr -d '\r' > "$B64_FILE"

# ---------------------------------------------------------------------------
# 1. Build Single-File CLI Bundle
# ---------------------------------------------------------------------------
CLI_OUT="${OUT_DIR}/https-time-sync-cli-v${VERSION}.sh"
echo "==> Building ${CLI_OUT}..."

cat > "$CLI_OUT" <<EOF
#!/usr/bin/env bash
# HTTPS Time Sync — Single-File All-in-One CLI Manager (v${VERSION}, git:${GIT_SHA})
# Run with no arguments for an interactive menu, or pass commands (install, sync, status, check, uninstall).
#
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

set -euo pipefail

if ! command -v base64 >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1; then
    echo "ERROR: Both 'base64' and 'tar' are required to run this self-extracting bundle." >&2
    exit 1
fi

TMP_PAYLOAD="\$(mktemp -d)"
trap 'rm -rf "\$TMP_PAYLOAD"' EXIT

awk '/^__PAYLOAD_BELOW__\$/{flag=1;next} flag' "\$0" | base64 -d | tar -xzf - -C "\$TMP_PAYLOAD"

export HTTPS_TIME_SYNC_PAYLOAD_DIR="\$TMP_PAYLOAD"
export HTTPS_TIME_SYNC_INVOKED_AS="\$0"

rc=0
bash "\$TMP_PAYLOAD/cli/menu.sh" "\$@" || rc=\$?
exit "\$rc"

__PAYLOAD_BELOW__
EOF

cat "$B64_FILE" >> "$CLI_OUT"
chmod 0755 "$CLI_OUT"

# ---------------------------------------------------------------------------
# 2. Build Single-File Double-Click GUI App (.desktop)
# ---------------------------------------------------------------------------
GUI_FNAME="HTTPS-Time-Sync-v${VERSION}.desktop"
GUI_OUT="${OUT_DIR}/${GUI_FNAME}"
BUILD_ID="${VERSION}-${GIT_SHA}"
echo "==> Building ${GUI_OUT}..."

# Generate clean Python bootstrapper and base64-encode it so Exec= has zero quoting/escaping
# edge cases in pcmanfm/libfm (including Raspbian 10 Buster where %k may be omitted).
BOOT_PY="${WORK_DIR}/desktop_boot.py"
cat > "$BOOT_PY" <<PYEOF
import base64, io, os, subprocess, sys, tarfile, tempfile, traceback
from urllib.parse import unquote, urlparse

FNAME = "${GUI_FNAME}"
MARKER = b"#__BUILD_ID__:${BUILD_ID}"
LOG_PATH = "/tmp/https-time-sync-gui-launch.log"

def show_error(msg):
    try:
        with open(LOG_PATH, "w") as f:
            f.write(msg + "\n")
    except Exception:
        pass
    try:
        subprocess.Popen(["zenity", "--error", "--title=HTTPS Time Sync", "--text=" + msg[:600]])
    except Exception:
        pass
    sys.stderr.write(msg + "\n")

def has_marker(path):
    try:
        if not os.path.isfile(path):
            return False
        with open(path, "rb") as f:
            return MARKER in f.read(4096)
    except Exception:
        return False

def find_self(argv):
    extra = []
    if len(argv) > 1 and argv[1] and not argv[1].startswith("-"):
        p = argv[1]
        if p.startswith("file://"):
            p = unquote(urlparse(p).path)
        extra = argv[2:]
        if has_marker(p):
            return p, extra
    else:
        extra = argv[1:]

    cands = [os.path.join(os.getcwd(), FNAME)]
    home = os.path.expanduser("~")
    for sub in ("Desktop", "Downloads", ""):
        cands.append(os.path.join(home, sub, FNAME) if sub else os.path.join(home, FNAME))
    for p in cands:
        if has_marker(p):
            return p, extra

    roots = [
        os.path.join(home, "Desktop"),
        os.path.join(home, "Downloads"),
        "/media",
        "/run/media",
        "/mnt",
        home,
    ]
    seen = set()
    for base in roots:
        if not os.path.isdir(base):
            continue
        base_depth = base.rstrip("/").count("/")
        for root, dirs, files in os.walk(base):
            depth = root.rstrip("/").count("/") - base_depth
            if depth >= 3:
                dirs[:] = []
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for fn in files:
                if fn.endswith(".desktop"):
                    fp = os.path.join(root, fn)
                    if fp not in seen:
                        seen.add(fp)
                        if has_marker(fp):
                            return fp, extra
    return None, extra

try:
    self_path, extra_args = find_self(sys.argv)
    if not self_path:
        raise RuntimeError(
            "Could not locate " + FNAME + " payload file.\n"
            "Try copying it to Desktop or Downloads and opening it again."
        )
    data = open(self_path, "rb").read()
    raw = data.split(b"#__PAYLOAD_BEGIN__", 1)[1].split(b"#__PAYLOAD_END__", 1)[0]
    b64 = b"".join(l.lstrip(b"#").strip() for l in raw.splitlines())
    d = tempfile.mkdtemp(prefix="https-time-sync-")
    tf = tarfile.open(fileobj=io.BytesIO(base64.b64decode(b64)), mode="r:gz")
    if hasattr(tarfile, "data_filter"):
        tf.extractall(d, filter="data")
    else:
        tf.extractall(d)
    tf.close()
    os.environ["HTTPS_TIME_SYNC_PAYLOAD_DIR"] = d
    os.environ["HTTPS_TIME_SYNC_CLEANUP_DIR"] = "1"
    os.execv(sys.executable, [sys.executable, os.path.join(d, "gui", "https-time-sync-gui.py")] + extra_args)
except Exception:
    show_error("HTTPS Time Sync failed to start:\n\n" + traceback.format_exc())
    sys.exit(1)
PYEOF

BOOT_B64="$(base64 "$BOOT_PY" | tr -d '\r\n')"

# IMPORTANT: [Desktop Entry] MUST start at line 1, byte 0 for shared-mime-info (offset 0:32)
cat > "$GUI_OUT" <<EOF
[Desktop Entry]
# HTTPS Time Sync — Single-File Double-Click GUI Manager (v${VERSION}, git:${GIT_SHA})
# Works directly from FAT32/exFAT USB drives and ~/Downloads on Raspberry Pi OS / Linux Desktop.
# Author: Artur Frangian
# SPDX-License-Identifier: MIT
#__BUILD_ID__:${BUILD_ID}
Type=Application
Version=1.0
Name=HTTPS Time Sync (v${VERSION})
GenericName=Clock Synchronization Manager
Comment=Install, update, sync, or configure HTTPS Time Sync
Icon=preferences-system-time
Terminal=false
Categories=System;Settings;
StartupNotify=true
Exec=python3 -c "import base64;exec(base64.b64decode('${BOOT_B64}'))" %k

#__PAYLOAD_BEGIN__
EOF

# Prefix every base64 line with '#' so the .desktop file remains 100% FreeDesktop INI compliant
awk '{ print "#" $0 }' "$B64_FILE" >> "$GUI_OUT"
printf '#__PAYLOAD_END__\n' >> "$GUI_OUT"
chmod 0644 "$GUI_OUT"

# ---------------------------------------------------------------------------
# 3. Generate SHA256SUMS.txt
# ---------------------------------------------------------------------------
SUMS_OUT="${OUT_DIR}/SHA256SUMS.txt"
if command -v sha256sum >/dev/null 2>&1; then
    (cd "$OUT_DIR" && sha256sum "$(basename "$CLI_OUT")" "$(basename "$GUI_OUT")" > "$SUMS_OUT")
elif command -v shasum >/dev/null 2>&1; then
    (cd "$OUT_DIR" && shasum -a 256 "$(basename "$CLI_OUT")" "$(basename "$GUI_OUT")" > "$SUMS_OUT")
fi

echo ""
echo "Build complete! Versioned release artifacts in ${OUT_DIR}:"
ls -lh "$OUT_DIR"
