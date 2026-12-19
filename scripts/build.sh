#!/usr/bin/env bash
# Build version-separated single-file CLI and GUI deliverables into dist/v<VERSION>/.
#
# Outputs:
#   dist/v<VERSION>/https-time-sync_<VERSION>_all.deb    (Native Debian/Ubuntu/Pi .deb — zero trust prompts!)
#   dist/v<VERSION>/HTTPS-Time-Sync-v<VERSION>.desktop   (Portable USB double-click GUI app)
#   dist/v<VERSION>/https-time-sync-cli-v<VERSION>.sh    (All-in-one CLI manager + `gui` command)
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
import base64, collections, io, os, subprocess, sys, tarfile, tempfile, traceback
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
        subprocess.Popen(["zenity", "--error", "--no-markup", "--title=HTTPS Time Sync", "--text=" + msg[:800]])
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

def bfs_find(base, max_depth, seen_dirs):
    if not os.path.isdir(base):
        return None
    q = collections.deque([(base, 0)])
    while q:
        cur, depth = q.popleft()
        real = os.path.realpath(cur)
        if real in seen_dirs:
            continue
        seen_dirs.add(real)
        try:
            entries = list(os.scandir(cur))
        except Exception:
            continue
        # Check exact filename first, then any .desktop file in this folder
        for e in entries:
            if e.name == FNAME and has_marker(e.path):
                return e.path
        for e in entries:
            if e.name.endswith(".desktop") and e.name != FNAME and has_marker(e.path):
                return e.path
        if depth < max_depth:
            for e in entries:
                if e.is_dir(follow_symlinks=False) and not e.name.startswith(".") and e.name not in ("node_modules", "__pycache__"):
                    q.append((e.path, depth + 1))
    return None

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

    cwd = os.getcwd()
    home = os.path.expanduser("~")
    quick = [
        os.path.join(cwd, FNAME),
        os.path.join(home, "Desktop", FNAME),
        os.path.join(home, "Downloads", FNAME),
        os.path.join(home, FNAME),
    ]
    for p in quick:
        if has_marker(p):
            return p, extra

    seen_dirs = set()
    search_roots = [
        (cwd, 5),
        ("/media", 8),
        ("/run/media", 8),
        ("/mnt", 8),
        (os.path.join(home, "Desktop"), 6),
        (os.path.join(home, "Downloads"), 6),
        (os.path.join(home, "Documents"), 6),
        (home, 6),
        ("/tmp", 4),
    ]
    for base, max_depth in search_roots:
        found = bfs_find(base, max_depth, seen_dirs)
        if found:
            return found, extra
    return None, extra

