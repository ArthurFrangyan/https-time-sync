#!/usr/bin/env python3
# Progressive-disclosure desktop GUI manager for https-time-sync.
# Supports native GTK3 (python3-gi) with automatic Tkinter (python3-tk) fallback.
# Works both as a standalone single-file installer/updater and as an installed Start Menu app.
#
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

import atexit
import base64
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from datetime import datetime, timezone

APP_NAME = "HTTPS Time Sync"
APP_VERSION = "2.1.3"

# Populated automatically when bundled into a single-file release by scripts/build.sh
EMBEDDED_PAYLOAD_B64 = ""

ROOT_PREFIX = os.environ.get("HTTPS_TIME_SYNC_ROOT", "")


def pjoin(*parts):
    """Join paths under optional ROOT_PREFIX (for staging/testing)."""
    rel = os.path.join(*parts)
    if ROOT_PREFIX:
        return os.path.join(ROOT_PREFIX, rel.lstrip("/"))
    return rel


def extract_script_version(path):
    """Read VERSION="..." from a bash script without executing it."""
    if not path or not os.path.isfile(path):
        return ""
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = re.match(r'^(?:readonly\s+)?VERSION="([^"]+)"', line.strip())
                if m:
                    return m.group(1)
    except OSError:
        pass
    return ""


def parse_config_file(path):
    """Safely parse KEY=VALUE config file (CRLF-safe, no code execution)."""
    data = {}
    if not path or not os.path.isfile(path):
        return data
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for raw in fh:
                line = raw.rstrip("\r\n").strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, val = line.split("=", 1)
                key = key.strip()
                val = val.strip()
                if len(val) >= 2 and (
                    (val[0] == '"' and val[-1] == '"')
                    or (val[0] == "'" and val[-1] == "'")
                ):
                    val = val[1:-1]
                else:
                    val = val.split("#", 1)[0].strip()
                if key:
                    data[key] = val
    except OSError:
        pass
    return data


def _run_capture(cmd, timeout=20):
    try:
        proc = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout.strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, str(exc)


class PayloadManager:
    """Locates source payload (either embedded base64 tar.gz, repo checkout, or installed helper)."""

    def __init__(self):
        self.temp_dir = None
        self.payload_dir = None
        self.has_installer = False
        self.bundled_version = APP_VERSION
        self._resolve()

    def _resolve(self):
        env_dir = os.environ.get("HTTPS_TIME_SYNC_PAYLOAD_DIR", "")
        if env_dir and os.path.isfile(os.path.join(env_dir, "install.sh")):
            self.payload_dir = env_dir
            self.has_installer = True
            if os.environ.get("HTTPS_TIME_SYNC_CLEANUP_DIR") == "1":
                self.temp_dir = env_dir
                atexit.register(self.cleanup)
        elif EMBEDDED_PAYLOAD_B64.strip():
            self.temp_dir = tempfile.mkdtemp(prefix="https-time-sync-gui-")
            os.chmod(self.temp_dir, 0o700)
            atexit.register(self.cleanup)
            raw_tar = base64.b64decode(EMBEDDED_PAYLOAD_B64.encode("ascii"))
            with tarfile.open(fileobj=io.BytesIO(raw_tar), mode="r:gz") as tf:
                self._safe_extract(tf, self.temp_dir)
            self.payload_dir = self.temp_dir
            self.has_installer = os.path.isfile(os.path.join(self.payload_dir, "install.sh"))
        else:
            # Running from source checkout (gui/https-time-sync-gui.py)
            here = os.path.dirname(os.path.abspath(__file__))
            repo_candidate = os.path.dirname(here)
            if os.path.isfile(os.path.join(repo_candidate, "install.sh")) and os.path.isfile(
                os.path.join(repo_candidate, "bin", "https-time-sync")
            ):
                self.payload_dir = repo_candidate
                self.has_installer = True

        if self.payload_dir:
            ver = extract_script_version(os.path.join(self.payload_dir, "bin", "https-time-sync"))
            if ver:
                self.bundled_version = ver

    @staticmethod
    def _safe_extract(tf, target_dir):
        abs_target = os.path.abspath(target_dir)
        for member in tf.getmembers():
            dest = os.path.abspath(os.path.join(abs_target, member.name))
            if not (dest == abs_target or dest.startswith(abs_target + os.sep)):
                raise ValueError(f"Unsafe path in embedded payload: {member.name}")
        if sys.version_info >= (3, 12):
            tf.extractall(abs_target, filter="data")
        else:
            tf.extractall(abs_target)

    def cleanup(self):
        if self.temp_dir and os.path.isdir(self.temp_dir):
            shutil.rmtree(self.temp_dir, ignore_errors=True)
            self.temp_dir = None

    def script_path(self, rel_path):
        if self.payload_dir:
            candidate = os.path.join(self.payload_dir, rel_path)
            if os.path.isfile(candidate):
                return candidate
        return ""

    def active_cli_bin(self):
        installed = pjoin("/usr/local/bin/https-time-sync")
        if os.path.isfile(installed):
            return installed
        return self.script_path(os.path.join("bin", "https-time-sync"))

    def active_uninstall_script(self):
        bundled = self.script_path("uninstall.sh")
        if bundled:
            return bundled
        installed = pjoin("/usr/local/share/https-time-sync/uninstall.sh")
        if os.path.isfile(installed):
            return installed
        return ""


