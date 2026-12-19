#!/usr/bin/env python3
# Progressive-disclosure desktop GUI manager for https-time-sync.
# Supports native GTK3 (python3-gi) with automatic Tkinter (python3-tk) fallback,
# Python 3.6.9+ compatibility, and live EN (default) / RU / HY language switching.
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
APP_VERSION = "2.3.0"

DEFAULT_LANG = "en"
LANG_OPTIONS = (
    ("en", "EN", "English"),
    ("ru", "RU", "Русский"),
    ("hy", "HY", "Հայերեն"),
)
SUPPORTED_LANGS = ("en", "ru", "hy")

# Populated automatically when bundled into a single-file release by scripts/build.sh
EMBEDDED_PAYLOAD_B64 = ""

ROOT_PREFIX = os.environ.get("HTTPS_TIME_SYNC_ROOT", "")


STRINGS = {
    "en": {
        "window_title": "HTTPS Time Sync",
        "subtitle": "Automatic fallback clock sync over HTTPS for Raspberry Pi & Linux",
        "status_frame": "Current Status",
        "lbl_clock": "Clock:",
        "lbl_timezone": "Timezone:",
        "lbl_service": "Service:",
        "lbl_native_ntp": "Native NTP",
        "ntp_yes": "yes",
        "ntp_no": "no",
        "ntp_unknown": "unknown",
        "stamp_not_synced": "Not synced this boot",
        "stamp_ntp": "Synced via native NTP",
        "stamp_synced_at": "Synced at {ts}",
        "stamp_present": "Present",
        "stamp_present_raw": "Present ({raw})",
        "svc_not_installed": "Not installed",
        "svc_installed": "Installed",
        "svc_waiting": "{en}, waiting for network",
        "svc_failed": "{en}, failed",
        "svc_idle_synced": "{en}, idle (synced this boot)",
        "svc_other": "{en}, {ac}",
        "badge_not_installed": "Status: Not installed yet",
        "badge_not_installed_markup": "<b>Status:</b> Not installed yet",
        "badge_update": "Installed ({old}) — Update to v{ver} available",
        "badge_update_markup": "<b>Status:</b> Installed ({old}) — <b>Update to v{ver} available</b>",
        "badge_active": "✓ Installed & Active (v{ver})",
        "badge_active_markup": "<span foreground='#2e7d32'><b>✓ Installed &amp; Active (v{ver})</b></span>",
        "cta_install": "Install HTTPS Time Sync (v{ver})",
        "cta_update": "Update to v{ver}",
        "cta_sync": "Sync Clock Now",
        "hint_install_nopw": "Installs automatic background clock sync and adds this app to your menu.",
        "hint_install_pw": "Installs automatic background clock sync and adds this app to your menu. You will be asked for your password once.",
        "hint_update": "Upgrades safely and keeps your existing settings automatically.",
        "hint_active": "Automatic boot sync is active. Use the button above anytime to sync immediately.",
        "btn_test": "Test Connection",
        "btn_settings": "Settings",
        "btn_logs": "Logs",
        "btn_uninstall": "Uninstall",
        "btn_preview": "Preview Install",
        "btn_sync_now": "Sync Now",
        "more_options": "More options (Test connection, Preview, Uninstall)",
        "more_options_closed": "▸ More options (Test connection, Preview)",
        "more_options_open": "▾ More options",
        "details_label": "Details",
        "details_closed": "▸ Details",
        "details_open": "▾ Details",
        "busy_install": "Installing HTTPS Time Sync...",
        "busy_update": "Updating HTTPS Time Sync...",
        "busy_sync": "Syncing clock via HTTPS...",
        "busy_test": "Testing HTTPS endpoints...",
        "busy_preview": "Previewing installation...",
        "busy_logs": "Loading service logs...",
        "busy_save": "Saving settings...",
        "busy_uninstall": "Uninstalling HTTPS Time Sync...",
        "msg_timeout": "Action timed out. Please check network connectivity and try again.",
        "msg_exec_failed": "Failed to execute command: {err}",
        "msg_cancelled": "Cancelled — authentication was dismissed. No changes were made.",
        "msg_no_payload": "Installer payload is not available in this launcher.",
        "msg_preview_ok": "Preview completed (no changes were made).",
        "msg_install_ok": "All done! HTTPS Time Sync is installed and active.",
        "msg_install_err": "Install/update finished with an error. See details below.",
        "msg_no_cli": "https-time-sync script not found.",
        "msg_sync_ok": "Clock synchronized successfully.",
        "msg_sync_err": "Could not synchronize clock right now. See details below.",
        "msg_test_ok": "HTTPS endpoints responded and agreed.",
        "msg_test_err": "Could not reach HTTPS endpoints right now.",
        "msg_no_journalctl": "journalctl is not available on this system.",
        "msg_logs_ok": "Showing latest service log entries.",
        "msg_logs_empty": "(No log entries yet.)",
        "msg_logs_err": "Could not read service logs.",
        "msg_bad_tz": "Invalid timezone name: {val}",
        "msg_bad_ipv4": "Invalid FORCE_IPV4 value: {val}",
        "msg_bad_boot": "Invalid ALLOW_INSECURE_BOOTSTRAP value: {val}",
        "msg_save_ok": "Settings saved.",
        "msg_save_err": "Failed to save settings.",
        "msg_no_uninstaller": "Uninstaller script not found.",
        "msg_uninstall_ok": "HTTPS Time Sync has been uninstalled.",
        "msg_uninstall_err": "Uninstall encountered an error.",
        "dlg_settings_title": "Settings — HTTPS Time Sync",
        "dlg_tz": "Timezone:",
        "dlg_ip_mode": "IP Mode (FORCE_IPV4):",
        "dlg_bootstrap_chk": "Allow stale-clock TLS bootstrap (recommended for Raspberry Pi)",
        "dlg_cancel": "Cancel",
        "dlg_save": "Save",
        "dlg_uninstall_title": "Uninstall HTTPS Time Sync?",
        "dlg_uninstall_body": "This stops and removes the background boot service, network hooks, and app launcher.",
        "dlg_uninstall_purge": "Also remove saved settings (/etc/https-time-sync.conf)",
        "dlg_uninstall_tk_title": "Uninstall",
        "dlg_uninstall_tk_q": "Remove HTTPS Time Sync service, hooks, and launcher?",
        "dlg_purge_tk_title": "Remove Settings?",
        "dlg_purge_tk_q": "Also delete /etc/https-time-sync.conf?",
    },
    "ru": {
        "window_title": "HTTPS Time Sync — Синхронизация времени",
        "subtitle": "Автоматическая резервная синхронизация часов по HTTPS для Raspberry Pi и Linux",
        "status_frame": "Текущее состояние",
        "lbl_clock": "Часы:",
        "lbl_timezone": "Часовой пояс:",
        "lbl_service": "Служба:",
        "lbl_native_ntp": "Штатный NTP",
        "ntp_yes": "да",
        "ntp_no": "нет",
        "ntp_unknown": "неизвестно",
        "stamp_not_synced": "Не синхронизировано после загрузки",
        "stamp_ntp": "Синхронизировано через штатный NTP",
        "stamp_synced_at": "Синхронизировано в {ts}",
        "stamp_present": "Есть метка",
        "stamp_present_raw": "Есть метка ({raw})",
        "svc_not_installed": "Не установлена",
        "svc_installed": "Установлена",
        "svc_waiting": "{en}, ожидание сети",
        "svc_failed": "{en}, ошибка",
        "svc_idle_synced": "{en}, ожидание (синхронизировано)",
        "svc_other": "{en}, {ac}",
        "badge_not_installed": "Статус: Ещё не установлено",
        "badge_not_installed_markup": "<b>Статус:</b> Ещё не установлено",
        "badge_update": "Установлено ({old}) — доступно обновление v{ver}",
        "badge_update_markup": "<b>Статус:</b> Установлено ({old}) — <b>доступно обновление v{ver}</b>",
        "badge_active": "✓ Установлено и активно (v{ver})",
        "badge_active_markup": "<span foreground='#2e7d32'><b>✓ Установлено и активно (v{ver})</b></span>",
        "cta_install": "Установить HTTPS Time Sync (v{ver})",
        "cta_update": "Обновить до v{ver}",
        "cta_sync": "Синхронизировать часы сейчас",
        "hint_install_nopw": "Установит фоновую синхронизацию при загрузке и добавит значок в меню.",
        "hint_install_pw": "Установит фоновую синхронизацию при загрузке и добавит значок в меню. Потребуется пароль один раз.",
        "hint_update": "Безопасно обновит программу и автоматически сохранит ваши настройки.",
        "hint_active": "Автосинхронизация при загрузке активна. Нажмите кнопку выше для немедленной синхронизации.",
        "btn_test": "Проверить связь",
        "btn_settings": "Настройки",
        "btn_logs": "Журнал",
        "btn_uninstall": "Удалить",
        "btn_preview": "Предпросмотр",
        "btn_sync_now": "Синхронизировать",
        "more_options": "Дополнительно (Проверка связи, Предпросмотр, Удаление)",
        "more_options_closed": "▸ Дополнительно (Проверка связи, Предпросмотр)",
        "more_options_open": "▾ Дополнительно",
        "details_label": "Подробности",
        "details_closed": "▸ Подробности",
        "details_open": "▾ Подробности",
        "busy_install": "Установка HTTPS Time Sync...",
        "busy_update": "Обновление HTTPS Time Sync...",
        "busy_sync": "Синхронизация часов по HTTPS...",
        "busy_test": "Проверка серверов HTTPS...",
        "busy_preview": "Предпросмотр установки...",
        "busy_logs": "Загрузка журнала службы...",
        "busy_save": "Сохранение настроек...",
        "busy_uninstall": "Удаление HTTPS Time Sync...",
        "msg_timeout": "Время ожидания истекло. Проверьте подключение к сети и повторите попытку.",
        "msg_exec_failed": "Не удалось выполнить команду: {err}",
        "msg_cancelled": "Отменено — ввод пароля закрыт. Изменения не внесены.",
        "msg_no_payload": "В этом запуске нет встроенного установщика.",
        "msg_preview_ok": "Предпросмотр завершён (изменения не вносились).",
        "msg_install_ok": "Готово! HTTPS Time Sync установлен и активен.",
        "msg_install_err": "Установка или обновление завершились с ошибкой. См. подробности ниже.",
        "msg_no_cli": "Скрипт https-time-sync не найден.",
        "msg_sync_ok": "Часы успешно синхронизированы.",
        "msg_sync_err": "Сейчас не удалось синхронизировать часы. См. подробности ниже.",
        "msg_test_ok": "Серверы HTTPS ответили и согласовали время.",
        "msg_test_err": "Сейчас не удалось связаться с серверами HTTPS.",
        "msg_no_journalctl": "Утилита journalctl недоступна в этой системе.",
        "msg_logs_ok": "Показаны последние записи журнала службы.",
        "msg_logs_empty": "(Записей в журнале пока нет.)",
        "msg_logs_err": "Не удалось прочитать журнал службы.",
        "msg_bad_tz": "Некорректный часовой пояс: {val}",
        "msg_bad_ipv4": "Некорректное значение FORCE_IPV4: {val}",
        "msg_bad_boot": "Некорректное значение ALLOW_INSECURE_BOOTSTRAP: {val}",
        "msg_save_ok": "Настройки сохранены.",
        "msg_save_err": "Не удалось сохранить настройки.",
        "msg_no_uninstaller": "Скрипт удаления не найден.",
        "msg_uninstall_ok": "HTTPS Time Sync удалён.",
        "msg_uninstall_err": "При удалении произошла ошибка.",
        "dlg_settings_title": "Настройки — HTTPS Time Sync",
        "dlg_tz": "Часовой пояс:",
        "dlg_ip_mode": "Режим IP (FORCE_IPV4):",
        "dlg_bootstrap_chk": "Разрешить первичный TLS-запуск при сбитых часах (рекомендуется для Raspberry Pi)",
        "dlg_cancel": "Отмена",
        "dlg_save": "Сохранить",
        "dlg_uninstall_title": "Удалить HTTPS Time Sync?",
        "dlg_uninstall_body": "Будут остановлены и удалены служба загрузки, сетевые хуки и ярлык в меню.",
        "dlg_uninstall_purge": "Также удалить сохранённые настройки (/etc/https-time-sync.conf)",
        "dlg_uninstall_tk_title": "Удаление",
        "dlg_uninstall_tk_q": "Удалить службу HTTPS Time Sync, сетевые хуки и ярлык?",
        "dlg_purge_tk_title": "Удалить настройки?",
        "dlg_purge_tk_q": "Также удалить файл /etc/https-time-sync.conf?",
    },
    "hy": {
        "window_title": "HTTPS Time Sync — Ժամանակի համաժամեցում",
        "subtitle": "Ժամացույցի ավտոմատ պահուստային համաժամեցում HTTPS-ով Raspberry Pi-ի և Linux-ի համար",
        "status_frame": "Ընթացիկ վիճակ",
        "lbl_clock": "Ժամացույց․",
        "lbl_timezone": "Ժամային գոտի․",
        "lbl_service": "Ծառայություն․",
        "lbl_native_ntp": "Հիմնական NTP",
        "ntp_yes": "այո",
        "ntp_no": "ոչ",
        "ntp_unknown": "անհայտ",
        "stamp_not_synced": "Այս միացմանը չի համաժամեցվել",
        "stamp_ntp": "Համաժամեցվել է հիմնական NTP-ով",
        "stamp_synced_at": "Համաժամեցվել է՝ {ts}",
        "stamp_present": "Առկա է",
        "stamp_present_raw": "Առկա է ({raw})",
        "svc_not_installed": "Տեղադրված չէ",
        "svc_installed": "Տեղադրված է",
        "svc_waiting": "{en}, սպասում է ցանցին",
        "svc_failed": "{en}, սխալ",
        "svc_idle_synced": "{en}, սպասման ռեժիմ (համաժամեցված է)",
        "svc_other": "{en}, {ac}",
        "badge_not_installed": "Կարգավիճակ․ Դեռ տեղադրված չէ",
        "badge_not_installed_markup": "<b>Կարգավիճակ․</b> Դեռ տեղադրված չէ",
        "badge_update": "Տեղադրված է ({old}) — հասանելի է v{ver} թարմացում",
        "badge_update_markup": "<b>Կարգավիճակ․</b> Տեղադրված է ({old}) — <b>հասանելի է v{ver} թարմացում</b>",
        "badge_active": "✓ Տեղադրված է և ակտիվ (v{ver})",
        "badge_active_markup": "<span foreground='#2e7d32'><b>✓ Տեղադրված է և ակտիվ (v{ver})</b></span>",
        "cta_install": "Տեղադրել HTTPS Time Sync (v{ver})",
        "cta_update": "Թարմացնել մինչև v{ver}",
        "cta_sync": "Համաժամեցնել ժամը հիմա",
        "hint_install_nopw": "Կտեղադրի միացման ժամանակ ավտոմատ համաժամեցում և կավելացնի ծրագիրը մենյուում։",
        "hint_install_pw": "Կտեղադրի ավտոմատ համաժամեցում և կավելացնի մենյուում։ Մեկ անգամ կպահանջվի գաղտնաբառ։",
        "hint_update": "Անվտանգ կթարմացնի ծրագիրը և ավտոմատ կպահպանի ձեր կարգավորումները։",
        "hint_active": "Ավտոմատ համաժամեցումն ակտիվ է։ Սեղմեք վերևի կոճակը՝ անմիջապես համաժամեցնելու համար։",
        "btn_test": "Ստուգել կապը",
        "btn_settings": "Կարգավորումներ",
        "btn_logs": "Մատյան",
        "btn_uninstall": "Հեռացնել",
        "btn_preview": "Նախադիտում",
        "btn_sync_now": "Համաժամեցնել",
        "more_options": "Լրացուցիչ (Կապի ստուգում, Նախադիտում, Հեռացում)",
        "more_options_closed": "▸ Լրացուցիչ (Կապի ստուգում, Նախադիտում)",
        "more_options_open": "▾ Լրացուցիչ",
        "details_label": "Մանրամասներ",
        "details_closed": "▸ Մանրամասներ",
        "details_open": "▾ Մանրամասներ",
        "busy_install": "Տեղադրվում է HTTPS Time Sync-ը...",
        "busy_update": "Թարմացվում է HTTPS Time Sync-ը...",
        "busy_sync": "Ժամացույցի համաժամեցում HTTPS-ով...",
        "busy_test": "Ստուգվում են HTTPS սերվերները...",
        "busy_preview": "Տեղադրման նախադիտում...",
        "busy_logs": "Բեռնվում է ծառայության մատյանը...",
        "busy_save": "Պահպանվում են կարգավորումները...",
        "busy_uninstall": "Հեռացվում է HTTPS Time Sync-ը...",
        "msg_timeout": "Սպասման ժամանակը լրացավ։ Ստուգեք ցանցի կապը և կրկին փորձեք։",
        "msg_exec_failed": "Չհաջողվեց կատարել հրամանը․ {err}",
        "msg_cancelled": "Չեղարկվեց — գաղտնաբառի հարցումը փակվեց։ Փոփոխություններ չեն կատարվել։",
        "msg_no_payload": "Տեղադրման փաթեթն այս գործարկիչում հասանելի չէ։",
        "msg_preview_ok": "Նախադիտումն ավարտվեց (փոփոխություններ չեն կատարվել)։",
        "msg_install_ok": "Պատրաստ է։ HTTPS Time Sync-ը տեղադրված է և ակտիվ։",
        "msg_install_err": "Տեղադրումը կամ թարմացումը ավարտվեց սխալով։ Տեսեք մանրամասները ստորև։",
        "msg_no_cli": "https-time-sync սկրիպտը չի գտնվել։",
        "msg_sync_ok": "Ժամացույցը հաջողությամբ համաժամեցվեց։",
        "msg_sync_err": "Այս պահին չհաջողվեց համաժամեցնել ժամացույցը։ Տեսեք մանրամասները ստորև։",
        "msg_test_ok": "HTTPS սերվերները պատասխանեցին և համաձայնեցին։",
        "msg_test_err": "Այս պահին չհաջողվեց միանալ HTTPS սերվերներին։",
        "msg_no_journalctl": "Այս համակարգում journalctl-ը հասանելի չէ։",
        "msg_logs_ok": "Ցուցադրվում են ծառայության մատյանի վերջին գրառումները։",
        "msg_logs_empty": "(Մատյանում դեռ գրառումներ չկան։)",
        "msg_logs_err": "Չհաջողվեց կարդալ ծառայության մատյանը։",
        "msg_bad_tz": "Անվավեր ժամային գոտի․ {val}",
        "msg_bad_ipv4": "FORCE_IPV4-ի անվավեր արժեք․ {val}",
        "msg_bad_boot": "ALLOW_INSECURE_BOOTSTRAP-ի անվավեր արժեք․ {val}",
        "msg_save_ok": "Կարգավորումները պահպանվեցին։",
        "msg_save_err": "Չհաջողվեց պահպանել կարգավորումները։",
        "msg_no_uninstaller": "Հեռացման սկրիպտը չի գտնվել։",
        "msg_uninstall_ok": "HTTPS Time Sync-ը հեռացվեց։",
        "msg_uninstall_err": "Հեռացման ընթացքում առաջացավ սխալ։",
        "dlg_settings_title": "Կարգավորումներ — HTTPS Time Sync",
        "dlg_tz": "Ժամային գոտի․",
        "dlg_ip_mode": "IP ռեժիմ (FORCE_IPV4)․",
        "dlg_bootstrap_chk": "Թույլատրել սկզբնական TLS մեկնարկ սխալ ժամի դեպքում (խորհուրդ է տրվում Raspberry Pi-ի համար)",
        "dlg_cancel": "Չեղարկել",
        "dlg_save": "Պահպանել",
        "dlg_uninstall_title": "Հեռացնե՞լ HTTPS Time Sync-ը",
        "dlg_uninstall_body": "Սա կկանգնեցնի և կհեռացնի միացման ծառայությունը, ցանցային հուկերը և մենյուի պիտակը։",
        "dlg_uninstall_purge": "Նաև հեռացնել պահպանված կարգավորումները (/etc/https-time-sync.conf)",
        "dlg_uninstall_tk_title": "Հեռացում",
        "dlg_uninstall_tk_q": "Հեռացնե՞լ HTTPS Time Sync ծառայությունը, հուկերը և մենյուի պիտակը։",
        "dlg_purge_tk_title": "Հեռացնե՞լ կարգավորումները",
        "dlg_purge_tk_q": "Նաև ջնջե՞լ /etc/https-time-sync.conf ֆայլը։",
    },
}


