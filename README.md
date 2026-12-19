# https-time-sync

**Zero-idle fallback clock synchronization over HTTPS for Raspberry Pi and Linux.**

Fixes wrong system clocks on networks (schools, labs, offices, firewalls) that block NTP (`UDP/123`) and plain HTTP (`TCP/80`). Syncs once at boot over HTTPS (`TCP/443`), writes a RAM-only stamp, and exits completely — **zero background polling and zero idle SD card wear**.

---

## Quick Start

Download the edition you need from the **Releases** page (or copy it onto a USB flash drive). Both are **single self-contained files** that work on any Raspberry Pi or Linux architecture (`armhf`, `arm64`, `x86_64`) with no extra packages needed.

| Edition | Best For | Release File |
| :--- | :--- | :--- |
| **`.deb` Package (Recommended)** | **Ubuntu Desktop & Raspberry Pi Desktop** (double-click in `Downloads`, zero trust prompt!) | `https-time-sync_*_all.deb` |
| **Portable `.desktop` App** | Raspberry Pi OS USB drive (`pcmanfm`, no install) | `HTTPS-Time-Sync-v*.desktop` |
| **CLI Manager** | Terminal, SSH, headless Raspberry Pi OS Lite, servers (or `bash ... gui`) | `https-time-sync-cli-v*.sh` |

### Option 1: Double-Click `.deb` Installer (Zero Trust Errors on Ubuntu & Pi OS)
1. Double-click **`https-time-sync_*_all.deb`** right in `Downloads` or on a USB drive *(or run `sudo dpkg -i https-time-sync_*_all.deb`)*.
2. Click **Install** and enter your password once.
3. Open **HTTPS Time Sync** from your **Applications Menu** (trusted automatically!), switch `EN` (default) / `RU` / `HY` in the top-right corner anytime, and click **`Install HTTPS Time Sync`** to enable automatic boot sync.

### Option 2: Portable GUI App (No Install Needed)
- **On Raspberry Pi OS:** Copy **`HTTPS-Time-Sync-v*.desktop`** onto a USB drive or Downloads, double-click it *(choose **Execute** if asked)*, pick `EN`/`RU`/`HY`, and click **`Install HTTPS Time Sync`**.
- **On Ubuntu (without trusting `.desktop`):** Run `bash https-time-sync-cli-v*.sh gui` from any folder.

### Option 3: CLI Manager (Terminal / SSH / Automation)
Run interactively on a terminal with no arguments *(prints concise usage without hanging when piped/scripted)*:
```bash
bash https-time-sync-cli-v*.sh
```

Or run `git`-style subcommands directly (scriptable, English-only):
```bash
sudo bash https-time-sync-cli-v*.sh install
sudo bash https-time-sync-cli-v*.sh install --timezone Asia/Yerevan -y
bash https-time-sync-cli-v*.sh status --json
bash https-time-sync-cli-v*.sh check --json
sudo bash https-time-sync-cli-v*.sh sync -v
sudo bash https-time-sync-cli-v*.sh uninstall --purge -y
```

---

## Key Features

- **Zero-Idle Design:** No 60-second timer and no idle wakeups. Syncs once per boot, writes `/run/https-time-sync.stamp` in RAM, and exits cleanly.
- **Offline Boot Friendly:** If the Pi powers on before the router is online, it waits silently with exponential backoff (`5s` → `10s` → ... → `120s`) and wakes immediately when Ethernet/Wi-Fi connects.
- **Captive-Portal & MITM Safe:** Uses verified HTTPS first; only bootstraps from a severely stale clock when needed, then requires a verified TLS confirmation (rolling back the clock if an untrusted CA or captive portal intercepts traffic).
- **Respects Native NTP & Hardware RTCs:** Yields automatically when standard NTP works (`NTPSynchronized=yes`) and skips stepping the clock if it is already accurate within `2s`.
- **Smart Upgrades:** Re-running the installer detects existing installations, backs up `/etc/https-time-sync.conf` to `.bak`, preserves your custom settings (like timezone and endpoints), adds new options, and cleans up legacy timer/cron versions.

<details>
<summary><strong>Technical & Architecture Details</strong></summary>

- **Quorum & Accuracy:** Queries four independent HTTPS infrastructures (`google.com`, `deb.debian.org`, `1.1.1.1`, `apple.com`), compensates for query latency and RTT using `/proc/uptime`, requires provider agreement within `MAX_SKEW_SEC` (`60s`), and picks the cluster median. `1.1.1.1` also allows recovery if local DNSSEC fails due to a stale clock.
- **Two-Phase TLS Verification:** Phase 1 runs strict verified TLS (`--proto =https`). Only if verified TLS fails with a clock-plausible certificate error (`ALLOW_INSECURE_BOOTSTRAP=true`) does Phase 2 read quorum time with `--insecure`, step the clock, and immediately verify a trusted CA chain against the agreeing endpoints — restoring the previous clock if verification fails.
- **Instant Link-Up Wake:** Hooks for NetworkManager, `dhcpcd` (including static IP setups), and `networkd-dispatcher` wake the waiting service via `systemctl reload-or-restart` (`SIGUSR1`), resetting backoff without killing in-flight requests or tripping `StartLimitBurst`.
- **Offline Clock Persistence:** Persists synced time to `fake-hwclock`, hardware RTC (`/dev/rtc0`), and `/var/lib/systemd/timesync/clock` (if present), and clamps `MAX_VALID_YEAR` to `2037` on 32-bit `time_t` systems.
- **Hardened systemd Unit:** Runs with `CapabilityBoundingSet=CAP_SYS_TIME CAP_FOWNER`, `NoNewPrivileges=yes`, `ProtectSystem=yes`, `PrivateTmp=yes`, `ProtectHome=yes`, and restricted address families/namespaces.