class SystemController:
    """Inspects system state and executes read-only or privileged actions."""

    def __init__(self, payload):
        self.payload = payload
        self._nopasswd_sudo = None

    def has_passwordless_sudo(self):
        if self._nopasswd_sudo is not None:
            return self._nopasswd_sudo
        if ROOT_PREFIX or (hasattr(os, "geteuid") and os.geteuid() == 0):
            self._nopasswd_sudo = True
        elif shutil.which("sudo"):
            rc, _ = _run_capture(["sudo", "-n", "true"], timeout=3)
            self._nopasswd_sudo = (rc == 0)
        else:
            self._nopasswd_sudo = False
        return self._nopasswd_sudo

    def get_state(self):
        bin_path = pjoin("/usr/local/bin/https-time-sync")
        svc_path = pjoin("/etc/systemd/system/https-time-sync.service")
        conf_path = pjoin("/etc/https-time-sync.conf")
        stamp_path = os.environ.get(
            "HTTPS_TIME_SYNC_STAMP_FILE", pjoin("/run/https-time-sync.stamp")
        )

        installed = os.path.isfile(bin_path) or os.path.isfile(svc_path)
        installed_version = extract_script_version(bin_path) if os.path.isfile(bin_path) else ""
        bundled_version = self.payload.bundled_version

        if not installed:
            mode = "not_installed"
        elif self.payload.has_installer and (
            not installed_version or installed_version != bundled_version
        ):
            mode = "update_available"
        else:
            mode = "up_to_date"

        # Timezone
        tz_name = ""
        if shutil.which("timedatectl"):
            rc, out = _run_capture(["timedatectl", "show", "-p", "Timezone", "--value"], timeout=5)
            if rc == 0 and out:
                tz_name = out
        if not tz_name:
            tz_file = pjoin("/etc/timezone")
            if os.path.isfile(tz_file):
                try:
                    with open(tz_file, "r", encoding="utf-8", errors="replace") as fh:
                        tz_name = fh.read().strip()
                except OSError:
                    pass
        if not tz_name:
            tz_name = time.tzname[0] or "UTC"

        # NTP
        ntp_synced = "unknown"
        if shutil.which("timedatectl"):
            rc, out = _run_capture(
                ["timedatectl", "show", "-p", "NTPSynchronized", "--value"], timeout=5
            )
            if rc == 0 and out:
                ntp_synced = out

        # Boot stamp
        stamp_text = "Not synced this boot"
        stamp_present = False
        if os.path.isfile(stamp_path):
            stamp_present = True
            try:
                with open(stamp_path, "r", encoding="utf-8", errors="replace") as fh:
                    raw = fh.read().strip()
                if raw == "ntp":
                    stamp_text = "Synced via native NTP"
                elif raw.isdigit():
                    dt_local = datetime.fromtimestamp(int(raw)).astimezone()
                    stamp_text = f"Synced at {dt_local.strftime('%Y-%m-%d %H:%M:%S %Z')}"
                else:
                    stamp_text = f"Present ({raw})"
            except OSError:
                stamp_text = "Present"

        # Service state
        service_state = "Not installed"
        if installed:
            if shutil.which("systemctl"):
                rc_e, en = _run_capture(["systemctl", "is-enabled", "https-time-sync.service"], 5)
                rc_a, ac = _run_capture(["systemctl", "is-active", "https-time-sync.service"], 5)
                en = en if en else "installed"
                if ac in ("active", "activating"):
                    service_state = f"{en}, waiting for network"
                elif ac == "failed":
                    service_state = f"{en}, failed"
                elif stamp_present:
                    service_state = f"{en}, idle (synced this boot)"
                else:
                    service_state = f"{en}, {ac or 'inactive'}"
            else:
                service_state = "Installed"

        now_local = datetime.now().astimezone()
        now_utc = datetime.now(timezone.utc)
        config = parse_config_file(conf_path)

        return {
            "mode": mode,
            "installed": installed,
            "installed_version": installed_version or ("legacy" if installed else ""),
            "bundled_version": bundled_version,
            "has_installer": self.payload.has_installer,
            "has_uninstaller": bool(self.payload.active_uninstall_script()),
            "local_time": now_local.strftime("%Y-%m-%d %H:%M:%S %Z"),
            "utc_time": now_utc.strftime("%Y-%m-%d %H:%M:%S UTC"),
            "timezone": tz_name,
            "ntp_synced": ntp_synced,
            "stamp_text": stamp_text,
            "service_state": service_state,
            "passwordless_sudo": self.has_passwordless_sudo(),
            "config": config,
            "config_path": conf_path,
        }

    def list_timezones(self):
        common = [
            "UTC",
            "Asia/Yerevan",
            "Europe/London",
            "Europe/Berlin",
            "Europe/Paris",
            "Europe/Moscow",
            "America/New_York",
            "America/Chicago",
            "America/Los_Angeles",
            "Asia/Tokyo",
            "Asia/Dubai",
            "Asia/Tbilisi",
        ]
        if shutil.which("timedatectl"):
            rc, out = _run_capture(["timedatectl", "list-timezones"], timeout=5)
            if rc == 0 and out:
                zones = [line.strip() for line in out.splitlines() if line.strip()]
                if zones:
                    return zones
        return common

    def _wrap_privileged(self, cmd):
        if ROOT_PREFIX or (hasattr(os, "geteuid") and os.geteuid() == 0):
            return cmd
        # Prefer passwordless sudo when available (default on Raspberry Pi OS)
        if self.has_passwordless_sudo():
            return ["sudo", "-n"] + cmd
        if shutil.which("pkexec"):
            return ["pkexec"] + cmd
        if shutil.which("sudo"):
            return ["sudo", "-n"] + cmd
        return cmd

    def _run_action(self, cmd, privileged=False, timeout=180):
        full_cmd = self._wrap_privileged(cmd) if privileged else cmd
        used_pkexec = bool(full_cmd and full_cmd[0] == "pkexec")
        env = os.environ.copy()
        env["NO_COLOR"] = "1"
        try:
            proc = subprocess.run(
                full_cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=timeout,
                env=env,
                check=False,
            )
        except subprocess.TimeoutExpired:
            return False, "Action timed out. Please check network connectivity and try again.", ""
        except OSError as exc:
            return False, f"Failed to execute command: {exc}", ""

        output = (proc.stdout or "").strip()
        if used_pkexec and proc.returncode in (126, 127):
            return False, "Cancelled — authentication was dismissed. No changes were made.", output

        return proc.returncode == 0, "", output

    def install_or_update(self, timezone_override="", update_config=False, dry_run=False):
        script = self.payload.script_path("install.sh")
        if not script:
            return False, "Installer payload is not available in this launcher.", ""
        cmd = ["bash", script, "--with-gui"]
        if timezone_override:
            cmd += ["--timezone", timezone_override]
        if update_config:
            cmd.append("--update-config")
        if dry_run:
            cmd.append("--dry-run")
        ok, err, out = self._run_action(cmd, privileged=not dry_run, timeout=180)
        if ok:
            if dry_run:
                return True, "Preview completed (no changes were made).", out
            return True, "All done! HTTPS Time Sync is installed and active.", out
        return False, err or "Install/update finished with an error. See details below.", out

    def sync_now(self):
        cli_bin = self.payload.active_cli_bin()
        if not cli_bin:
            return False, "https-time-sync script not found.", ""
        ok, err, out = self._run_action(["bash", cli_bin, "--force", "--verbose"], privileged=True, timeout=60)
        if ok:
            return True, "Clock synchronized successfully.", out
        return False, err or "Could not synchronize clock right now. See details below.", out

    def test_endpoints(self):
        cli_bin = self.payload.active_cli_bin()
        if not cli_bin:
            return False, "https-time-sync script not found.", ""
        ok, err, out = self._run_action(["bash", cli_bin, "--check"], privileged=False, timeout=60)
        if ok:
            return True, "HTTPS endpoints responded and agreed.", out
        return False, err or "Could not reach HTTPS endpoints right now.", out

    def get_logs(self):
        if not shutil.which("journalctl"):
            return False, "journalctl is not available on this system.", ""
        ok, err, out = self._run_action(
            ["journalctl", "-u", "https-time-sync.service", "-n", "40", "--no-pager"],
            privileged=False,
            timeout=15,
        )
        if ok:
            return True, "Showing latest service log entries.", out or "(No log entries yet.)"
        return False, err or "Could not read service logs.", out

    def apply_settings(self, timezone_val="", force_ipv4="auto", allow_bootstrap="true"):
        if timezone_val and not re.match(r"^[A-Za-z0-9_/+.-]+$", timezone_val):
            return False, f"Invalid timezone name: {timezone_val}", ""
        if force_ipv4 not in ("auto", "true", "false"):
            return False, f"Invalid FORCE_IPV4 value: {force_ipv4}", ""
        if allow_bootstrap not in ("true", "false"):
            return False, f"Invalid ALLOW_INSECURE_BOOTSTRAP value: {allow_bootstrap}", ""

        conf_path = pjoin("/etc/https-time-sync.conf")
        tmp_cfg = ""
        try:
            if os.path.isfile(conf_path):
                with open(conf_path, "r", encoding="utf-8", errors="replace") as fh:
                    orig_lines = [ln.rstrip("\r\n") for ln in fh]
                new_lines = []
                seen_tz = seen_ip = seen_bt = False
                for line in orig_lines:
                    stripped = line.strip()
                    if stripped.startswith("TIMEZONE=") and timezone_val:
                        new_lines.append(f'TIMEZONE="{timezone_val}"')
                        seen_tz = True
                    elif stripped.startswith("FORCE_IPV4="):
                        new_lines.append(f'FORCE_IPV4="{force_ipv4}"')
                        seen_ip = True
                    elif stripped.startswith("ALLOW_INSECURE_BOOTSTRAP="):
                        new_lines.append(f"ALLOW_INSECURE_BOOTSTRAP={allow_bootstrap}")
                        seen_bt = True
                    else:
                        new_lines.append(line)
                if timezone_val and not seen_tz:
                    new_lines.append(f'TIMEZONE="{timezone_val}"')
                if not seen_ip:
                    new_lines.append(f'FORCE_IPV4="{force_ipv4}"')
                if not seen_bt:
                    new_lines.append(f"ALLOW_INSECURE_BOOTSTRAP={allow_bootstrap}")

                fd, tmp_cfg = tempfile.mkstemp(prefix="https-time-sync-cfg-")
                with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as out_fh:
                    out_fh.write("\n".join(new_lines) + "\n")

            helper = (
                "set -euo pipefail; "
                'tz="$1"; tmp="$2"; cfg="$3"; '
                'if [ -n "$tz" ] && command -v timedatectl >/dev/null 2>&1; then '
                '  timedatectl set-timezone "$tz"; '
                "fi; "
                'if [ -n "$tmp" ] && [ -f "$tmp" ]; then '
                '  install -m 0644 "$tmp" "$cfg"; '
                "fi; "
                'echo "Settings saved successfully."'
            )
            ok, err, out = self._run_action(
                ["bash", "-c", helper, "_", timezone_val, tmp_cfg, conf_path],
                privileged=True,
                timeout=30,
            )
        finally:
            if tmp_cfg and os.path.exists(tmp_cfg):
                try:
                    os.unlink(tmp_cfg)
                except OSError:
                    pass

        if ok:
            return True, "Settings saved.", out
        return False, err or "Failed to save settings.", out

    def uninstall(self, purge=False):
        script = self.payload.active_uninstall_script()
        if not script:
            return False, "Uninstaller script not found.", ""
        cmd = ["bash", script]
        if purge:
            cmd.append("--purge")
        ok, err, out = self._run_action(cmd, privileged=True, timeout=60)
        if ok:
            return True, "HTTPS Time Sync has been uninstalled.", out
        return False, err or "Uninstall encountered an error.", out