def tr(lang, key, **kwargs):
    """Translate key for lang, falling back to English cleanly."""
    table = STRINGS.get(lang) or STRINGS[DEFAULT_LANG]
    template = table.get(key, STRINGS[DEFAULT_LANG].get(key, key))
    if kwargs:
        try:
            return template.format(**kwargs)
        except (KeyError, ValueError):
            return template
    return template


def _lang_config_path():
    cfg_home = os.environ.get("XDG_CONFIG_HOME") or os.path.join(
        os.path.expanduser("~"), ".config"
    )
    return os.path.join(cfg_home, "https-time-sync", "ui-lang")


def load_saved_lang():
    """Return persisted UI language or English by default."""
    try:
        path = _lang_config_path()
        if os.path.isfile(path):
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                val = fh.read().strip().lower()
            if val in SUPPORTED_LANGS:
                return val
    except OSError:
        pass
    return DEFAULT_LANG


def save_lang(lang):
    """Persist user-selected UI language."""
    if lang not in SUPPORTED_LANGS:
        return
    try:
        path = _lang_config_path()
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(lang + "\n")
    except OSError:
        pass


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
            universal_newlines=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, (proc.stdout or "").strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, str(exc)


def localize_ntp(ntp_val, lang):
    low = (ntp_val or "unknown").lower()
    if low == "yes":
        return tr(lang, "ntp_yes")
    if low == "no":
        return tr(lang, "ntp_no")
    return tr(lang, "ntp_unknown")