</details>

---

## Everyday Commands & Uninstalling

Once installed, `https-time-sync` is available directly on your `PATH` (with Bash tab completion installed to `/etc/bash_completion.d/https-time-sync` and standard `git`-style subcommands + POSIX short flags; legacy `--status` / `--check` flags remain supported):

| Task | Command |
| :--- | :--- |
| Check clock, NTP, boot stamp, service & hooks | `https-time-sync status` *(add `--json` for scripts)* |
| Test HTTPS endpoints (table of RTT & delta, no changes) | `https-time-sync check` *(add `--json` for scripts)* |
| Force an immediate verbose sync | `sudo https-time-sync sync -fv` |
| Quiet scriptable dry-run check | `https-time-sync check -q` |
| Per-command help & Bash completion | `https-time-sync help status` / `https-time-sync completion bash` |
| Open the desktop GUI manager (`EN`/`RU`/`HY`) | `https-time-sync-gui` *(or `--lang ru` / `--lang hy` / Applications Menu)* |
| View installed version | `https-time-sync --version` |
| View recent logs / warnings only | `journalctl -u https-time-sync.service -n 20` *(add `-p warning`)* |
| Edit configuration | `sudo nano /etc/https-time-sync.conf` |
| Preview uninstall without changes | `bash /usr/local/share/https-time-sync/uninstall.sh -n` |
| Uninstall (keeping settings) | Open GUI → **Uninstall**, or `sudo bash /usr/local/share/https-time-sync/uninstall.sh` |
| Uninstall completely (including config) | `sudo bash /usr/local/share/https-time-sync/uninstall.sh --purge` |

*(A full commented configuration reference is always kept at `/usr/local/share/doc/https-time-sync/https-time-sync.conf.example`.)*

---

## Compatibility

| Category | Supported |
| :--- | :--- |
| **Raspberry Pi OS** | 10 (Buster), 11 (Bullseye), 12 (Bookworm), 13 (Trixie) — Desktop & Lite |
| **Other Linux** | Debian, Ubuntu, and systemd-based distributions |
| **Hardware / Arch** | Raspberry Pi Zero / 2 / 3 / 4 / 400 / 5 & Linux PCs (`armhf`, `arm64`, `x86_64`) |
| **Network Managers** | NetworkManager, `dhcpcd` (DHCP & static IP), `systemd-networkd` (`networkd-dispatcher`) |
| **USB Deployment** | FAT32 / exFAT USB drives (works without `chmod +x`, strips Windows CRLF automatically) |

---

## Quick FAQ

- **What if the Raspberry Pi is offline during installation?**  
  Installation still completes cleanly and starts the background wait service — the clock will sync automatically the moment internet connects.
- **What if standard NTP works on another network later?**  
  Native `systemd-timesyncd` stays enabled. Whenever NTP succeeds (`NTPSynchronized=yes`), `https-time-sync` exits immediately without touching the clock.
- **How do I update an already-installed Pi?**  
  Open the newer GUI `.desktop` file and click **`Update`**, or run `sudo bash https-time-sync-cli-v*.sh install`. Your existing settings are migrated and preserved automatically (with a `.bak` backup).

---

## For Lab Admins & Developers

### Deploying Directly From Source (Multi-Pi USB Rollout)
Pre-edit `etc/https-time-sync.conf` once on your USB drive (for example setting `TIMEZONE="Asia/Yerevan"`), then run on each Pi:

```bash
sudo bash install.sh
```

| Flag | Description |
| :--- | :--- |
| `--dry-run`, `-n` | Preview install, update, or config migration without modifying the system *(no `sudo` needed)* |
| `--timezone TZ` | Set system timezone during install/update (e.g. `--timezone Asia/Yerevan`) |
| `--update-config` | Replace `/etc/https-time-sync.conf` with the package template (backs up old file to `.bak`) |
| `--with-gui` / `--no-gui` | Force or skip installing the desktop GUI & Applications Menu launcher |
| `--no-sync` | Skip the immediate sync at the end of installation |

### Building Versioned Single-File Releases
All release bundles are built from the modular source tree into version-separated folders under `dist/v<VERSION>/` (gitignored):

```bash
bash scripts/build.sh
```

```text
dist/v<VERSION>/
├── https-time-sync_<VERSION>_all.deb     # Native Ubuntu/Debian/Pi .deb (zero trust prompt!)
├── HTTPS-Time-Sync-v<VERSION>.desktop    # Portable double-click GUI app
└── https-time-sync-cli-v<VERSION>.sh     # Single-file all-in-one CLI manager (+ `gui` command)
```

### Running the Offline Test Suite
```bash
bash tests/test_https_time_sync.sh
```

---

Author: Artur Frangian  
License: [MIT](LICENSE)