# ---------------------------------------------------------------------------
# GTK3 Frontend (Native Raspberry Pi OS / Linux Desktop)
# ---------------------------------------------------------------------------
def run_gtk_ui(controller):
    import gi

    gi.require_version("Gtk", "3.0")
    from gi.repository import GLib, Gtk

    class MainWindow(Gtk.Window):
        def __init__(self):
            super().__init__(title=APP_NAME)
            self.set_default_size(560, 420)
            self.set_border_width(16)
            self.set_position(Gtk.WindowPosition.CENTER)
            self.set_icon_name("preferences-system-time")
            self.busy = False
            self.state = {}

            root_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
            self.add(root_box)

            # Header
            header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
            icon = Gtk.Image.new_from_icon_name("preferences-system-time", Gtk.IconSize.DIALOG)
            header.pack_start(icon, False, False, 0)

            title_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
            self.title_lbl = Gtk.Label()
            self.title_lbl.set_halign(Gtk.Align.START)
            self.title_lbl.set_markup(f"<b><big>{APP_NAME}</big></b>")
            self.subtitle_lbl = Gtk.Label(
                label="Automatic fallback clock sync over HTTPS for Raspberry Pi & Linux"
            )
            self.subtitle_lbl.set_halign(Gtk.Align.START)
            self.subtitle_lbl.get_style_context().add_class("dim-label")
            title_box.pack_start(self.title_lbl, False, False, 0)
            title_box.pack_start(self.subtitle_lbl, False, False, 0)
            header.pack_start(title_box, True, True, 0)

            self.ver_lbl = Gtk.Label()
            self.ver_lbl.set_halign(Gtk.Align.END)
            self.ver_lbl.set_valign(Gtk.Align.START)
            header.pack_end(self.ver_lbl, False, False, 0)
            root_box.pack_start(header, False, False, 0)

            root_box.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

            # Status card
            status_frame = Gtk.Frame()
            status_grid = Gtk.Grid(column_spacing=12, row_spacing=4)
            status_grid.set_border_width(10)
            status_frame.add(status_grid)

            self.status_badge = Gtk.Label()
            self.status_badge.set_halign(Gtk.Align.START)
            status_grid.attach(self.status_badge, 0, 0, 2, 1)

            self.clock_val = Gtk.Label()
            self.clock_val.set_halign(Gtk.Align.START)
            self.tz_val = Gtk.Label()
            self.tz_val.set_halign(Gtk.Align.START)
            self.svc_val = Gtk.Label()
            self.svc_val.set_halign(Gtk.Align.START)

            for row, (label_txt, widget) in enumerate(
                [("Clock:", self.clock_val), ("Timezone:", self.tz_val), ("Service:", self.svc_val)],
                start=1,
            ):
                lbl = Gtk.Label()
                lbl.set_markup(f"<b>{label_txt}</b>")
                lbl.set_halign(Gtk.Align.START)
                status_grid.attach(lbl, 0, row, 1, 1)
                status_grid.attach(widget, 1, row, 1, 1)

            root_box.pack_start(status_frame, False, False, 0)

            # Primary Call-to-Action (progressive disclosure!)
            self.primary_btn = Gtk.Button(label="Install HTTPS Time Sync")
            self.primary_btn.set_size_request(-1, 44)
            self.primary_btn.get_style_context().add_class("suggested-action")
            self.primary_btn.connect("clicked", self.on_primary_clicked)
            root_box.pack_start(self.primary_btn, False, False, 4)

            self.primary_hint = Gtk.Label()
            self.primary_hint.set_line_wrap(True)
            self.primary_hint.set_halign(Gtk.Align.CENTER)
            self.primary_hint.get_style_context().add_class("dim-label")
            root_box.pack_start(self.primary_hint, False, False, 0)

            # Progress / feedback bar
            self.feedback_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            self.spinner = Gtk.Spinner()
            self.feedback_lbl = Gtk.Label()
            self.feedback_lbl.set_halign(Gtk.Align.START)
            self.feedback_lbl.set_line_wrap(True)
            self.feedback_box.pack_start(self.spinner, False, False, 0)
            self.feedback_box.pack_start(self.feedback_lbl, True, True, 0)
            root_box.pack_start(self.feedback_box, False, False, 0)

            # Secondary tools (visible directly when installed & up to date; collapsed in expander before install!)
            self.tools_bar = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            self.btn_test = Gtk.Button(label="Test Connection")
            self.btn_settings = Gtk.Button(label="Settings")
            self.btn_logs = Gtk.Button(label="Logs")
            self.btn_uninstall = Gtk.Button(label="Uninstall")
            self.btn_uninstall.get_style_context().add_class("destructive-action")

            self.btn_test.connect("clicked", lambda *_: self.run_task("Testing HTTPS endpoints...", controller.test_endpoints, expand_log=True))
            self.btn_settings.connect("clicked", self.on_settings_clicked)
            self.btn_logs.connect("clicked", lambda *_: self.run_task("Loading service logs...", controller.get_logs, expand_log=True))
            self.btn_uninstall.connect("clicked", self.on_uninstall_clicked)

            for b in (self.btn_test, self.btn_settings, self.btn_logs, self.btn_uninstall):
                self.tools_bar.pack_start(b, True, True, 0)
            root_box.pack_start(self.tools_bar, False, False, 0)

            # Collapsible "More options" expander for first-time / update states
            self.more_expander = Gtk.Expander(label="More options (Test connection, Preview, Uninstall)")
            more_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            more_box.set_margin_top(6)
            self.btn_more_test = Gtk.Button(label="Test Connection")
            self.btn_more_preview = Gtk.Button(label="Preview Install")
            self.btn_more_sync = Gtk.Button(label="Sync Now")
            self.btn_more_uninstall = Gtk.Button(label="Uninstall")

            self.btn_more_test.connect("clicked", lambda *_: self.run_task("Testing HTTPS endpoints...", controller.test_endpoints, expand_log=True))
            self.btn_more_preview.connect("clicked", lambda *_: self.run_task("Previewing installation...", lambda: controller.install_or_update(dry_run=True), expand_log=True))
            self.btn_more_sync.connect("clicked", lambda *_: self.run_task("Syncing clock...", controller.sync_now, expand_log=True))
            self.btn_more_uninstall.connect("clicked", self.on_uninstall_clicked)

            for b in (self.btn_more_test, self.btn_more_preview, self.btn_more_sync, self.btn_more_uninstall):
                more_box.pack_start(b, True, True, 0)
            self.more_expander.add(more_box)
            root_box.pack_start(self.more_expander, False, False, 0)

            # Collapsible output log
            self.log_expander = Gtk.Expander(label="Details")
            scroll = Gtk.ScrolledWindow()
            scroll.set_min_content_height(140)
            scroll.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
            self.log_view = Gtk.TextView()
            self.log_view.set_editable(False)
            self.log_view.set_monospace(True)
            self.log_view.set_wrap_mode(Gtk.WrapMode.WORD_CHAR)
            scroll.add(self.log_view)
            self.log_expander.add(scroll)
            root_box.pack_start(self.log_expander, True, True, 0)

            self.connect("destroy", Gtk.main_quit)
            self.refresh_state()
            GLib.timeout_add_seconds(5, self._periodic_clock_tick)

        def _periodic_clock_tick(self):
            if not self.busy:
                now_local = datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
                stamp = self.state.get("stamp_text", "")
                self.clock_val.set_text(f"{now_local}  ({stamp})" if stamp else now_local)
            return True

        def set_busy(self, busy, message=""):
            self.busy = busy
            for w in (
                self.primary_btn,
                self.btn_test,
                self.btn_settings,
                self.btn_logs,
                self.btn_uninstall,
                self.btn_more_test,
                self.btn_more_preview,
                self.btn_more_sync,
                self.btn_more_uninstall,
            ):
                w.set_sensitive(not busy)
            if busy:
                self.spinner.start()
                self.feedback_lbl.set_text(message)
            else:
                self.spinner.stop()

        def set_log(self, text, expand=False):
            buf = self.log_view.get_buffer()
            buf.set_text(text or "")
            if expand and text:
                self.log_expander.set_expanded(True)

        def refresh_state(self):
            self.state = controller.get_state()
            st = self.state
            mode = st["mode"]

            self.ver_lbl.set_markup(f"<small>v{st['bundled_version']}</small>")
            self.clock_val.set_text(f"{st['local_time']}  ({st['stamp_text']})")
            self.tz_val.set_text(f"{st['timezone']}   |   Native NTP: {st['ntp_synced']}")
            self.svc_val.set_text(st["service_state"])

            if mode == "not_installed":
                self.status_badge.set_markup("<b>Status:</b> Not installed yet")
                self.primary_btn.set_label(f"Install HTTPS Time Sync (v{st['bundled_version']})")
                if st.get("passwordless_sudo"):
                    self.primary_hint.set_text(
                        "Installs automatic background clock sync and adds this app to your menu."
                    )
                else:
                    self.primary_hint.set_text(
                        "Installs automatic background clock sync and adds this app to your menu. "
                        "You will be asked for your password once."
                    )
                self.tools_bar.hide()
                self.more_expander.show()
                self.btn_more_uninstall.hide()
                self.btn_more_preview.show()
            elif mode == "update_available":
                old_v = st["installed_version"]
                self.status_badge.set_markup(
                    f"<b>Status:</b> Installed ({old_v}) — <b>Update to v{st['bundled_version']} available</b>"
                )
                self.primary_btn.set_label(f"Update to v{st['bundled_version']}")
                self.primary_hint.set_text(
                    "Upgrades safely and keeps your existing settings automatically."
                )
                self.tools_bar.hide()
                self.more_expander.show()
                self.btn_more_uninstall.show()
                self.btn_more_preview.show()
            else:
                self.status_badge.set_markup(
                    f"<span foreground='#2e7d32'><b>✓ Installed &amp; Active (v{st['installed_version']})</b></span>"
                )
                self.primary_btn.set_label("Sync Clock Now")
                self.primary_hint.set_text(
                    "Automatic boot sync is active. Use the button above anytime to sync immediately."
                )
                self.more_expander.hide()
                self.tools_bar.show()
                self.btn_uninstall.set_visible(st["has_uninstaller"])

        def run_task(self, status_msg, func, expand_log=False):
            if self.busy:
                return
            self.set_busy(True, status_msg)

            def worker():
                ok, summary, output = func()
                GLib.idle_add(self._on_task_done, ok, summary, output, expand_log)

            threading.Thread(target=worker, daemon=True).start()

        def _on_task_done(self, ok, summary, output, expand_log):
            self.set_busy(False)
            color = "#2e7d32" if ok else "#c62828"
            prefix = "✓ " if ok else "⚠ "
            safe_summary = GLib.markup_escape_text(summary)
            self.feedback_lbl.set_markup(f"<span foreground='{color}'><b>{prefix}{safe_summary}</b></span>")
            self.set_log(output, expand=(expand_log or not ok))
            self.refresh_state()
            return False

        def on_primary_clicked(self, *_):
            mode = self.state.get("mode", "not_installed")
            if mode == "not_installed":
                self.run_task("Installing HTTPS Time Sync...", lambda: controller.install_or_update())
            elif mode == "update_available":
                self.run_task("Updating HTTPS Time Sync...", lambda: controller.install_or_update())
            else:
                self.run_task("Syncing clock via HTTPS...", controller.sync_now)

        def on_settings_clicked(self, *_):
            dialog = Gtk.Dialog(title="Settings — HTTPS Time Sync", transient_for=self, flags=0)
            dialog.add_buttons(Gtk.STOCK_CANCEL, Gtk.ResponseType.CANCEL, Gtk.STOCK_SAVE, Gtk.ResponseType.OK)
            dialog.set_default_size(420, -1)
            box = dialog.get_content_area()
            box.set_border_width(12)
            box.set_spacing(10)

            grid = Gtk.Grid(column_spacing=10, row_spacing=8)
            box.add(grid)

            # Timezone selector
            tz_lbl = Gtk.Label(label="Timezone:")
            tz_lbl.set_halign(Gtk.Align.START)
            tz_combo = Gtk.ComboBoxText.new_with_entry()
            cur_tz = self.state.get("timezone", "")
            zones = controller.list_timezones()
            if cur_tz and cur_tz not in zones:
                tz_combo.append_text(cur_tz)
            for z in zones:
                tz_combo.append_text(z)
            tz_combo.get_child().set_text(cur_tz)
            grid.attach(tz_lbl, 0, 0, 1, 1)
            grid.attach(tz_combo, 1, 0, 1, 1)

            # IPv4 mode
            ip_lbl = Gtk.Label(label="IP Mode (FORCE_IPV4):")
            ip_lbl.set_halign(Gtk.Align.START)
            ip_combo = Gtk.ComboBoxText()
            for opt in ("auto", "true", "false"):
                ip_combo.append_text(opt)
            cur_ip = self.state.get("config", {}).get("FORCE_IPV4", "auto")
            ip_combo.set_active({"auto": 0, "true": 1, "false": 2}.get(cur_ip, 0))
            grid.attach(ip_lbl, 0, 1, 1, 1)
            grid.attach(ip_combo, 1, 1, 1, 1)

            # Cold-boot TLS bootstrap checkbox
            cur_boot = self.state.get("config", {}).get("ALLOW_INSECURE_BOOTSTRAP", "true") == "true"
            boot_chk = Gtk.CheckButton(label="Allow stale-clock TLS bootstrap (recommended for Raspberry Pi)")
            boot_chk.set_active(cur_boot)
            grid.attach(boot_chk, 0, 2, 2, 1)

            dialog.show_all()
            resp = dialog.run()
            new_tz = tz_combo.get_active_text() or ""
            new_ip = ip_combo.get_active_text() or "auto"
            new_boot = "true" if boot_chk.get_active() else "false"
            dialog.destroy()

            if resp == Gtk.ResponseType.OK:
                self.run_task(
                    "Saving settings...",
                    lambda: controller.apply_settings(new_tz.strip(), new_ip, new_boot),
                )

        def on_uninstall_clicked(self, *_):
            dialog = Gtk.MessageDialog(
                transient_for=self,
                flags=0,
                message_type=Gtk.MessageType.WARNING,
                buttons=Gtk.ButtonsType.OK_CANCEL,
                text="Uninstall HTTPS Time Sync?",
            )
            dialog.format_secondary_text(
                "This stops and removes the background boot service, network hooks, and app launcher."
            )
            purge_chk = Gtk.CheckButton(label="Also remove saved settings (/etc/https-time-sync.conf)")
            dialog.get_content_area().pack_start(purge_chk, False, False, 6)
            purge_chk.show()

            resp = dialog.run()
            purge = purge_chk.get_active()
            dialog.destroy()

            if resp == Gtk.ResponseType.OK:
                self.run_task("Uninstalling HTTPS Time Sync...", lambda: controller.uninstall(purge=purge))

    win = MainWindow()
    win.show_all()
    win.refresh_state()
    Gtk.main()