def localize_stamp(state, lang):
    kind = state.get("stamp_kind", "none")
    if kind == "none":
        return tr(lang, "stamp_not_synced")
    if kind == "ntp":
        return tr(lang, "stamp_ntp")
    if kind == "epoch":
        return tr(lang, "stamp_synced_at", ts=state.get("stamp_ts", ""))
    if kind == "raw":
        return tr(lang, "stamp_present_raw", raw=state.get("stamp_raw", ""))
    if kind == "present":
        return tr(lang, "stamp_present")
    return state.get("stamp_text", "")


def localize_service(state, lang):
    kind = state.get("service_kind", "not_installed")
    en = state.get("service_enabled", "installed")
    ac = state.get("service_active", "inactive")
    if kind == "not_installed":
        return tr(lang, "svc_not_installed")
    if kind == "installed":
        return tr(lang, "svc_installed")
    if kind == "waiting":
        return tr(lang, "svc_waiting", en=en)
    if kind == "failed":
        return tr(lang, "svc_failed", en=en)
    if kind == "idle_synced":
        return tr(lang, "svc_idle_synced", en=en)
    if kind == "other":
        return tr(lang, "svc_other", en=en, ac=ac)
    return state.get("service_state", "")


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
            # Running from source checkout (gui/https-time-sync-gui.py) or .deb package (/usr/share/https-time-sync)
            here = os.path.dirname(os.path.abspath(__file__))
            repo_candidate = os.path.dirname(here)
            deb_candidate = pjoin("/usr/share/https-time-sync")
            if os.path.isfile(os.path.join(repo_candidate, "install.sh")) and os.path.isfile(
                os.path.join(repo_candidate, "bin", "https-time-sync")
            ):
                self.payload_dir = repo_candidate
                self.has_installer = True
            elif os.path.isfile(os.path.join(deb_candidate, "install.sh")) and os.path.isfile(
                os.path.join(deb_candidate, "bin", "https-time-sync")
            ):
                self.payload_dir = deb_candidate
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
                raise ValueError("Unsafe path in embedded payload: %s" % member.name)
        if hasattr(tarfile, "data_filter"):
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
        for cand in (pjoin("/usr/local/bin/https-time-sync"), pjoin("/usr/bin/https-time-sync")):
            if os.path.isfile(cand):
                return cand
        return self.script_path(os.path.join("bin", "https-time-sync"))

    def active_uninstall_script(self):
        bundled = self.script_path("uninstall.sh")
        if bundled:
            return bundled
        for cand in (
            pjoin("/usr/local/share/https-time-sync/uninstall.sh"),
            pjoin("/usr/share/https-time-sync/uninstall.sh"),
        ):
            if os.path.isfile(cand):
                return cand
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
        stamp_kind = "none"
        stamp_ts = ""
        stamp_raw = ""
        stamp_present = False
        if os.path.isfile(stamp_path):
            stamp_present = True
            try:
                with open(stamp_path, "r", encoding="utf-8", errors="replace") as fh:
                    raw = fh.read().strip()
                stamp_raw = raw
                if raw == "ntp":
                    stamp_text = "Synced via native NTP"
                    stamp_kind = "ntp"
                elif raw.isdigit():
                    dt_local = datetime.fromtimestamp(int(raw)).astimezone()
                    stamp_ts = dt_local.strftime("%Y-%m-%d %H:%M:%S %Z")
                    stamp_text = "Synced at %s" % stamp_ts
                    stamp_kind = "epoch"
                else:
                    stamp_text = "Present (%s)" % raw
                    stamp_kind = "raw"
            except OSError:
                stamp_text = "Present"
                stamp_kind = "present"

        # Service state
        service_state = "Not installed"
        service_kind = "not_installed"
        service_enabled = ""
        service_active = ""
        if installed:
            if shutil.which("systemctl"):
                _, en = _run_capture(["systemctl", "is-enabled", "https-time-sync.service"], 5)
                _, ac = _run_capture(["systemctl", "is-active", "https-time-sync.service"], 5)
                en = en if en else "installed"
                service_enabled = en
                service_active = ac or "inactive"
                if ac in ("active", "activating"):
                    service_state = "%s, waiting for network" % en
                    service_kind = "waiting"
                elif ac == "failed":
                    service_state = "%s, failed" % en
                    service_kind = "failed"
                elif stamp_present:
                    service_state = "%s, idle (synced this boot)" % en
                    service_kind = "idle_synced"
                else:
                    service_state = "%s, %s" % (en, service_active)
                    service_kind = "other"
            else:
                service_state = "Installed"
                service_kind = "installed"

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
            "stamp_kind": stamp_kind,
            "stamp_ts": stamp_ts,
            "stamp_raw": stamp_raw,
            "service_state": service_state,
            "service_kind": service_kind,
            "service_enabled": service_enabled,
            "service_active": service_active,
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

    def _run_action(self, cmd, privileged=False, timeout=180, lang=DEFAULT_LANG):
        full_cmd = self._wrap_privileged(cmd) if privileged else cmd
        used_pkexec = bool(full_cmd and full_cmd[0] == "pkexec")
        env = os.environ.copy()
        env["NO_COLOR"] = "1"
        try:
            proc = subprocess.run(
                full_cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                universal_newlines=True,
                timeout=timeout,
                env=env,
                check=False,
            )
        except subprocess.TimeoutExpired:
            return False, tr(lang, "msg_timeout"), ""
        except OSError as exc:
            return False, tr(lang, "msg_exec_failed", err=str(exc)), ""

        output = (proc.stdout or "").strip()
        if used_pkexec and proc.returncode in (126, 127):
            return False, tr(lang, "msg_cancelled"), output

        return proc.returncode == 0, "", output

    def install_or_update(self, timezone_override="", update_config=False, dry_run=False, lang=DEFAULT_LANG):
        script = self.payload.script_path("install.sh")
        if not script:
            return False, tr(lang, "msg_no_payload"), ""
        cmd = ["bash", script, "--with-gui"]
        if timezone_override:
            cmd += ["--timezone", timezone_override]
        if update_config:
            cmd.append("--update-config")
        if dry_run:
            cmd.append("--dry-run")
        ok, err, out = self._run_action(cmd, privileged=not dry_run, timeout=180, lang=lang)
        if ok:
            if dry_run:
                return True, tr(lang, "msg_preview_ok"), out
            return True, tr(lang, "msg_install_ok"), out
        return False, err or tr(lang, "msg_install_err"), out

    def sync_now(self, lang=DEFAULT_LANG):
        cli_bin = self.payload.active_cli_bin()
        if not cli_bin:
            return False, tr(lang, "msg_no_cli"), ""
        ok, err, out = self._run_action(["bash", cli_bin, "--force", "--verbose"], privileged=True, timeout=60, lang=lang)
        if ok:
            return True, tr(lang, "msg_sync_ok"), out
        return False, err or tr(lang, "msg_sync_err"), out

    def test_endpoints(self, lang=DEFAULT_LANG):
        cli_bin = self.payload.active_cli_bin()
        if not cli_bin:
            return False, tr(lang, "msg_no_cli"), ""
        ok, err, out = self._run_action(["bash", cli_bin, "--check"], privileged=False, timeout=60, lang=lang)
        if ok:
            return True, tr(lang, "msg_test_ok"), out
        return False, err or tr(lang, "msg_test_err"), out

    def get_logs(self, lang=DEFAULT_LANG):
        if not shutil.which("journalctl"):
            return False, tr(lang, "msg_no_journalctl"), ""
        ok, err, out = self._run_action(
            ["journalctl", "-u", "https-time-sync.service", "-n", "40", "--no-pager"],
            privileged=False,
            timeout=15,
            lang=lang,
        )
        if ok:
            return True, tr(lang, "msg_logs_ok"), out or tr(lang, "msg_logs_empty")
        return False, err or tr(lang, "msg_logs_err"), out

    def apply_settings(self, timezone_val="", force_ipv4="auto", allow_bootstrap="true", lang=DEFAULT_LANG):
        if timezone_val and not re.match(r"^[A-Za-z0-9_/+.-]+$", timezone_val):
            return False, tr(lang, "msg_bad_tz", val=timezone_val), ""
        if force_ipv4 not in ("auto", "true", "false"):
            return False, tr(lang, "msg_bad_ipv4", val=force_ipv4), ""
        if allow_bootstrap not in ("true", "false"):
            return False, tr(lang, "msg_bad_boot", val=allow_bootstrap), ""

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
                        new_lines.append('TIMEZONE="%s"' % timezone_val)
                        seen_tz = True
                    elif stripped.startswith("FORCE_IPV4="):
                        new_lines.append('FORCE_IPV4="%s"' % force_ipv4)
                        seen_ip = True
                    elif stripped.startswith("ALLOW_INSECURE_BOOTSTRAP="):
                        new_lines.append("ALLOW_INSECURE_BOOTSTRAP=%s" % allow_bootstrap)
                        seen_bt = True
                    else:
                        new_lines.append(line)
                if timezone_val and not seen_tz:
                    new_lines.append('TIMEZONE="%s"' % timezone_val)
                if not seen_ip:
                    new_lines.append('FORCE_IPV4="%s"' % force_ipv4)
                if not seen_bt:
                    new_lines.append("ALLOW_INSECURE_BOOTSTRAP=%s" % allow_bootstrap)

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
                lang=lang,
            )
        finally:
            if tmp_cfg and os.path.exists(tmp_cfg):
                try:
                    os.unlink(tmp_cfg)
                except OSError:
                    pass

        if ok:
            return True, tr(lang, "msg_save_ok"), out
        return False, err or tr(lang, "msg_save_err"), out

    def uninstall(self, purge=False, lang=DEFAULT_LANG):
        script = self.payload.active_uninstall_script()
        if not script:
            return False, tr(lang, "msg_no_uninstaller"), ""
        cmd = ["bash", script]
        if purge:
            cmd.append("--purge")
        ok, err, out = self._run_action(cmd, privileged=True, timeout=60, lang=lang)
        if ok:
            return True, tr(lang, "msg_uninstall_ok"), out
        return False, err or tr(lang, "msg_uninstall_err"), out


