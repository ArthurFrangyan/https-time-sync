# https-time-sync (Zero-Idle Edition)

Reusable, best-practice fallback clock synchronization for Raspberry Pi and Linux computers operating behind networks that block NTP (UDP/123) and plain HTTP (TCP/80).

Available as **two single-file editions** — a double-click **GUI app** for regular Raspberry Pi Desktop users and an all-in-one **CLI manager** for terminal, SSH, and Raspberry Pi OS Lite.

## Zero-Idle Architecture

- **No periodic timer (0 idle wakeups, 0 idle SD writes):** Runs once at boot, syncs the clock, writes a RAM-only marker (`/run/https-time-sync.stamp`), and exits completely. There is no 60-second timer and no background polling once synced.
- **Silent backoff only while offline:** If the Raspberry Pi boots before internet is available on the router, the boot service sleeps quietly with exponential backoff (`5s` → `10s` → `20s` → ... → `120s`), logs offline status only once, exits cleanly on shutdown (`SIGTERM`), and terminates permanently the moment it syncs once.
- **Instant wake on link-up (NetworkManager, `dhcpcd`, `systemd-networkd`):** Includes hooks for NetworkManager (Bookworm/Trixie), classic Raspberry Pi OS `dhcpcd` (Bullseye, including static IP configs), and `networkd-dispatcher`. Hooks wake the service via `SIGUSR1` (`reload-or-restart`) without interrupting in-flight queries, and exit immediately once `/run/https-time-sync.stamp` exists.
- **Respects native NTP & avoids unnecessary steps:** Leaves `systemd-timesyncd` enabled (with a short configurable boot grace period), re-checks `NTPSynchronized=yes` before stepping, and skips stepping/RTC writes if the clock is already within `MIN_STEP_SEC` (default `2s`).
- **Two-phase TLS verification (captive-portal & MITM safe):** Always attempts verified TLS first. Only if verified TLS fails due to a stale clock (e.g., cold Raspberry Pi boot) does it bootstrap via `--insecure` and immediately require a verified TLS confirmation—rolling back the clock if an untrusted CA or captive portal is detected.
- **Monotonic-compensated median quorum & locale safety:** Queries four independent HTTPS providers (`google.com`, `deb.debian.org`, `1.1.1.1`, `apple.com`), adjusts timestamps for query latency and RTT using `/proc/uptime`, takes the median of the agreeing cluster, forces `LC_ALL=C` for non-English locales, and persists the synced time to `fake-hwclock`, hardware RTC (`/dev/rtc0`), and `/var/lib/systemd/timesync/clock`.

---

## Easy Setup: Single-File Releases (Recommended)

Each release provides two self-contained files in `dist/v<VERSION>/` (and on GitHub Releases) that work across **all architectures** (`armhf`, `arm64`, `x86_64`) with no extra packages required:

### Option 1: GUI Edition (Raspberry Pi OS / Linux Desktop — No Terminal Needed)
1. Copy **`HTTPS-Time-Sync-v2.1.3.desktop`** to a USB flash drive or download it to your Raspberry Pi.
2. **Double-click** the file (choose **Execute** if prompted).
3. Click the big **`Install HTTPS Time Sync`** button *(runs automatically with passwordless `sudo` on Raspberry Pi OS, or asks for your password via `pkexec` on standard Linux)*.
4. Done! You can open **HTTPS Time Sync** anytime later from the Raspberry Pi Start Menu (**System / Preferences**) to sync manually, test endpoints, change settings, or uninstall.

*(Uses native GTK3 with automatic Tkinter fallback — pre-installed on Raspberry Pi OS 10 Buster through Bookworm/Trixie Desktop — and works directly from FAT32/exFAT USB drives without `chmod +x`.)*

### Option 2: CLI Edition (Terminal, SSH, or Raspberry Pi OS Lite)
1. Copy **`https-time-sync-cli-v2.1.3.sh`** to your Raspberry Pi or USB drive.
2. Run with no arguments for the interactive menu:
   ```bash
   bash https-time-sync-cli-v2.1.3.sh
   ```
   Or run direct commands non-interactively:
   ```bash
   sudo bash https-time-sync-cli-v2.1.3.sh install
   sudo bash https-time-sync-cli-v2.1.3.sh install --timezone Asia/Yerevan
   bash https-time-sync-cli-v2.1.3.sh status
   bash https-time-sync-cli-v2.1.3.sh check
   sudo bash https-time-sync-cli-v2.1.3.sh sync
   sudo bash https-time-sync-cli-v2.1.3.sh uninstall --purge
   ```

---

## Deploying From Source Repository

1. Clone this repository or copy the folder onto a USB flash drive.
   *(Tip: Pre-edit `etc/https-time-sync.conf` once on the USB drive—for example setting `TIMEZONE="Asia/Yerevan"`—so every Pi receives your settings automatically.)*
2. Run the installer:
   ```bash
   sudo bash install.sh
   ```
   Useful installer flags:
   - `bash install.sh --dry-run` — preview what will be installed, updated, or migrated (no `sudo` needed)
   - `sudo bash install.sh --timezone Asia/Yerevan` — override timezone during install/update
   - `sudo bash install.sh --update-config` — replace `/etc/https-time-sync.conf` with the package template (backs up existing file to `.bak`)
   - `sudo bash install.sh --with-gui` / `--no-gui` — force or skip installing the desktop GUI & Start Menu launcher
   - `sudo bash install.sh --no-sync` — install/update without running an immediate sync

*(Works on FAT32/exFAT USB drives, automatically strips Windows CRLF endings, smart-migrates older `/etc/https-time-sync.conf` files while preserving custom settings and backing up to `.bak`, clearly logs fresh installs vs. updates with version info, and cleans up legacy timer/cron versions.)*

---

## Building Versioned Release Bundles

Build self-contained single-file artifacts into `dist/v<VERSION>/` (version-separated and `.gitignore`d):

```bash
bash scripts/build.sh
```

Outputs:
```text
dist/v2.1.3/
├── HTTPS-Time-Sync-v2.1.3.desktop    # Single-file double-click GUI app
├── https-time-sync-cli-v2.1.3.sh    # Single-file all-in-one CLI manager
└── SHA256SUMS.txt                   # SHA-256 release checksums
```

---

## Useful Installed Commands

- **Check clock, NTP, boot stamp, service, and hooks (no `sudo` needed):**
  ```bash
  https-time-sync --status
  ```
- **Test HTTPS endpoints and see per-endpoint RTT/delta without changing the clock:**
  ```bash
  https-time-sync --check
  ```
- **Force an immediate sync manually:**
  ```bash
  sudo https-time-sync --force --verbose
  ```
- **Open the desktop GUI from terminal (if installed):**
  ```bash
  https-time-sync-gui
  ```
- **Check installed version:**
  ```bash
  https-time-sync --version
  ```
- **Inspect sync logs (or filter warnings/errors):**
  ```bash
  journalctl -u https-time-sync.service -n 20
  journalctl -u https-time-sync.service -p warning
  ```
- **Edit settings:**
  ```bash
  sudo nano /etc/https-time-sync.conf
  ```
  *(A full commented template is kept at `/usr/local/share/doc/https-time-sync/https-time-sync.conf.example`.)*
- **Run the automated test suite:**
  ```bash
  bash tests/test_https_time_sync.sh
  ```
- **Uninstall completely:**
  ```bash
  sudo bash uninstall.sh --purge
  ```

---

Author: Artur Frangian  
License: [MIT](LICENSE)