# ---------------------------------------------------------------------------
# Tkinter Fallback Frontend (when python3-gi / GTK3 is unavailable)
# ---------------------------------------------------------------------------
def run_tk_ui(controller):
    import tkinter as tk
    from tkinter import messagebox, scrolledtext, ttk

    root = tk.Tk()
    root.title(APP_NAME)
    root.minsize(540, 380)
    root.columnconfigure(0, weight=1)

    state = {}
    busy = [False]
    more_open = [False]
    log_open = [False]

    main_frame = ttk.Frame(root, padding=16)
    main_frame.grid(row=0, column=0, sticky="nsew")
    root.rowconfigure(0, weight=1)
    main_frame.columnconfigure(0, weight=1)

    # Header
    hdr = ttk.Frame(main_frame)
    hdr.grid(row=0, column=0, sticky="ew")
    hdr.columnconfigure(0, weight=1)
    ttk.Label(hdr, text=APP_NAME, font=("TkDefaultFont", 14, "bold")).grid(row=0, column=0, sticky="w")
    ver_var = tk.StringVar()
    ttk.Label(hdr, textvariable=ver_var).grid(row=0, column=1, sticky="e")
    ttk.Label(hdr, text="Automatic fallback clock sync over HTTPS for Raspberry Pi & Linux").grid(
        row=1, column=0, columnspan=2, sticky="w"
    )
    ttk.Separator(main_frame, orient="horizontal").grid(row=1, column=0, sticky="ew", pady=10)

    # Status box
    status_box = ttk.LabelFrame(main_frame, text="Current Status", padding=10)
    status_box.grid(row=2, column=0, sticky="ew")
    status_box.columnconfigure(1, weight=1)

    badge_var = tk.StringVar()
    clock_var = tk.StringVar()
    tz_var = tk.StringVar()
    svc_var = tk.StringVar()

    ttk.Label(status_box, textvariable=badge_var, font=("TkDefaultFont", 10, "bold")).grid(
        row=0, column=0, columnspan=2, sticky="w", pady=(0, 4)
    )
    for r, (k, v) in enumerate([("Clock:", clock_var), ("Timezone:", tz_var), ("Service:", svc_var)], start=1):
        ttk.Label(status_box, text=k).grid(row=r, column=0, sticky="w", padx=(0, 10))
        ttk.Label(status_box, textvariable=v).grid(row=r, column=1, sticky="w")

    # Primary button
    primary_var = tk.StringVar(value="Install HTTPS Time Sync")
    hint_var = tk.StringVar()
    primary_btn = tk.Button(
        main_frame,
        textvariable=primary_var,
        font=("TkDefaultFont", 11, "bold"),
        bg="#1976d2",
        fg="white",
        activebackground="#1565c0",
        activeforeground="white",
        pady=8,
        cursor="hand2",
    )
    primary_btn.grid(row=3, column=0, sticky="ew", pady=(14, 4))
    ttk.Label(main_frame, textvariable=hint_var, wraplength=500, justify="center").grid(row=4, column=0)

    feedback_var = tk.StringVar()
    feedback_lbl = ttk.Label(main_frame, textvariable=feedback_var, wraplength=500)
    feedback_lbl.grid(row=5, column=0, sticky="w", pady=(8, 4))

    # Secondary tools (when installed)
    tools_bar = ttk.Frame(main_frame)
    btn_test = ttk.Button(tools_bar, text="Test Connection")
    btn_settings = ttk.Button(tools_bar, text="Settings")
    btn_logs = ttk.Button(tools_bar, text="Logs")
    btn_uninstall = ttk.Button(tools_bar, text="Uninstall")
    for idx, b in enumerate((btn_test, btn_settings, btn_logs, btn_uninstall)):
        b.grid(row=0, column=idx, sticky="ew", padx=3)
        tools_bar.columnconfigure(idx, weight=1)

    # More options toggle (before install / update)
    more_frame = ttk.Frame(main_frame)
    more_inner = ttk.Frame(more_frame)
    btn_m_test = ttk.Button(more_inner, text="Test Connection")
    btn_m_preview = ttk.Button(more_inner, text="Preview Install")
    btn_m_sync = ttk.Button(more_inner, text="Sync Now")
    for idx, b in enumerate((btn_m_test, btn_m_preview, btn_m_sync)):
        b.grid(row=0, column=idx, sticky="ew", padx=3)
        more_inner.columnconfigure(idx, weight=1)

    def toggle_more():
        more_open[0] = not more_open[0]
        if more_open[0]:
            more_inner.grid(row=1, column=0, sticky="ew", pady=(4, 0))
            more_toggle.config(text="▾ More options")
        else:
            more_inner.grid_remove()
            more_toggle.config(text="▸ More options (Test connection, Preview)")

    more_toggle = ttk.Button(more_frame, text="▸ More options (Test connection, Preview)", command=toggle_more)
    more_toggle.grid(row=0, column=0, sticky="w")
    more_frame.columnconfigure(0, weight=1)

    # Collapsible log panel
    log_frame = ttk.Frame(main_frame)
    log_frame.grid(row=7, column=0, sticky="nsew", pady=(8, 0))
    main_frame.rowconfigure(7, weight=1)
    log_frame.columnconfigure(0, weight=1)
    log_text = scrolledtext.ScrolledText(log_frame, height=8, font=("TkFixedFont", 9))

    def set_log_visible(show):
        log_open[0] = show
        if show:
            log_text.grid(row=1, column=0, sticky="nsew", pady=(4, 0))
            log_frame.rowconfigure(1, weight=1)
            log_toggle.config(text="▾ Details")
        else:
            log_text.grid_remove()
            log_toggle.config(text="▸ Details")

    log_toggle = ttk.Button(log_frame, text="▸ Details", command=lambda: set_log_visible(not log_open[0]))
    log_toggle.grid(row=0, column=0, sticky="w")

    all_btns = (primary_btn, btn_test, btn_settings, btn_logs, btn_uninstall, btn_m_test, btn_m_preview, btn_m_sync)

    def set_busy_ui(flag, msg=""):
        busy[0] = flag
        st_name = "disabled" if flag else "normal"
        for b in all_btns:
            b.config(state=st_name)
        if msg:
            feedback_var.set(msg)

    def refresh():
        state.clear()
        state.update(controller.get_state())
        mode = state["mode"]
        ver_var.set(f"v{state['bundled_version']}")
        clock_var.set(f"{state['local_time']} ({state['stamp_text']})")
        tz_var.set(f"{state['timezone']}  |  Native NTP: {state['ntp_synced']}")
        svc_var.set(state["service_state"])

        if mode == "not_installed":
            badge_var.set("Not installed yet")
            primary_var.set(f"Install HTTPS Time Sync (v{state['bundled_version']})")
            hint_var.set("Installs automatic background clock sync and adds this app to your menu.")
            tools_bar.grid_remove()
            more_frame.grid(row=6, column=0, sticky="ew", pady=(4, 0))
        elif mode == "update_available":
            badge_var.set(f"Installed ({state['installed_version']}) — Update to v{state['bundled_version']} available")
            primary_var.set(f"Update to v{state['bundled_version']}")
            hint_var.set("Upgrades safely and keeps your existing settings.")
            tools_bar.grid_remove()
            more_frame.grid(row=6, column=0, sticky="ew", pady=(4, 0))
        else:
            badge_var.set(f"✓ Installed & Active (v{state['installed_version']})")
            primary_var.set("Sync Clock Now")
            hint_var.set("Automatic boot sync is active. Click above anytime to sync immediately.")
            more_frame.grid_remove()
            tools_bar.grid(row=6, column=0, sticky="ew", pady=(4, 0))

    def run_task(msg, fn, expand=False):
        if busy[0]:
            return
        set_busy_ui(True, msg)

        def worker():
            ok, summary, out = fn()

            def done():
                set_busy_ui(False)
                feedback_var.set(("✓ " if ok else "⚠ ") + summary)
                log_text.delete("1.0", tk.END)
                log_text.insert(tk.END, out or "")
                if (expand or not ok) and out:
                    set_log_visible(True)
                refresh()

            root.after(0, done)

        threading.Thread(target=worker, daemon=True).start()

    def on_primary():
        mode = state.get("mode", "not_installed")
        if mode in ("not_installed", "update_available"):
            run_task("Installing / updating HTTPS Time Sync...", lambda: controller.install_or_update())
        else:
            run_task("Syncing clock...", controller.sync_now)

    def on_settings():
        dlg = tk.Toplevel(root)
        dlg.title("Settings — HTTPS Time Sync")
        dlg.transient(root)
        dlg.grab_set()
        frm = ttk.Frame(dlg, padding=14)
        frm.grid(row=0, column=0, sticky="nsew")

        ttk.Label(frm, text="Timezone:").grid(row=0, column=0, sticky="w", pady=4)
        tz_sel = tk.StringVar(value=state.get("timezone", ""))
        tz_cb = ttk.Combobox(frm, textvariable=tz_sel, values=controller.list_timezones(), width=28)
        tz_cb.grid(row=0, column=1, sticky="ew", padx=(8, 0), pady=4)

        ttk.Label(frm, text="IP Mode (FORCE_IPV4):").grid(row=1, column=0, sticky="w", pady=4)
        ip_sel = tk.StringVar(value=state.get("config", {}).get("FORCE_IPV4", "auto"))
        ip_cb = ttk.Combobox(frm, textvariable=ip_sel, values=("auto", "true", "false"), state="readonly", width=28)
        ip_cb.grid(row=1, column=1, sticky="ew", padx=(8, 0), pady=4)

        boot_sel = tk.BooleanVar(value=state.get("config", {}).get("ALLOW_INSECURE_BOOTSTRAP", "true") == "true")
        ttk.Checkbutton(
            frm,
            text="Allow stale-clock TLS bootstrap (recommended for Raspberry Pi)",
            variable=boot_sel,
        ).grid(row=2, column=0, columnspan=2, sticky="w", pady=(8, 4))

        btn_row = ttk.Frame(frm)
        btn_row.grid(row=3, column=0, columnspan=2, sticky="e", pady=(10, 0))

        def save_and_close():
            new_tz = tz_sel.get().strip()
            new_ip = ip_sel.get().strip() or "auto"
            new_boot = "true" if boot_sel.get() else "false"
            dlg.destroy()
            run_task("Saving settings...", lambda: controller.apply_settings(new_tz, new_ip, new_boot))

        ttk.Button(btn_row, text="Cancel", command=dlg.destroy).grid(row=0, column=0, padx=4)
        ttk.Button(btn_row, text="Save", command=save_and_close).grid(row=0, column=1)

    def on_uninstall():
        if not messagebox.askyesno("Uninstall", "Remove HTTPS Time Sync service, hooks, and launcher?"):
            return
        purge = messagebox.askyesno("Remove Settings?", "Also delete /etc/https-time-sync.conf?")
        run_task("Uninstalling...", lambda: controller.uninstall(purge=purge))

    primary_btn.config(command=on_primary)
    btn_test.config(command=lambda: run_task("Testing endpoints...", controller.test_endpoints, expand=True))
    btn_settings.config(command=on_settings)
    btn_logs.config(command=lambda: run_task("Loading logs...", controller.get_logs, expand=True))
    btn_uninstall.config(command=on_uninstall)
    btn_m_test.config(command=lambda: run_task("Testing endpoints...", controller.test_endpoints, expand=True))
    btn_m_preview.config(command=lambda: run_task("Previewing install...", lambda: controller.install_or_update(dry_run=True), expand=True))
    btn_m_sync.config(command=lambda: run_task("Syncing clock...", controller.sync_now, expand=True))

    refresh()
    root.mainloop()