# ---------------------------------------------------------------------------
# GTK3 Frontend (Native Raspberry Pi OS / Linux Desktop)
# ---------------------------------------------------------------------------
def run_gtk_ui(controller, initial_lang=DEFAULT_LANG):
    import gi

    gi.require_version("Gtk", "3.0")
    from gi.repository import GLib, Gtk

    class MainWindow(Gtk.Window):
        def __init__(self):
            self.lang = initial_lang if initial_lang in SUPPORTED_LANGS else DEFAULT_LANG
            super().__init__(title=tr(self.lang, "window_title"))
            self.set_default_size(600, 440)
            self.set_border_width(16)
            self.set_position(Gtk.WindowPosition.CENTER)
            self.set_icon_name("preferences-system-time")
            self.busy = False
            self.state = {}
            self._switching_lang = False

            root_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
            self.add(root_box)

            # Header
            header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
            icon = Gtk.Image.new_from_icon_name("preferences-system-time", Gtk.IconSize.DIALOG)
            header.pack_start(icon, False, False, 0)

            title_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
            self.title_lbl = Gtk.Label()
            self.title_lbl.set_halign(Gtk.Align.START)
            self.title_lbl.set_markup("<b><big>%s</big></b>" % GLib.markup_escape_text(APP_NAME))
            self.subtitle_lbl = Gtk.Label()
            self.subtitle_lbl.set_halign(Gtk.Align.START)
            self.subtitle_lbl.set_line_wrap(True)
            self.subtitle_lbl.get_style_context().add_class("dim-label")
            title_box.pack_start(self.title_lbl, False, False, 0)
            title_box.pack_start(self.subtitle_lbl, False, False, 0)
            header.pack_start(title_box, True, True, 0)

            right_hdr = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
            right_hdr.set_halign(Gtk.Align.END)
            right_hdr.set_valign(Gtk.Align.START)

            # One-click EN | RU | HY switcher
            lang_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
            lang_box.get_style_context().add_class("linked")
            self.lang_buttons = {}
            for code, short_lbl, full_name in LANG_OPTIONS:
                btn = Gtk.ToggleButton(label=short_lbl)
                btn.set_tooltip_text(full_name)
                btn.set_active(code == self.lang)
                btn.connect("toggled", self.on_lang_toggled, code)
                lang_box.pack_start(btn, False, False, 0)
                self.lang_buttons[code] = btn
            right_hdr.pack_start(lang_box, False, False, 0)

            self.ver_lbl = Gtk.Label()
            self.ver_lbl.set_halign(Gtk.Align.END)
            right_hdr.pack_start(self.ver_lbl, False, False, 0)
            header.pack_end(right_hdr, False, False, 0)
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

            self.lbl_clock = Gtk.Label()
            self.lbl_clock.set_halign(Gtk.Align.START)
            self.lbl_tz = Gtk.Label()
            self.lbl_tz.set_halign(Gtk.Align.START)
            self.lbl_svc = Gtk.Label()
            self.lbl_svc.set_halign(Gtk.Align.START)

            self.clock_val = Gtk.Label()
            self.clock_val.set_halign(Gtk.Align.START)
            self.tz_val = Gtk.Label()
            self.tz_val.set_halign(Gtk.Align.START)
            self.svc_val = Gtk.Label()
            self.svc_val.set_halign(Gtk.Align.START)

            for row, (key_lbl, widget) in enumerate(
                [
                    (self.lbl_clock, self.clock_val),
                    (self.lbl_tz, self.tz_val),
                    (self.lbl_svc, self.svc_val),
                ],
                start=1,
            ):
                status_grid.attach(key_lbl, 0, row, 1, 1)
                status_grid.attach(widget, 1, row, 1, 1)

            root_box.pack_start(status_frame, False, False, 0)

            # Primary Call-to-Action (progressive disclosure!)
            self.primary_btn = Gtk.Button(label=APP_NAME)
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

            # Secondary tools (visible directly when installed & up to date)
            self.tools_bar = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            self.btn_test = Gtk.Button()
            self.btn_settings = Gtk.Button()
            self.btn_logs = Gtk.Button()
            self.btn_uninstall = Gtk.Button()
            self.btn_uninstall.get_style_context().add_class("destructive-action")

            self.btn_test.connect(
                "clicked",
                lambda *_: self.run_task(
                    tr(self.lang, "busy_test"),
                    lambda: controller.test_endpoints(lang=self.lang),
                    expand_log=True,
                ),
            )
            self.btn_settings.connect("clicked", self.on_settings_clicked)
            self.btn_logs.connect(
                "clicked",
                lambda *_: self.run_task(
                    tr(self.lang, "busy_logs"),
                    lambda: controller.get_logs(lang=self.lang),
                    expand_log=True,
                ),
            )
            self.btn_uninstall.connect("clicked", self.on_uninstall_clicked)

            for b in (self.btn_test, self.btn_settings, self.btn_logs, self.btn_uninstall):
                self.tools_bar.pack_start(b, True, True, 0)
            root_box.pack_start(self.tools_bar, False, False, 0)

            # Collapsible "More options" expander for first-time / update states
            self.more_expander = Gtk.Expander()
            more_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            more_box.set_margin_top(6)
            self.btn_more_test = Gtk.Button()
            self.btn_more_preview = Gtk.Button()
            self.btn_more_sync = Gtk.Button()
            self.btn_more_uninstall = Gtk.Button()

            self.btn_more_test.connect(
                "clicked",
                lambda *_: self.run_task(
                    tr(self.lang, "busy_test"),
                    lambda: controller.test_endpoints(lang=self.lang),
                    expand_log=True,
                ),
            )
            self.btn_more_preview.connect(
                "clicked",
                lambda *_: self.run_task(
                    tr(self.lang, "busy_preview"),
                    lambda: controller.install_or_update(dry_run=True, lang=self.lang),
                    expand_log=True,
                ),
            )
            self.btn_more_sync.connect(
                "clicked",
                lambda *_: self.run_task(
                    tr(self.lang, "busy_sync"),
                    lambda: controller.sync_now(lang=self.lang),
                    expand_log=True,
                ),
            )
            self.btn_more_uninstall.connect("clicked", self.on_uninstall_clicked)

            for b in (self.btn_more_test, self.btn_more_preview, self.btn_more_sync, self.btn_more_uninstall):
                more_box.pack_start(b, True, True, 0)
            self.more_expander.add(more_box)
            root_box.pack_start(self.more_expander, False, False, 0)

            # Collapsible output log
            self.log_expander = Gtk.Expander()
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
            self.apply_language_static()
            self.refresh_state()
            GLib.timeout_add_seconds(5, self._periodic_clock_tick)

        def on_lang_toggled(self, button, code):
            if self._switching_lang:
                return
            if not button.get_active():
                if code == self.lang:
                    self._switching_lang = True
                    button.set_active(True)
                    self._switching_lang = False
                return
            self._switching_lang = True
            self.lang = code
            save_lang(code)
            for other_code, other_btn in self.lang_buttons.items():
                other_btn.set_active(other_code == code)
            self._switching_lang = False
            self.apply_language_static()
            self.render_state()

        def apply_language_static(self):
            self.set_title(tr(self.lang, "window_title"))
            self.subtitle_lbl.set_text(tr(self.lang, "subtitle"))
            self.lbl_clock.set_markup("<b>%s</b>" % GLib.markup_escape_text(tr(self.lang, "lbl_clock")))
            self.lbl_tz.set_markup("<b>%s</b>" % GLib.markup_escape_text(tr(self.lang, "lbl_timezone")))
            self.lbl_svc.set_markup("<b>%s</b>" % GLib.markup_escape_text(tr(self.lang, "lbl_service")))
            self.btn_test.set_label(tr(self.lang, "btn_test"))
            self.btn_settings.set_label(tr(self.lang, "btn_settings"))
            self.btn_logs.set_label(tr(self.lang, "btn_logs"))
            self.btn_uninstall.set_label(tr(self.lang, "btn_uninstall"))
            self.more_expander.set_label(tr(self.lang, "more_options"))
            self.btn_more_test.set_label(tr(self.lang, "btn_test"))
            self.btn_more_preview.set_label(tr(self.lang, "btn_preview"))
            self.btn_more_sync.set_label(tr(self.lang, "btn_sync_now"))
            self.btn_more_uninstall.set_label(tr(self.lang, "btn_uninstall"))
            self.log_expander.set_label(tr(self.lang, "details_label"))

        def _periodic_clock_tick(self):
            if not self.busy and self.state:
                now_local = datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
                stamp = localize_stamp(self.state, self.lang)
                self.clock_val.set_text("%s  (%s)" % (now_local, stamp) if stamp else now_local)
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
            self.render_state()

        def render_state(self):
            st = self.state
            if not st:
                return
            mode = st["mode"]

            self.ver_lbl.set_markup("<small>v%s</small>" % GLib.markup_escape_text(st["bundled_version"]))
            self.clock_val.set_text("%s  (%s)" % (st["local_time"], localize_stamp(st, self.lang)))
            self.tz_val.set_text(
                "%s   |   %s: %s"
                % (st["timezone"], tr(self.lang, "lbl_native_ntp"), localize_ntp(st["ntp_synced"], self.lang))
            )
            self.svc_val.set_text(localize_service(st, self.lang))

            if mode == "not_installed":
                self.status_badge.set_markup(tr(self.lang, "badge_not_installed_markup"))
                self.primary_btn.set_label(tr(self.lang, "cta_install", ver=st["bundled_version"]))
                if st.get("passwordless_sudo"):
                    self.primary_hint.set_text(tr(self.lang, "hint_install_nopw"))
                else:
                    self.primary_hint.set_text(tr(self.lang, "hint_install_pw"))
                self.tools_bar.hide()
                self.more_expander.show()
                self.btn_more_uninstall.hide()
                self.btn_more_preview.show()
            elif mode == "update_available":
                old_v = GLib.markup_escape_text(st["installed_version"])
                new_v = GLib.markup_escape_text(st["bundled_version"])
                self.status_badge.set_markup(
                    tr(self.lang, "badge_update_markup", old=old_v, ver=new_v)
                )
                self.primary_btn.set_label(tr(self.lang, "cta_update", ver=st["bundled_version"]))
                self.primary_hint.set_text(tr(self.lang, "hint_update"))
                self.tools_bar.hide()
                self.more_expander.show()
                self.btn_more_uninstall.show()
                self.btn_more_preview.show()
            else:
                ver_safe = GLib.markup_escape_text(st["installed_version"])
                self.status_badge.set_markup(tr(self.lang, "badge_active_markup", ver=ver_safe))
                self.primary_btn.set_label(tr(self.lang, "cta_sync"))
                self.primary_hint.set_text(tr(self.lang, "hint_active"))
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
            self.feedback_lbl.set_markup(
                "<span foreground='%s'><b>%s%s</b></span>" % (color, prefix, safe_summary)
            )
            self.set_log(output, expand=(expand_log or not ok))
            self.refresh_state()
            return False

        def on_primary_clicked(self, *_):
            mode = self.state.get("mode", "not_installed")
            if mode == "not_installed":
                self.run_task(
                    tr(self.lang, "busy_install"),
                    lambda: controller.install_or_update(lang=self.lang),
                )
            elif mode == "update_available":
                self.run_task(
                    tr(self.lang, "busy_update"),
                    lambda: controller.install_or_update(lang=self.lang),
                )
            else:
                self.run_task(
                    tr(self.lang, "busy_sync"),
                    lambda: controller.sync_now(lang=self.lang),
                )

        def on_settings_clicked(self, *_):
            dialog = Gtk.Dialog(
                title=tr(self.lang, "dlg_settings_title"), transient_for=self, flags=0
            )
            dialog.add_buttons(
                tr(self.lang, "dlg_cancel"),
                Gtk.ResponseType.CANCEL,
                tr(self.lang, "dlg_save"),
                Gtk.ResponseType.OK,
            )
            dialog.set_default_size(440, -1)
            box = dialog.get_content_area()
            box.set_border_width(12)
            box.set_spacing(10)

            grid = Gtk.Grid(column_spacing=10, row_spacing=8)
            box.add(grid)

            # Timezone selector
            tz_lbl = Gtk.Label(label=tr(self.lang, "dlg_tz"))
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
            ip_lbl = Gtk.Label(label=tr(self.lang, "dlg_ip_mode"))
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
            boot_chk = Gtk.CheckButton(label=tr(self.lang, "dlg_bootstrap_chk"))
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
                    tr(self.lang, "busy_save"),
                    lambda: controller.apply_settings(
                        new_tz.strip(), new_ip, new_boot, lang=self.lang
                    ),
                )

        def on_uninstall_clicked(self, *_):
            dialog = Gtk.MessageDialog(
                transient_for=self,
                flags=0,
                message_type=Gtk.MessageType.WARNING,
                buttons=Gtk.ButtonsType.OK_CANCEL,
                text=tr(self.lang, "dlg_uninstall_title"),
            )
            dialog.format_secondary_text(tr(self.lang, "dlg_uninstall_body"))
            purge_chk = Gtk.CheckButton(label=tr(self.lang, "dlg_uninstall_purge"))
            dialog.get_content_area().pack_start(purge_chk, False, False, 6)
            purge_chk.show()

            resp = dialog.run()
            purge = purge_chk.get_active()
            dialog.destroy()

            if resp == Gtk.ResponseType.OK:
                self.run_task(
                    tr(self.lang, "busy_uninstall"),
                    lambda: controller.uninstall(purge=purge, lang=self.lang),
                )

    win = MainWindow()
    win.show_all()
    win.refresh_state()
    Gtk.main()


