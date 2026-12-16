# https-time-sync (Zero-Idle Edition)

Reusable, best-practice fallback clock synchronization for Raspberry Pi and Linux computers operating behind networks that block NTP (UDP/123) and plain HTTP (TCP/80).

## Zero-Idle Architecture

- **No periodic timer (0 idle wakeups, 0 idle SD writes):** Runs once at boot, syncs the clock, writes a RAM-only marker (`/run/https-time-sync.stamp`), and exits completely. There is no 60-second timer and no background polling once synced.
- **Silent backoff only while offline:** If the Raspberry Pi boots before internet is available on the router, the boot service sleeps quietly with exponential backoff (`5s` → `10s` → `20s` → ... → `120s`), logs offline status only once, exits cleanly on shutdown (`SIGTERM`), and terminates permanently the moment it syncs once.
- **Instant wake on link-up (NetworkManager, `dhcpcd`, `systemd-networkd`):** Includes hooks for NetworkManager (Bookworm/Trixie), classic Raspberry Pi OS `dhcpcd` (Bullseye, including static IP configs), and `networkd-dispatcher`. Hooks wake the service via `SIGUSR1` (`reload-or-restart`) without interrupting in-flight queries, and exit immediately once `/run/https-time-sync.stamp` exists.
- **Respects native NTP & avoids unnecessary steps:** Leaves `systemd-timesyncd` enabled (with a short configurable boot grace period), re-checks `NTPSynchronized=yes` before stepping, and skips stepping/RTC writes if the clock is already within `MIN_STEP_SEC` (default `2s`).
- **Two-phase TLS verification (captive-portal & MITM safe):** Always attempts verified TLS first. Only if verified TLS fails due to a stale clock (e.g., cold Raspberry Pi boot) does it bootstrap via `--insecure` and immediately require a verified TLS confirmation—rolling back the clock if an untrusted CA or captive portal is detected.
- **Monotonic-compensated median quorum & locale safety:** Queries four independent HTTPS providers (`google.com`, `deb.debian.org`, `1.1.1.1`, `apple.com`), adjusts timestamps for query latency and RTT using `/proc/uptime`, takes the median of the agreeing cluster, forces `LC_ALL=C` for non-English locales, and persists the synced time to `fake-hwclock`, hardware RTC (`/dev/rtc0`), and `/var/lib/systemd/timesync/clock`.

## Quick Deployment (Multiple Raspberry Pis via USB)

1. Unzip `https-time-sync.zip` and copy the `https-time-sync` folder onto a USB flash drive.
   *(Tip: Pre-edit `etc/https-time-sync.conf` on the USB drive once—for example setting `TIMEZONE="Asia/Yerevan"`—so every Pi receives your settings automatically without typing extra flags.)*
2. Plug the USB drive into each Raspberry Pi or Linux PC, open Terminal in that folder, and run:
   ```bash
   sudo bash install.sh
   ```
   Useful installer options:
   - `bash install.sh --dry-run` — preview what will be installed or updated (no `sudo` needed)
   - `sudo bash install.sh --timezone Asia/Yerevan` — override timezone during install/update
   - `sudo bash install.sh --update-config` — roll out an updated `etc/https-time-sync.conf` from USB (backs up existing file to `.bak`)
   - `sudo bash install.sh --no-sync` — install/update without running an immediate sync

   *(Works on FAT32/exFAT USB drives, automatically strips Windows CRLF endings, smart-migrates older `/etc/https-time-sync.conf` files while preserving your custom settings and backing up to `.bak`, clearly logs fresh installs vs. updates with version info, and removes any older timer or cron version.)*

## Useful Commands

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
- **Check installed version:**
  ```bash
  https-time-sync --version
  ```
- **Inspect sync logs (or filter warnings/errors):**
  ```bash
  journalctl -u https-time-sync.service -n 20
  journalctl -u https-time-sync.service -p warning
  ```
- **Edit settings (timezone, endpoints, quorum, TLS/IP options):**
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