def show_fatal_error(msg):
    """Ensure startup errors are visible even when launched with Terminal=false."""
    try:
        with open("/tmp/https-time-sync-gui-launch.log", "w", encoding="utf-8") as fh:
            fh.write(msg + "\n")
    except OSError:
        pass
    if shutil.which("zenity") and (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
        try:
            subprocess.Popen(["zenity", "--error", "--no-markup", f"--title={APP_NAME}", f"--text={msg[:600]}"])
        except OSError:
            pass
    print(msg, file=sys.stderr)


def main():
    payload = PayloadManager()
    controller = SystemController(payload)

    args = sys.argv[1:]
    if "--version" in args or "-V" in args:
        print(f"https-time-sync-gui {payload.bundled_version}")
        return 0
    if "--help" in args or "-h" in args:
        print(
            f"Usage: {os.path.basename(sys.argv[0])} [--version] [--dump-state] [--help]\n\n"
            f"Desktop GUI manager for {APP_NAME} (v{payload.bundled_version})."
        )
        return 0
    if "--dump-state" in args:
        print(json.dumps(controller.get_state(), indent=2))
        return 0

    if not os.environ.get("DISPLAY") and not os.environ.get("WAYLAND_DISPLAY"):
        print(
            "No graphical display detected (DISPLAY/WAYLAND_DISPLAY not set).\n"
            "Use the CLI instead:\n"
            "  https-time-sync --status\n"
            "  https-time-sync --check\n"
            "  sudo https-time-sync --force",
            file=sys.stderr,
        )
        return 1

    # Prefer native GTK3 on Raspberry Pi OS / Linux Desktop; fall back to Tkinter
    gtk_err = None
    try:
        run_gtk_ui(controller)
        return 0
    except Exception as exc:
        gtk_err = exc

    try:
        run_tk_ui(controller)
        return 0
    except Exception as tk_err:
        show_fatal_error(
            f"ERROR: Could not start GUI (GTK3 error: {gtk_err}; Tkinter error: {tk_err}).\n"
            "Install GUI bindings with: sudo apt install -y python3-gi gir1.2-gtk-3.0\n"
            "Or use the CLI version instead."
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