# ---------------------------------------------------------------------------
# Tkinter Fallback Frontend (when python3-gi / GTK3 is unavailable)
# ---------------------------------------------------------------------------
def run_tk_ui(controller, initial_lang=DEFAULT_LANG):
    import tkinter as tk
    from tkinter import messagebox, scrolledtext, ttk

    lang = [initial_lang if initial_lang in SUPPORTED_LANGS else DEFAULT_LANG]

    root = tk.Tk()
    root.title(tr(lang[0], "window_title"))
    root.minsize(580, 400)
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

    right_hdr = ttk.Frame(hdr)
    right_hdr.grid(row=0, column=1, sticky="e")

    lang_bar = ttk.Frame(right_hdr)
    lang_bar.grid(row=0, column=0, sticky="e")
    lang_btns = {}

    ver_var = tk.StringVar()
    ttk.Label(right_hdr, textvariable=ver_var).grid(row=1, column=0, sticky="e", pady=(2, 0))

    subtitle_var = tk.StringVar()
    ttk.Label(hdr, textvariable=subtitle_var, wraplength=540).grid(
        row=1, column=0, columnspan=2, sticky="w", pady=(2, 0)
    )
    ttk.Separator(main_frame, orient="horizontal").grid(row=1, column=0, sticky="ew", pady=10)

    # Status box
    status_box = ttk.LabelFrame(main_frame, text=tr(lang[0], "status_frame"), padding=10)
    status_box.grid(row=2, column=0, sticky="ew")
    status_box.columnconfigure(1, weight=1)

    badge_var = tk.StringVar()
    clock_var = tk.StringVar()
    tz_var = tk.StringVar()
    svc_var = tk.StringVar()

    lbl_clock_var = tk.StringVar()
    lbl_tz_var = tk.StringVar()
    lbl_svc_var = tk.StringVar()

    ttk.Label(status_box, textvariable=badge_var, font=("TkDefaultFont", 10, "bold")).grid(
        row=0, column=0, columnspan=2, sticky="w", pady=(0, 4)
    )
    for r, (k_var, v_var) in enumerate(
        [(lbl_clock_var, clock_var), (lbl_tz_var, tz_var), (lbl_svc_var, svc_var)], start=1
    ):
        ttk.Label(status_box, textvariable=k_var).grid(row=r, column=0, sticky="w", padx=(0, 10))
        ttk.Label(status_box, textvariable=v_var).grid(row=r, column=1, sticky="w")

    # Primary button
    primary_var = tk.StringVar()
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
    ttk.Label(main_frame, textvariable=hint_var, wraplength=520, justify="center").grid(row=4, column=0)

    feedback_var = tk.StringVar()
    feedback_lbl = ttk.Label(main_frame, textvariable=feedback_var, wraplength=520)
    feedback_lbl.grid(row=5, column=0, sticky="w", pady=(8, 4))

    # Secondary tools (when installed)
    tools_bar = ttk.Frame(main_frame)
    btn_test = ttk.Button(tools_bar)
    btn_settings = ttk.Button(tools_bar)
    btn_logs = ttk.Button(tools_bar)
    btn_uninstall = ttk.Button(tools_bar)
    for idx, b in enumerate((btn_test, btn_settings, btn_logs, btn_uninstall)):
        b.grid(row=0, column=idx, sticky="ew", padx=3)
        tools_bar.columnconfigure(idx, weight=1)

    # More options toggle (before install / update)
    more_frame = ttk.Frame(main_frame)
    more_inner = ttk.Frame(more_frame)
    btn_m_test = ttk.Button(more_inner)
    btn_m_preview = ttk.Button(more_inner)
    btn_m_sync = ttk.Button(more_inner)
    for idx, b in enumerate((btn_m_test, btn_m_preview, btn_m_sync)):
        b.grid(row=0, column=idx, sticky="ew", padx=3)
        more_inner.columnconfigure(idx, weight=1)

    def update_more_toggle_text():
        if more_open[0]:
            more_toggle.config(text=tr(lang[0], "more_options_open"))
        else:
            more_toggle.config(text=tr(lang[0], "more_options_closed"))

    def toggle_more():
        more_open[0] = not more_open[0]
        if more_open[0]:
            more_inner.grid(row=1, column=0, sticky="ew", pady=(4, 0))
        else:
            more_inner.grid_remove()
        update_more_toggle_text()

    more_toggle = ttk.Button(more_frame, command=toggle_more)
    more_toggle.grid(row=0, column=0, sticky="w")
    more_frame.columnconfigure(0, weight=1)

    # Collapsible log panel
    log_frame = ttk.Frame(main_frame)
    log_frame.grid(row=7, column=0, sticky="nsew", pady=(8, 0))
    main_frame.rowconfigure(7, weight=1)
    log_frame.columnconfigure(0, weight=1)
    log_text = scrolledtext.ScrolledText(log_frame, height=8, font=("TkFixedFont", 9))

    def update_log_toggle_text():
        if log_open[0]:
            log_toggle.config(text=tr(lang[0], "details_open"))
        else:
            log_toggle.config(text=tr(lang[0], "details_closed"))

    def set_log_visible(show):
        log_open[0] = show
        if show:
            log_text.grid(row=1, column=0, sticky="nsew", pady=(4, 0))
            log_frame.rowconfigure(1, weight=1)
        else:
            log_text.grid_remove()
        update_log_toggle_text()

    log_toggle = ttk.Button(log_frame, command=lambda: set_log_visible(not log_open[0]))
    log_toggle.grid(row=0, column=0, sticky="w")

    all_btns = (primary_btn, btn_test, btn_settings, btn_logs, btn_uninstall, btn_m_test, btn_m_preview, btn_m_sync)

    def set_busy_ui(flag, msg=""):
        busy[0] = flag
        st_name = "disabled" if flag else "normal"
        for b in all_btns:
            b.config(state=st_name)
        if msg:
            feedback_var.set(msg)

    def apply_lang_static():
        lcode = lang[0]
        root.title(tr(lcode, "window_title"))
        subtitle_var.set(tr(lcode, "subtitle"))
        status_box.config(text=tr(lcode, "status_frame"))
        lbl_clock_var.set(tr(lcode, "lbl_clock"))
        lbl_tz_var.set(tr(lcode, "lbl_timezone"))
        lbl_svc_var.set(tr(lcode, "lbl_service"))
        btn_test.config(text=tr(lcode, "btn_test"))
        btn_settings.config(text=tr(lcode, "btn_settings"))
        btn_logs.config(text=tr(lcode, "btn_logs"))
        btn_uninstall.config(text=tr(lcode, "btn_uninstall"))
        btn_m_test.config(text=tr(lcode, "btn_test"))
        btn_m_preview.config(text=tr(lcode, "btn_preview"))
        btn_m_sync.config(text=tr(lcode, "btn_sync_now"))
        update_more_toggle_text()
        update_log_toggle_text()
        for code, b in lang_btns.items():
            if code == lcode:
                b.config(relief="sunken", bg="#1976d2", fg="white", font=("TkDefaultFont", 8, "bold"))
            else:
                b.config(relief="raised", bg="#e0e0e0", fg="#222222", font=("TkDefaultFont", 8, "normal"))

    def render():
        if not state:
            return
        lcode = lang[0]
        mode = state["mode"]
        ver_var.set("v%s" % state["bundled_version"])
        clock_var.set("%s (%s)" % (state["local_time"], localize_stamp(state, lcode)))
        tz_var.set(
            "%s  |  %s: %s"
            % (state["timezone"], tr(lcode, "lbl_native_ntp"), localize_ntp(state["ntp_synced"], lcode))
        )
        svc_var.set(localize_service(state, lcode))

        if mode == "not_installed":
            badge_var.set(tr(lcode, "badge_not_installed"))
            primary_var.set(tr(lcode, "cta_install", ver=state["bundled_version"]))
            hint_var.set(
                tr(lcode, "hint_install_nopw" if state.get("passwordless_sudo") else "hint_install_pw")
            )
            tools_bar.grid_remove()
            more_frame.grid(row=6, column=0, sticky="ew", pady=(4, 0))
        elif mode == "update_available":
            badge_var.set(
                tr(lcode, "badge_update", old=state["installed_version"], ver=state["bundled_version"])
            )
            primary_var.set(tr(lcode, "cta_update", ver=state["bundled_version"]))
            hint_var.set(tr(lcode, "hint_update"))
            tools_bar.grid_remove()
            more_frame.grid(row=6, column=0, sticky="ew", pady=(4, 0))
        else:
            badge_var.set(tr(lcode, "badge_active", ver=state["installed_version"]))
            primary_var.set(tr(lcode, "cta_sync"))
            hint_var.set(tr(lcode, "hint_active"))
            more_frame.grid_remove()
            tools_bar.grid(row=6, column=0, sticky="ew", pady=(4, 0))

    def set_lang(code):
        if code not in SUPPORTED_LANGS:
            return
        lang[0] = code
        save_lang(code)
        apply_lang_static()
        render()

    for idx, (code, short_lbl, _full_name) in enumerate(LANG_OPTIONS):
        b = tk.Button(
            lang_bar,
            text=short_lbl,
            width=3,
            padx=4,
            pady=1,
            cursor="hand2",
            command=lambda c=code: set_lang(c),
        )
        b.grid(row=0, column=idx, padx=1)
        lang_btns[code] = b

    def refresh():
        state.clear()
        state.update(controller.get_state())
        render()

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
        if mode == "not_installed":
            run_task(tr(lang[0], "busy_install"), lambda: controller.install_or_update(lang=lang[0]))
        elif mode == "update_available":
            run_task(tr(lang[0], "busy_update"), lambda: controller.install_or_update(lang=lang[0]))
        else:
            run_task(tr(lang[0], "busy_sync"), lambda: controller.sync_now(lang=lang[0]))

    def on_settings():
        lcode = lang[0]
        dlg = tk.Toplevel(root)
        dlg.title(tr(lcode, "dlg_settings_title"))
        dlg.transient(root)
        dlg.grab_set()
        frm = ttk.Frame(dlg, padding=14)
        frm.grid(row=0, column=0, sticky="nsew")

        ttk.Label(frm, text=tr(lcode, "dlg_tz")).grid(row=0, column=0, sticky="w", pady=4)
        tz_sel = tk.StringVar(value=state.get("timezone", ""))
        tz_cb = ttk.Combobox(frm, textvariable=tz_sel, values=controller.list_timezones(), width=28)
        tz_cb.grid(row=0, column=1, sticky="ew", padx=(8, 0), pady=4)

        ttk.Label(frm, text=tr(lcode, "dlg_ip_mode")).grid(row=1, column=0, sticky="w", pady=4)
        ip_sel = tk.StringVar(value=state.get("config", {}).get("FORCE_IPV4", "auto"))
        ip_cb = ttk.Combobox(frm, textvariable=ip_sel, values=("auto", "true", "false"), state="readonly", width=28)
        ip_cb.grid(row=1, column=1, sticky="ew", padx=(8, 0), pady=4)

        boot_sel = tk.BooleanVar(value=state.get("config", {}).get("ALLOW_INSECURE_BOOTSTRAP", "true") == "true")
        ttk.Checkbutton(
            frm,
            text=tr(lcode, "dlg_bootstrap_chk"),
            variable=boot_sel,
        ).grid(row=2, column=0, columnspan=2, sticky="w", pady=(8, 4))

        btn_row = ttk.Frame(frm)
        btn_row.grid(row=3, column=0, columnspan=2, sticky="e", pady=(10, 0))

        def save_and_close():
            new_tz = tz_sel.get().strip()
            new_ip = ip_sel.get().strip() or "auto"
            new_boot = "true" if boot_sel.get() else "false"
            dlg.destroy()
            run_task(
                tr(lang[0], "busy_save"),
                lambda: controller.apply_settings(new_tz, new_ip, new_boot, lang=lang[0]),
            )

        ttk.Button(btn_row, text=tr(lcode, "dlg_cancel"), command=dlg.destroy).grid(row=0, column=0, padx=4)
        ttk.Button(btn_row, text=tr(lcode, "dlg_save"), command=save_and_close).grid(row=0, column=1)

    def on_uninstall():
        lcode = lang[0]
        if not messagebox.askyesno(tr(lcode, "dlg_uninstall_tk_title"), tr(lcode, "dlg_uninstall_tk_q")):
            return
        purge = messagebox.askyesno(tr(lcode, "dlg_purge_tk_title"), tr(lcode, "dlg_purge_tk_q"))
        run_task(tr(lcode, "busy_uninstall"), lambda: controller.uninstall(purge=purge, lang=lcode))

    primary_btn.config(command=on_primary)
    btn_test.config(command=lambda: run_task(tr(lang[0], "busy_test"), lambda: controller.test_endpoints(lang=lang[0]), expand=True))
    btn_settings.config(command=on_settings)
    btn_logs.config(command=lambda: run_task(tr(lang[0], "busy_logs"), lambda: controller.get_logs(lang=lang[0]), expand=True))
    btn_uninstall.config(command=on_uninstall)
    btn_m_test.config(command=lambda: run_task(tr(lang[0], "busy_test"), lambda: controller.test_endpoints(lang=lang[0]), expand=True))
    btn_m_preview.config(command=lambda: run_task(tr(lang[0], "busy_preview"), lambda: controller.install_or_update(dry_run=True, lang=lang[0]), expand=True))
    btn_m_sync.config(command=lambda: run_task(tr(lang[0], "busy_sync"), lambda: controller.sync_now(lang=lang[0]), expand=True))

    apply_lang_static()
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
            subprocess.Popen(["zenity", "--error", "--no-markup", "--title=%s" % APP_NAME, "--text=%s" % msg[:600]])
        except OSError:
            pass
    print(msg, file=sys.stderr)