try:
    self_path, extra_args = find_self(sys.argv)
    if not self_path:
        raise RuntimeError(
            "Could not locate " + FNAME + " payload file.\n"
            "argv=" + repr(sys.argv) + " cwd=" + repr(os.getcwd()) + "\n"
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
Name[ru]=HTTPS Time Sync — Синхронизация времени (v${VERSION})
Name[hy]=HTTPS Time Sync — Ժամանակի համաժամեցում (v${VERSION})
GenericName=Clock Synchronization Manager
GenericName[ru]=Менеджер синхронизации системных часов
GenericName[hy]=Համակարգի ժամացույցի համաժամեցման կառավարիչ
Comment=Install, update, sync, or configure HTTPS Time Sync
Comment[ru]=Установка, обновление, синхронизация и настройка HTTPS Time Sync
Comment[hy]=Տեղադրել, թարմացնել, համաժամեցնել կամ կարգավորել HTTPS Time Sync-ը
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
chmod 0755 "$GUI_OUT"

# ---------------------------------------------------------------------------
# 3. Build Native Debian / Ubuntu / Raspberry Pi OS Package (.deb)
# ---------------------------------------------------------------------------
DEB_OUT="${OUT_DIR}/https-time-sync_${VERSION}_all.deb"
if command -v python3 >/dev/null 2>&1; then
    echo "==> Building ${DEB_OUT}..."
    COMP_FILE="${WORK_DIR}/https-time-sync.completion"
    bash "${STAGE_DIR}/bin/https-time-sync" completion bash | tr -d '\r' > "$COMP_FILE"
    python3 -B - "$STAGE_DIR" "$COMP_FILE" "$DEB_OUT" "$VERSION" <<'PYDEB'
import gzip, io, os, sys, tarfile

stage_dir, comp_file, deb_out, version = sys.argv[1:5]

def make_targz(entries):
    buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=buf, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tf:
            seen = set()
            for arc, data, mode in entries:
                parts = arc.strip("./").split("/")
                for d in range(len(parts)):
                    dp = "./" if d == 0 else "./" + "/".join(parts[:d]) + "/"
                    if dp not in seen:
                        seen.add(dp)
                        di = tarfile.TarInfo(name=dp)
                        di.type = tarfile.DIRTYPE
                        di.mode = 0o755
                        di.uid = di.gid = di.mtime = 0
                        di.uname = di.gname = "root"
                        tf.addfile(di)
                if data is not None:
                    ti = tarfile.TarInfo(name=arc)
                    ti.size = len(data)
                    ti.mode = mode
                    ti.uid = ti.gid = ti.mtime = 0
                    ti.uname = ti.gname = "root"
                    tf.addfile(ti, io.BytesIO(data))
    return buf.getvalue()

def ar_member(name, payload):
    hdr = "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n".format(name, 0, 0, 0, 100644, len(payload)).encode("ascii")
    return hdr + payload + (b"\n" if len(payload) % 2 == 1 else b"")

cli_bytes = open(os.path.join(stage_dir, "bin", "https-time-sync"), "rb").read()
gui_bytes = open(os.path.join(stage_dir, "gui", "https-time-sync-gui.py"), "rb").read()
comp_bytes = open(comp_file, "rb").read()
desk_raw = open(os.path.join(stage_dir, "desktop", "https-time-sync.desktop"), "r", encoding="utf-8").read()
desk_bytes = desk_raw.replace("Exec=/usr/local/bin/https-time-sync-gui", "Exec=/usr/bin/https-time-sync-gui").encode("utf-8")

data_entries = [
    ("./usr/bin/https-time-sync", cli_bytes, 0o755),
    ("./usr/bin/https-time-sync-gui", gui_bytes, 0o755),
    ("./usr/share/applications/https-time-sync.desktop", desk_bytes, 0o644),
    ("./usr/share/bash-completion/completions/https-time-sync", comp_bytes, 0o644),
]
total_bytes = len(cli_bytes) + len(gui_bytes) + len(desk_bytes) + len(comp_bytes)

for dp, dirs, fns in os.walk(stage_dir):
    dirs.sort()
    for fn in sorted(fns):
        full = os.path.join(dp, fn)
        rel = os.path.relpath(full, stage_dir).replace(os.sep, "/")
        raw = open(full, "rb").read()
        mode = 0o755 if (os.stat(full).st_mode & 0o111) else 0o644
        data_entries.append(("./usr/share/https-time-sync/" + rel, raw, mode))
        total_bytes += len(raw)

data_tgz = make_targz(data_entries)
kb = max(1, (total_bytes + 1023) // 1024)
ctrl = (
    "Package: https-time-sync\n"
    "Version: {ver}\n"
    "Section: admin\n"
    "Priority: optional\n"
    "Architecture: all\n"
    "Installed-Size: {kb}\n"
    "Maintainer: Artur Frangian <noreply@localhost>\n"
    "Depends: bash, curl, python3 (>= 3.6)\n"
    "Description: Zero-idle fallback system clock synchronization over HTTPS\n"
    " Syncs Linux and Raspberry Pi system clocks once per boot over HTTPS\n"
    " Date headers on networks where NTP (UDP/123) and HTTP (TCP/80) are\n"
    " blocked. Includes a trilingual (EN/RU/HY) desktop GUI and git-style CLI.\n"
).format(ver=version, kb=kb).encode("utf-8")

post = (
    "#!/bin/sh\n"
    "set -e\n"
    "if command -v update-desktop-database >/dev/null 2>&1; then\n"
    "    update-desktop-database -q /usr/share/applications 2>/dev/null || true\n"
    "fi\n"
    "exit 0\n"
).encode("ascii")

control_tgz = make_targz([("./control", ctrl, 0o644), ("./postinst", post, 0o755), ("./postrm", post, 0o755)])
deb_bytes = b"!<arch>\n" + ar_member("debian-binary", b"2.0\n") + ar_member("control.tar.gz", control_tgz) + ar_member("data.tar.gz", data_tgz)
with open(deb_out, "wb") as fh:
    fh.write(deb_bytes)
os.chmod(deb_out, 0o644)
PYDEB
fi

echo ""
echo "Build complete! Versioned release artifacts in ${OUT_DIR}:"
ls -lh "$OUT_DIR"