def parse_gui_args(args):
    """Parse CLI flags for https-time-sync-gui."""
    show_version = False
    show_help = False
    dump_state = False
    lang_override = ""
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("--version", "-V"):
            show_version = True
        elif a in ("--help", "-h"):
            show_help = True
        elif a == "--dump-state":
            dump_state = True
        elif a == "--lang":
            if i + 1 >= len(args):
                return None, "ERROR: --lang requires one of: en, ru, hy."
            i += 1
            lang_override = args[i].strip().lower()
            if lang_override not in SUPPORTED_LANGS:
                return None, "ERROR: Unsupported language '%s' (supported: en, ru, hy)." % lang_override
        elif a.startswith("--lang="):
            lang_override = a.split("=", 1)[1].strip().lower()
            if lang_override not in SUPPORTED_LANGS:
                return None, "ERROR: Unsupported language '%s' (supported: en, ru, hy)." % lang_override
        else:
            return None, "https-time-sync-gui: unknown option '%s'. See '--help'." % a
        i += 1
    return {
        "version": show_version,
        "help": show_help,
        "dump_state": dump_state,
        "lang": lang_override,
    }, ""


def main():
    parsed, err = parse_gui_args(sys.argv[1:])
    if err:
        print(err, file=sys.stderr)
        return 2

    payload = PayloadManager()
    controller = SystemController(payload)

    if parsed["version"]:
        print("https-time-sync-gui %s" % payload.bundled_version)
        return 0
    if parsed["help"]:
        print(
            "Usage: %s [--lang en|ru|hy] [--version] [--dump-state] [--help]\n\n"
            "Desktop GUI manager for %s (v%s).\n"
            "Languages: en (English, default), ru (Russian), hy (Armenian)."
            % (os.path.basename(sys.argv[0]), APP_NAME, payload.bundled_version)
        )
        return 0
    if parsed["dump_state"]:
        print(json.dumps(controller.get_state(), indent=2))
        return 0

    if not os.environ.get("DISPLAY") and not os.environ.get("WAYLAND_DISPLAY"):
        print(
            "No graphical display detected (DISPLAY/WAYLAND_DISPLAY not set).\n"
            "Use the CLI instead:\n"
            "  https-time-sync status\n"
            "  https-time-sync check\n"
            "  sudo https-time-sync sync -f",
            file=sys.stderr,
        )
        return 1

    active_lang = parsed["lang"] or load_saved_lang()

    # Prefer native GTK3 on Raspberry Pi OS / Linux Desktop; fall back to Tkinter
    gtk_err = None
    try:
        run_gtk_ui(controller, initial_lang=active_lang)
        return 0
    except Exception as exc:
        gtk_err = exc

    try:
        run_tk_ui(controller, initial_lang=active_lang)
        return 0
    except Exception as tk_err:
        show_fatal_error(
            "ERROR: Could not start GUI (GTK3 error: %s; Tkinter error: %s).\n"
            "Install GUI bindings with: sudo apt install -y python3-gi gir1.2-gtk-3.0\n"
            "Or use the CLI version instead." % (gtk_err, tk_err)
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
