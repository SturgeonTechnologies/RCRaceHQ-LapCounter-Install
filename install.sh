#!/usr/bin/env bash
# shellcheck disable=SC2015  # "write_file ... && flag=1 || true" is intended: 1 means unchanged.
#
# install.sh — set up a Raspberry Pi as an RC Race HQ lap counter.
#
#   curl -fsSL https://www.rcracehq.com/lapcounter/install.sh | sudo bash
#
# Plain bash, no Ansible. What it does:
#
#   1. Checks      arm64 Pi, Raspberry Pi OS Trixie (Debian 13+) or Ubuntu 24.04+,
#                  run with sudo by a normal user, wired network up, apt not
#                  busy with automatic updates (fails fast instead of waiting)
#   2. Packages    curl, jq, python3, nftables, ...
#   3. Decoder     OpenStint (upstream .deb, or built from a pinned commit on
#                  Ubuntu), /etc/openstint.conf, openstint-learn, USB access
#   4. Event Wi-Fi wlan0 access point "RC Race Event", DHCP/DNS, captive portal
#                  at http://race/  (skip with --no-ap)
#   5. Docker      Docker Engine + compose plugin from Docker's signed repo
#   6. App         lapd + web + syncd containers, pinned to one image build
#   7. Screen      status screen on the console (skip with --no-screen), and
#                  a small SPI LCD's driver with --lcd
#   8. Check       portal on :80, app behind it (Pi-only :8080), decoder running
#
# Safe to run again: re-running is also how you update or change options.
#
# Options (all optional):
#   [TAG]                Image build to install: latest (default), sha-1a2b3c4,
#                        1a2b3c4 or v1.2.3. "latest" is resolved to its exact
#                        build, and the Pi stays on that build until you re-run.
#                        "current" keeps the build this Pi runs now.
#   --tag TAG            Same as the positional TAG.
#   --no-ap              Don't turn wlan0 into the event Wi-Fi. The app is still
#                        served on the wired side at http://<hostname>.local/.
#   --hostname NAME      Rename the Pi (also its .local name).
#   --ssid NAME          Event Wi-Fi name          (default: RC Race Event)
#   --passphrase PASS    Event Wi-Fi password, 8-63 characters (default: open)
#   --country CC         Wi-Fi country code         (default: US)
#   --no-screen          Don't put the status screen on the console (tty1).
#                        Normally tty1 shows the wired IP, the event Wi-Fi, the
#                        race on track and any problems (SDR unplugged, ...).
#   --lcd MODEL          Set up a small SPI LCD on the GPIO header. Models:
#                          waveshare35a  Waveshare / SpotPear 3.5" RPi LCD (A),
#                                        incl. V3 (ILI9486 + XPT2046 touch)
#                          none          remove an LCD set up earlier
#                        Leave it off to keep whatever is set up now. Needs a
#                        reboot the first time.
#   --lcd-rotate DEG     LCD rotation: 0, 90, 180 or 270 (default: 270)
#   --ignore-license-updates
#                        On a lap counter with a standalone license, install the
#                        build you asked for even if it was released after the
#                        license's updates ended. Standalone features stay off
#                        on that build until you renew updates.
#   --no-tv              Turn off the TV page shortcut. Normally TVs and display
#                        Pis that open http://race/tv on the event Wi-Fi go
#                        straight to it, with no welcome page. Kept on re-runs;
#                        --tv turns it back on.
#   --rd-station         Make this lap counter an all-in-one Race Director
#                        station: the main HDMI monitor shows the full web app
#                        (http://localhost/) in a full-screen Chromium with
#                        keyboard and mouse, and the touchscreen becomes a
#                        Stream Deck (Race tab: countdown, abort, call heat,
#                        clips, mute, next heat) plus the Passes, QR and
#                        Status / System tabs. Needs a Raspberry Pi 4 or newer.
#                        The browser runs at low CPU priority so the decoder
#                        always wins. Off by default; kept on re-runs
#                        (--no-rd-station turns it off again).
#   --rd-touch-output NAME
#                        With --rd-station: the output the touchscreen is
#                        plugged into, e.g. DSI-1, HDMI-A-1, HDMI-A-2
#                        (default: DSI-1 if a DSI panel is connected, else the
#                        smaller of the two HDMI screens). The main monitor
#                        gets the other HDMI.
#   --no-troubleshoot-desktop
#                        With --rd-station: don't put the troubleshooting
#                        desktop on Ctrl+Alt+F2. By default an --rd-station Pi
#                        gets it: big buttons for a web browser, files, a
#                        terminal, the lap counter and its diagnostics,
#                        restarting the app, reboot, shut down and back to the
#                        race screen. Ctrl+Alt+F1 returns to the race screen,
#                        Ctrl+Alt+F3 is a text terminal. Saved, so re-runs and
#                        nightly updates keep it off; --troubleshoot-desktop
#                        turns it back on.
#
# TV display Pi (a second Pi on a TV's HDMI, showing the race all day):
#   --display            Make THIS Pi a TV display instead of a lap counter: it
#                        joins the event Wi-Fi and boots full screen to the lap
#                        counter's /tv page with sound on. Any 64- or 32-bit
#                        Raspberry Pi OS Bookworm/Trixie (Lite is fine).
#                        Re-running the installer on it keeps it a display.
#   --tv-host HOST       Lap counter to show (default: 10.77.0.1, the lap
#                        counter's own address on its event Wi-Fi)
#   --ssid / --passphrase / --country  The event Wi-Fi to join (same defaults)
#   --no-ap              Don't join the event Wi-Fi; use the network the Pi is
#                        already on (wired). Then set --tv-host to the lap
#                        counter's wired address or <hostname>.local.
#
# Remote updates (AWS Systems Manager, see README "Remote updates"):
#   --unattended         Run with no one at the keyboard, as root without sudo
#                        (SSM Run Command / State Manager). Keeps this Pi's
#                        saved options (event Wi-Fi on/off, name, password,
#                        country, status screen) instead of the defaults, and
#                        won't start while a heat is on track.
#   --force              With --unattended: update even while a heat is on track.
#   -h, --help           Show this help.
#
# RC Race HQ environment (which RC Race HQ the Pi links and syncs with):
#   --dev                Use the dev RC Race HQ (https://www-dev.rcracehq.com/api)
#                        instead of production. Saved on the Pi, so later runs
#                        without --dev or --prod, including nightly auto-updates
#                        and remote updates, stay on dev.
#   --prod               Use production RC Race HQ (https://www.rcracehq.com/api)
#                        again. Also saved.
#   --api-url URL        Use another RC Race HQ API base URL (https://...). Saved
#                        like --dev / --prod.
#                        After switching, link the Pi again (Settings -> Link):
#                        pairing and certificates belong to one environment.
#
# Pass options through the pipe with "bash -s --":
#   curl -fsSL .../install.sh | sudo bash -s -- --no-ap sha-1a2b3c4
#   curl -fsSL .../install.sh | sudo bash -s -- --display
#
# Environment (optional):
#   INSTALL_REF          Branch/tag/commit of this repo to fetch helper files
#                        from (main; the rcracehq.com copy is pinned to its commit)
#   GHCR_USER/GHCR_TOKEN Registry login, only for a private image
#
# Full log: /var/log/lapcounter-install.log
#
# SPDX-License-Identifier: LicenseRef-FSL-1.1-ALv2
# Copyright 2026 Sturgeon Technologies LLC

set -Eeuo pipefail

# ════════════════════════════════════════════════════════════════════════════
#  Settings
# ════════════════════════════════════════════════════════════════════════════

# ── Image ────────────────────────────────────────────────────────────────────
readonly REGISTRY="ghcr.io"
readonly IMAGE_PATH="sturgeontechnologies/rcracehq-lapcounter"
readonly IMAGE_REPO="${REGISTRY}/${IMAGE_PATH}"

# ── Where helper files (portal, openstint-learn) come from ───────────────────
readonly INSTALL_REPO="SturgeonTechnologies/RCRaceHQ-LapCounter-Install"
INSTALL_REF="${INSTALL_REF:-main}"

# ── OpenStint decoder ────────────────────────────────────────────────────────
readonly OPENSTINT_APT_URL="https://repo.lapbeeps.com/apt/"
readonly OPENSTINT_APT_ORIGIN="repo.lapbeeps.com"
readonly OPENSTINT_SRC_REPO="https://github.com/zsellera/openstint.git"
readonly OPENSTINT_SRC_COMMIT="d60982a6cb09c3456ad29b29b24c2b21a9820522"
readonly OPENSTINT_BUILD_USER="openstint-build"
readonly OPENSTINT_BUILD_DIR="/var/cache/openstint-build"
readonly OPENSTINT_GAIN=20
readonly OPENSTINT_ZMQ_PORT=5556
readonly RC4_DIR="/var/lib/openstint"
readonly NFPM_VERSION="2.43.0"
readonly NFPM_SHA256_ARM64="2529b6b3fbd107b57064158a183de6a9801f78d5232980cf46419564491fa5c2"

# ── Docker ───────────────────────────────────────────────────────────────────
readonly DOCKER_GPG_FINGERPRINT="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"

# ── App ──────────────────────────────────────────────────────────────────────
readonly APP_DIR="/opt/lapcounter"
readonly APP_DATA_DIR="/var/lib/lapcounter"
readonly APP_UID=10001
readonly APP_PORT=8080
readonly RCRACEHQ_API_URL_PROD="https://www.rcracehq.com/api"
readonly RCRACEHQ_API_URL_DEV="https://www-dev.rcracehq.com/api"
RCRACEHQ_API_URL="$RCRACEHQ_API_URL_PROD"   # --dev / --prod / --api-url, else the saved one

# ── Event Wi-Fi ──────────────────────────────────────────────────────────────
readonly WIFI_IF="wlan0"
readonly WIRED_IF="eth0"
readonly AP_ADDRESS="10.77.0.1"
readonly AP_PREFIX=24
readonly AP_NETMASK="255.255.255.0"
readonly AP_DHCP_START="10.77.0.50"
readonly AP_DHCP_END="10.77.0.250"
readonly AP_HOSTNAME="race"
readonly AP_DOMAIN="lan"
# A full name too: phone browsers search for the single word "race". It only
# exists in the Pi's own DNS.
readonly AP_FQDN="race.rcracehq.com"
readonly PORTAL_PORT=80

# ── Small SPI LCD (--lcd) ────────────────────────────────────────────────────
# Overlay files are downloaded from a pinned commit and checked by sha256.
# Raspberry Pi dropped waveshare35a from its firmware, and Ubuntu never had it.
readonly LCD_SHARE_DIR="/usr/local/share/lapcounter-lcd"
readonly LCD_HOOK_NAME="zzz-lapcounter-lcd"
readonly LCD_BEGIN="# >>> RC Race HQ lap counter LCD (install.sh manages this block) >>>"
readonly LCD_END="# <<< RC Race HQ lap counter LCD <<<"
readonly LCD_WAIT_S=30

# lcd_profile MODEL: sets LCD_OVERLAY, LCD_URL, LCD_SHA256. Add screens here.
lcd_profile() {
    case $1 in
        waveshare35a)
            LCD_OVERLAY=waveshare35a
            LCD_URL="https://raw.githubusercontent.com/waveshare/LCD-show/baba588993fcec7abaaf0b2167303086d42f1057/waveshare35a-overlay.dtb"
            LCD_SHA256="4e879f464dd97387282e68de9ab66b9cc85627fb0b02618ca44cc0a94644ee7d"
            ;;
        *) return 1 ;;
    esac
}
readonly LCD_MODELS="waveshare35a"

# ── Defaults for the options ─────────────────────────────────────────────────
TAG="latest"
WITH_AP=1
WITH_SCREEN=1
NEW_HOSTNAME=""
AP_SSID="RC Race Event"
AP_PASSPHRASE=""
AP_COUNTRY="US"

LCD_MODEL=""          # "" = leave as is, none = remove, else a model below
LCD_ROTATE=270

TV=""                 # "" = leave as is (on for a new install), on, off
RD_STATION=""         # "" = leave as is (off for a new install), on, off (--rd-station)
RD_TOUCH_OUTPUT=""    # "" = auto-detect when the session starts
TROUBLESHOOT_DESKTOP=""  # "" = saved choice, else on (default with --rd-station), off
TROUBLESHOOT_SET=0
DISPLAY_MODE=0        # 1 = set this Pi up as a TV display (--display)
TV_HOST=""            # display: lap counter to show ("" = AP_ADDRESS)
IGNORE_LICENSE_UPDATES=0
UNATTENDED=0          # 1 = no one at the keyboard (SSM); keep saved options
FORCE=0               # 1 = with --unattended, update even mid-heat
# Which options were given on the command line (--unattended fills the rest
# from this Pi's saved options instead of the defaults).
AP_SET=0; SSID_SET=0; PASS_SET=0; COUNTRY_SET=0; SCREEN_SET=0
API_URL_CHOICE=""     # --dev, --prod or --api-url: the URL asked for on this run
API_URL_FLAG=""       # which of them was given
API_URL_BEFORE=""     # what /opt/lapcounter/compose.yaml pointed at before this run
API_URL_SWITCHED=0    # 1 = this run changed the RC Race HQ the Pi points at

readonly LOG_FILE="/var/log/lapcounter-install.log"
readonly STATE_FILE="/etc/lapcounter-install.conf"
readonly DISPLAY_STATE_FILE="/etc/lapcounter-display.conf"
readonly DISPLAY_CON="race-display"

# ════════════════════════════════════════════════════════════════════════════
#  Helpers
# ════════════════════════════════════════════════════════════════════════════

if [[ -t 1 ]]; then
    C_BOLD=$'\e[1m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'; C_OFF=$'\e[0m'
else
    C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_OFF=""
fi

STEP=0
step() { STEP=$((STEP + 1)); printf '\n%s== %d. %s ==%s\n' "$C_BOLD" "$STEP" "$*" "$C_OFF"; }
info() { printf '   %s\n' "$*"; }
ok()   { printf '   %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
warn() { printf '   %s!%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
die()  { printf '\n%s✗ %s%s\n' "$C_RED" "$*" "$C_OFF" >&2; exit 1; }

on_error() {
    printf '\n%s✗ Failed at line %s: %s%s\n' "$C_RED" "$1" "$2" "$C_OFF" >&2
    printf '  Full log: %s\n  Fix the problem and run the installer again; it picks up where it left off.\n' \
        "$LOG_FILE" >&2
}
trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR

usage() { sed -n '4,/^# SPDX/{/^# SPDX/d;s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}" 2>/dev/null \
    || echo "See the header of install.sh in ${INSTALL_REPO}"; }

# apt-get without questions; quiet unless it fails.
#   check_apt has already made sure apt was free and paused the automatic
#   updates, so a lock that is still held after 2 minutes means something is
#   wrong; fail rather than sit silently. Network timeouts stop a dead mirror
#   from hanging the install, and NEEDRESTART_MODE stops Ubuntu's "restart
#   services?" dialog.
APT_OPTS=(-q -o DPkg::Lock::Timeout=120 -o Acquire::http::Timeout=30
          -o Acquire::https::Timeout=30 -o Acquire::Retries=3)
apt_get() { DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get "${APT_OPTS[@]}" "$@"; }

apt_install() {
    apt_get install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@" >/dev/null
    # Downloaded .deb files are only needed once; small SD cards fill up.
    apt-get clean >/dev/null 2>&1 || true
}

APT_UPDATED=0
apt_update() {
    if [[ $APT_UPDATED -eq 0 ]]; then
        apt_get update >/dev/null
        APT_UPDATED=1
    fi
}

is_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "install ok installed"; }

# Write a file only when its content changed. Returns 0 = changed, 1 = same.
#   write_file PATH MODE <<'EOF' ... EOF
write_file() {
    local path=$1 mode=$2 tmp
    tmp=$(mktemp)
    cat >"$tmp"
    if [[ -f $path ]] && cmp -s "$tmp" "$path"; then
        rm -f "$tmp"
        return 1
    fi
    install -D -o root -g root -m "$mode" "$tmp" "$path"
    rm -f "$tmp"
    return 0
}

# Fetch a helper file from this repo: the local copy when run from a clone,
# otherwise from GitHub at INSTALL_REF.
SCRIPT_DIR=""
if [[ -n ${BASH_SOURCE[0]:-} && -f ${BASH_SOURCE[0]} ]]; then
    SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi
fetch_repo_file() {
    local rel=$1 dest=$2
    if [[ -n $SCRIPT_DIR && -f $SCRIPT_DIR/$rel ]]; then
        cp "$SCRIPT_DIR/$rel" "$dest"
    else
        curl -fsSL --retry 3 "https://raw.githubusercontent.com/${INSTALL_REPO}/${INSTALL_REF}/${rel}" -o "$dest"
    fi
}

# ════════════════════════════════════════════════════════════════════════════
#  Options
# ════════════════════════════════════════════════════════════════════════════

parse_args() {
    local tag_set=0
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--help)     usage; exit 0 ;;
            --no-ap)       WITH_AP=0; AP_SET=1 ;;
            --no-screen)   WITH_SCREEN=0; SCREEN_SET=1 ;;
            --unattended)  UNATTENDED=1 ;;
            --force)       FORCE=1 ;;
            --tag)         TAG=${2:?--tag needs a value}; tag_set=1; shift ;;
            --hostname)    NEW_HOSTNAME=${2:?--hostname needs a value}; shift ;;
            --ssid)        AP_SSID=${2:?--ssid needs a value}; SSID_SET=1; shift ;;
            --passphrase)  AP_PASSPHRASE=${2:?--passphrase needs a value}; PASS_SET=1; shift ;;
            --country)     AP_COUNTRY=${2:?--country needs a value}; COUNTRY_SET=1; shift ;;
            --lcd)         LCD_MODEL=${2:?--lcd needs a model (see --help)}; shift ;;
            --lcd-rotate)  LCD_ROTATE=${2:?--lcd-rotate needs 0, 90, 180 or 270}; shift ;;
            --tv)          TV=on ;;
            --no-tv)       TV=off ;;
            --ignore-license-updates) IGNORE_LICENSE_UPDATES=1 ;;
            --rd-station)  RD_STATION=on ;;
            --no-rd-station) RD_STATION=off ;;
            --rd-touch-output) RD_TOUCH_OUTPUT=${2:?--rd-touch-output needs an output name (DSI-1, HDMI-A-2, ...)}; RD_STATION=on; shift ;;
            --troubleshoot-desktop) TROUBLESHOOT_DESKTOP=on; TROUBLESHOOT_SET=1 ;;
            --no-troubleshoot-desktop) TROUBLESHOOT_DESKTOP=off; TROUBLESHOOT_SET=1 ;;
            --dev)         set_api_url_choice --dev "$RCRACEHQ_API_URL_DEV" ;;
            --prod)        set_api_url_choice --prod "$RCRACEHQ_API_URL_PROD" ;;
            --api-url)     set_api_url_choice --api-url "${2:?--api-url needs an https:// URL}"; shift ;;
            --api-url=*)   set_api_url_choice --api-url "${1#--api-url=}" ;;
            --display)     DISPLAY_MODE=1 ;;
            --tv-host)     TV_HOST=${2:?--tv-host needs a host or IP}; DISPLAY_MODE=1; shift ;;
            -*)            die "Unknown option: $1 (see --help)" ;;
            *)
                [[ $tag_set -eq 0 ]] || die "Only one image tag, please (got '$TAG' and '$1')"
                TAG=$1; tag_set=1 ;;
        esac
        shift
    done

    # A bare commit (1a2b3c4 or the full 40 characters) means sha-<first 7>.
    if [[ $TAG =~ ^[0-9a-f]{7,40}$ ]]; then
        TAG="sha-${TAG:0:7}"
    fi
    [[ $TAG == latest || $TAG == current || $TAG =~ ^sha-[0-9a-f]{7}$ || $TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] \
        || die "Image tag '$TAG' isn't latest, current, sha-<7 hex>, <7+ hex> or vX.Y.Z"
    [[ $FORCE -eq 0 || $UNATTENDED -eq 1 ]] || die "--force only goes with --unattended"

    [[ -z $NEW_HOSTNAME || $NEW_HOSTNAME =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
        || die "--hostname must be lowercase letters, digits and dashes (1-63, no dash at either end)"
    [[ $AP_COUNTRY =~ ^[A-Z]{2}$ ]] || die "--country must be a 2-letter code like US"
    [[ -z $AP_PASSPHRASE || ( ${#AP_PASSPHRASE} -ge 8 && ${#AP_PASSPHRASE} -le 63 ) ]] \
        || die "--passphrase must be 8-63 characters (or leave it off for an open network)"
    [[ ${#AP_SSID} -ge 1 && ${#AP_SSID} -le 32 ]] || die "--ssid must be 1-32 characters"
    [[ -z $LCD_MODEL || $LCD_MODEL == none ]] || lcd_profile "$LCD_MODEL" \
        || die "--lcd '$LCD_MODEL' isn't a known screen. Known: $LCD_MODELS (or none)"
    [[ $LCD_ROTATE =~ ^(0|90|180|270)$ ]] || die "--lcd-rotate must be 0, 90, 180 or 270"
    [[ -z $RD_TOUCH_OUTPUT || $RD_TOUCH_OUTPUT =~ ^(DSI|HDMI-A)-[0-9]$ ]] \
        || die "--rd-touch-output must look like DSI-1, HDMI-A-1 or HDMI-A-2"
    [[ $RD_STATION != on || $DISPLAY_MODE -eq 0 ]] \
        || die "--rd-station is for a lap counter; --display is for a separate TV Pi. Pick one."
    [[ $RD_STATION != on || $WITH_SCREEN -eq 1 ]] \
        || die "--rd-station needs the status screen (it is the touchscreen Stream Deck); drop --no-screen."
    [[ -z $TV_HOST || $TV_HOST =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,252})(:[0-9]{1,5})?$ ]] \
        || die "--tv-host must be a host name or IP (optionally :port), like 10.77.0.1 or racepi.local"

    if [[ -n $API_URL_CHOICE ]]; then
        API_URL_CHOICE=${API_URL_CHOICE%/}
        valid_api_url "$API_URL_CHOICE" \
            || die "The RC Race HQ API URL must be an https:// URL like $RCRACEHQ_API_URL_DEV (got '$API_URL_CHOICE')"
    fi

    load_saved_options
    choose_api_url
}

# One RC Race HQ environment per run: --dev --prod together is a mistake.
set_api_url_choice() {
    [[ -z $API_URL_FLAG || $API_URL_CHOICE == "${2%/}" ]]         || die "$API_URL_FLAG and $1 both choose the RC Race HQ environment. Pick one."
    API_URL_FLAG=$1
    API_URL_CHOICE=$2
}

# An https:// URL with a host, optional :port and path; nothing that could
# break the compose.yaml line it is written into.
valid_api_url() {
    [[ $1 =~ ^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]]
}

# The RC Race HQ API URL in the app's compose.yaml right now ("" if none).
compose_api_url() {
    local f="${APP_DIR}/compose.yaml"
    [[ -r $f ]] || return 0
    sed -nE 's/^[[:space:]]*RCRACEHQ_API_URL:[[:space:]]*"?([^"[:space:]]*)"?[[:space:]]*$/\1/p' "$f" | tail -1
}

api_env_name() {
    case $1 in
        "$RCRACEHQ_API_URL_PROD") echo prod ;;
        "$RCRACEHQ_API_URL_DEV")  echo dev ;;
        *)                        echo custom ;;
    esac
}

# Which RC Race HQ this Pi talks to. An explicit --dev / --prod / --api-url
# wins and is saved for later runs. Without one, keep what was saved, so a
# plain re-run, the nightly auto-update or a remote update stays on dev.
# A Pi switched by hand in compose.yaml before this was saved keeps that too.
choose_api_url() {
    local saved
    API_URL_BEFORE=$(compose_api_url)
    if [[ -n $API_URL_CHOICE ]]; then
        RCRACEHQ_API_URL=$API_URL_CHOICE
    else
        saved=$(state_value "$STATE_FILE" RCRACEHQ_API_URL)
        if [[ -n $saved ]] && valid_api_url "$saved"; then
            RCRACEHQ_API_URL=$saved
        elif [[ -n $API_URL_BEFORE && $API_URL_BEFORE != "$RCRACEHQ_API_URL_PROD" ]] \
                && valid_api_url "$API_URL_BEFORE"; then
            RCRACEHQ_API_URL=$API_URL_BEFORE
            info "Keeping the RC Race HQ API URL already in ${APP_DIR}/compose.yaml: $API_URL_BEFORE"
        fi
    fi
    if [[ -n $API_URL_BEFORE && $API_URL_BEFORE != "$RCRACEHQ_API_URL" ]]; then
        API_URL_SWITCHED=1
    fi
}

# Read a KEY=value line from one of our state files (never sourced).
state_value() { [[ -r $1 ]] && sed -n "s/^$2=//p" "$1" | tail -1 || true; }

# Options a re-run keeps without having to repeat them.
load_saved_options() {
    # A Pi set up with --display stays a display when the plain one-liner runs.
    if [[ -f $DISPLAY_STATE_FILE ]]; then
        [[ $DISPLAY_MODE -eq 1 ]] || info "This Pi is a TV display (${DISPLAY_STATE_FILE}); updating it as one."
        DISPLAY_MODE=1
        [[ -n $TV_HOST ]] || TV_HOST=$(state_value "$DISPLAY_STATE_FILE" TV_HOST)
    fi
    if [[ -z $TV ]]; then
        TV=$(state_value "$STATE_FILE" TV)
        [[ $TV == off ]] || TV=on
    fi
    [[ -n $TV_HOST ]] || TV_HOST=$AP_ADDRESS
    # A Race Director station stays one on re-runs (and remote updates).
    if [[ -z $RD_STATION ]]; then
        RD_STATION=$(state_value "$STATE_FILE" RD_STATION)
        [[ $RD_STATION == on ]] || RD_STATION=off
        [[ -n $RD_TOUCH_OUTPUT ]] || RD_TOUCH_OUTPUT=$(state_value "$STATE_FILE" RD_TOUCH_OUTPUT)
    fi
    [[ $RD_STATION == on ]] && WITH_SCREEN=1
    # Troubleshooting desktop on tty2: on by default with --rd-station, and a
    # saved "off" stays off on re-runs and nightly updates.
    if [[ -z $TROUBLESHOOT_DESKTOP ]]; then
        TROUBLESHOOT_DESKTOP=$(state_value "$STATE_FILE" TROUBLESHOOT_DESKTOP)
        [[ $TROUBLESHOOT_DESKTOP == off ]] || TROUBLESHOOT_DESKTOP=on
    fi
    if [[ $TROUBLESHOOT_SET -eq 1 && $TROUBLESHOOT_DESKTOP == on && $RD_STATION != on ]]; then
        die "--troubleshoot-desktop needs --rd-station (the race director station)."
    fi
    [[ $RD_STATION == on ]] || TROUBLESHOOT_DESKTOP=off

    # "current": the build this Pi runs now (latest on a Pi with none yet).
    if [[ $TAG == current ]]; then
        local img
        img=$(state_value "$STATE_FILE" IMAGE)
        if [[ $img == "${IMAGE_REPO}:"* ]]; then TAG=${img##*:}; else TAG=latest; fi
    fi

    [[ $UNATTENDED -eq 1 && $DISPLAY_MODE -eq 0 ]] || return 0
    # No one is here to repeat the options this Pi was set up with, so keep
    # them instead of falling back to the defaults.
    local saved
    if [[ $AP_SET -eq 0 && $(state_value "$STATE_FILE" EVENT_WIFI) == off ]]; then
        WITH_AP=0
    fi
    saved=$(state_value "$STATE_FILE" SSID)
    [[ $SSID_SET -eq 1 || -z $saved ]] || AP_SSID=$saved
    saved=$(state_value "$STATE_FILE" COUNTRY)
    [[ $COUNTRY_SET -eq 1 || ! $saved =~ ^[A-Z]{2}$ ]] || AP_COUNTRY=$saved
    if [[ $SCREEN_SET -eq 0 ]]; then
        saved=$(state_value "$STATE_FILE" SCREEN)
        if [[ $saved == off ]]; then
            WITH_SCREEN=0
        elif [[ -z $saved && ! -f /etc/systemd/system/lapcounter-status.service ]]; then
            WITH_SCREEN=0   # state file from before SCREEN= was saved
        fi
    fi
    # The event Wi-Fi password lives only in NetworkManager's root-only profile.
    local keyfile=/etc/NetworkManager/system-connections/race-hotspot.nmconnection
    if [[ $PASS_SET -eq 0 && -r $keyfile ]]; then
        AP_PASSPHRASE=$(sed -n 's/^psk=//p' "$keyfile" | head -1)
    fi
}

# ════════════════════════════════════════════════════════════════════════════
#  1. Checks
# ════════════════════════════════════════════════════════════════════════════

OS_ID=""; OS_VERSION=""; OS_CODENAME=""; TARGET_USER=""; OPENSTINT_METHOD=""

check_user() {
    # Needs root for apt/systemd, but also the real login user (for the
    # transponder folder's group). So: a normal user running it with sudo.
    if [[ $EUID -ne 0 ]]; then
        die "Run it with sudo as your normal user:  curl -fsSL <url> | sudo bash"
    fi
    TARGET_USER=${SUDO_USER:-}
    if [[ $UNATTENDED -eq 1 && ( -z $TARGET_USER || $TARGET_USER == root ) ]]; then
        TARGET_USER=$(unattended_user)
    fi
    if [[ -z $TARGET_USER || $TARGET_USER == root ]]; then
        die "Run this as your normal (sudo) user with sudo, not as root directly."
    fi
    if ! id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qxE 'sudo|admin|wheel'; then
        die "$TARGET_USER isn't in the sudo group. Use the account you set up when imaging the Pi."
    fi
    ok "Running as $TARGET_USER with sudo"
}

# --unattended runs as root (SSM), so the login user comes from the last
# install's state file, else the one normal account in the sudo group.
unattended_user() {
    local saved u uid members=() users=()
    saved=$(state_value "$STATE_FILE" USER)
    if [[ -n $saved && $saved != root ]] && id "$saved" >/dev/null 2>&1; then
        echo "$saved"; return
    fi
    IFS=, read -r -a members <<<"$(getent group sudo | cut -d: -f4 || true)"
    for u in "${members[@]}"; do
        [[ -n $u ]] && uid=$(id -u "$u" 2>/dev/null) || continue
        [[ $uid -ge 1000 && $uid -lt 60000 ]] && users+=("$u")
    done
    if [[ ${#users[@]} -eq 1 ]]; then
        echo "${users[0]}"; return
    fi
    die "--unattended: can't tell which login user this Pi belongs to.
  Run the installer once by hand (curl ... | sudo bash) so it saves the user."
}

check_platform() {
    [[ $(uname -m) == aarch64 ]] \
        || die "This needs a 64-bit (arm64) OS. This one is $(uname -m). Re-image with the 64-bit version."

    # shellcheck source=/dev/null
    . /etc/os-release
    OS_ID=${ID:-}
    OS_VERSION=${VERSION_ID:-0}
    OS_CODENAME=${VERSION_CODENAME:-}

    case $OS_ID in
        debian|raspbian)
            [[ ${OS_VERSION%%.*} -ge 13 ]] \
                || die "Raspberry Pi OS / Debian $OS_VERSION is too old. Use Raspberry Pi OS Trixie (Debian 13) or newer."
            OS_ID=debian
            OPENSTINT_METHOD=apt
            ;;
        ubuntu)
            [[ $(printf '%s\n' 24.04 "$OS_VERSION" | sort -V | head -1) == 24.04 ]] \
                || die "Ubuntu $OS_VERSION is too old. Use Ubuntu 24.04 or newer."
            OPENSTINT_METHOD=source
            ;;
        *)
            die "Unsupported OS '${PRETTY_NAME:-$OS_ID}'. Use Raspberry Pi OS Trixie or Ubuntu 24.04+ (arm64)."
            ;;
    esac
    ok "${PRETTY_NAME:-$OS_ID $OS_VERSION} on arm64"

    local model=""
    [[ -r /proc/device-tree/model ]] && model=$(tr -d '\0' </proc/device-tree/model)
    if [[ -n $model ]]; then
        if [[ $model =~ Raspberry\ Pi\ (1|2|Zero|3\ Model\ B\ Rev) ]]; then
            warn "$model is below OpenStint's minimum (Pi 3 Model B+); it may drop samples."
        else
            ok "$model"
        fi
    fi
}

check_network() {
    ip link show "$WIRED_IF" >/dev/null 2>&1 \
        || die "No $WIRED_IF port found. The lap counter uses the wired port for its internet."

    local route_if
    route_if=$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
    if [[ $WITH_AP -eq 1 && $route_if == "$WIFI_IF" ]]; then
        die "This Pi gets its internet over $WIFI_IF, which is about to become the event Wi-Fi.
  Plug in Ethernet and run again, or use --no-ap."
    fi
    [[ $route_if == "$WIRED_IF" ]] || warn "Default route is on '${route_if:-nothing}', not $WIRED_IF."

    # Any HTTP answer (ghcr.io says 401 without a token) means we're online.
    curl -sS -m 10 -o /dev/null https://ghcr.io/v2/ 2>/dev/null \
        || die "Can't reach ghcr.io. Check the Pi's internet connection."
    ok "Internet over ${route_if:-?}"
}

# --unattended: don't restart anything while a heat is starting or on track.
check_race_idle() {
    [[ $UNATTENDED -eq 1 ]] || return 0
    if [[ $FORCE -eq 1 ]]; then
        warn "--force: not checking for a heat on track"
        return 0
    fi
    local race phase title
    race=$(curl -fsS -m 5 "http://127.0.0.1:${APP_PORT}/api/race/current" 2>/dev/null) || {
        info "App not answering; nothing to interrupt"
        return 0
    }
    phase=$(jq -r '.phase // empty' <<<"$race" 2>/dev/null || true)
    case $phase in
        countdown|running|finishing)
            title=$(jq -r '.title // "A heat"' <<<"$race" 2>/dev/null || echo "A heat")
            die "${title} is ${phase}; not updating during a heat.
  Run it again after the heat ends, or with Force=yes to update anyway."
            ;;
    esac
    ok "No heat on track"
}

# Fail fast when apt is busy or broken, instead of waiting behind it.
# A freshly imaged Pi usually runs its first automatic upgrade within minutes
# of booting, and that can hold apt for a long time.
readonly APT_LOCKS=(/var/lib/dpkg/lock-frontend /var/lib/dpkg/lock
                    /var/lib/apt/lists/lock /var/cache/apt/archives/lock)
readonly APT_TIMERS=(apt-daily.timer apt-daily-upgrade.timer)
APT_TIMERS_PAUSED=()

# "PID command" for every process holding an apt/dpkg lock (from /proc/locks).
apt_lock_holders() {
    local f inode pid
    local -A seen=()
    for f in "${APT_LOCKS[@]}"; do
        [[ -e $f ]] || continue
        inode=$(stat -c %i "$f")
        while read -r pid; do
            [[ $pid =~ ^[0-9]+$ && -z ${seen[$pid]:-} ]] || continue
            seen[$pid]=1
            ps -o pid=,args= -p "$pid" 2>/dev/null | cut -c1-100 || true
        done < <(awk -v ino="$inode" '$2 != "->" { n = split($6, d, ":"); if (d[n] == ino) print $5 }' /proc/locks)
    done
}

check_apt() {
    local holders running=() unit
    holders=$(apt_lock_holders)
    for unit in apt-daily.service apt-daily-upgrade.service; do
        systemctl is-active --quiet "$unit" 2>/dev/null && running+=("$unit")
    done
    if [[ -n $holders || ${#running[@]} -gt 0 ]]; then
        local busy=""
        local line
        while read -r line; do
            [[ -n $line ]] && busy+="    ${line}"$'\n'
        done <<<"$holders"
        [[ ${#running[@]} -gt 0 ]] && busy+="    running: ${running[*]}"$'\n'
        die "apt is busy, most likely with automatic updates (normal on a freshly imaged Pi).
${busy}  Either wait for it to finish (usually 5-15 minutes) and run this again, or stop it now:
    sudo systemctl stop unattended-upgrades apt-daily.service apt-daily-upgrade.service
  and run this again."
    fi

    if [[ -n $(dpkg --audit 2>/dev/null) || -n $(ls -A /var/lib/dpkg/updates 2>/dev/null) ]]; then
        die "An earlier package install was interrupted, so apt can't install anything.
  Fix it with:  sudo dpkg --configure -a
  then run this again."
    fi

    # Keep the automatic updates from starting halfway through the install.
    # They're turned back on when the installer exits, even if it fails.
    for unit in "${APT_TIMERS[@]}"; do
        if systemctl is-active --quiet "$unit" 2>/dev/null; then
            systemctl stop "$unit" && APT_TIMERS_PAUSED+=("$unit")
        fi
    done
    trap resume_apt_timers EXIT
    ok "apt is free${APT_TIMERS_PAUSED[*]:+ (automatic updates paused until the install ends)}"
}

resume_apt_timers() {
    [[ ${#APT_TIMERS_PAUSED[@]} -gt 0 ]] && systemctl start "${APT_TIMERS_PAUSED[@]}" 2>/dev/null
    return 0
}

# ════════════════════════════════════════════════════════════════════════════
#  2. Packages
# ════════════════════════════════════════════════════════════════════════════

install_base_packages() {
    apt_update
    apt_install ca-certificates curl jq gnupg python3 nftables iproute2 usbutils
    ok "curl, jq, gnupg, python3, nftables"
}

# ════════════════════════════════════════════════════════════════════════════
#  3. OpenStint decoder
# ════════════════════════════════════════════════════════════════════════════

OPENSTINT_RESTART=0

install_openstint_apt() {
    # Upstream's repo is unsigned ([trusted=yes]): pin it to the openstint
    # package only, so nothing else can ever come from it.
    write_file /etc/apt/preferences.d/openstint.pref 0644 <<EOF && APT_UPDATED=0 || true
# Managed by RC Race HQ install.sh. Only the decoder may come from this repo.
Package: openstint
Pin: origin "${OPENSTINT_APT_ORIGIN}"
Pin-Priority: 500

Package: *
Pin: origin "${OPENSTINT_APT_ORIGIN}"
Pin-Priority: -1
EOF
    write_file /etc/apt/sources.list.d/openstint.list 0644 <<EOF && APT_UPDATED=0 || true
# Managed by RC Race HQ install.sh. Pinned in /etc/apt/preferences.d/openstint.pref.
deb [trusted=yes arch=arm64] ${OPENSTINT_APT_URL} /
EOF
    apt_update
    is_installed openstint || OPENSTINT_RESTART=1
    apt_install openstint python3-zmq
    ok "openstint $(dpkg-query -W -f='${Version}' openstint) (upstream package)"
}

install_openstint_source() {
    # Ubuntu: upstream's .deb needs a newer libliquid, so build the same
    # package here from a pinned commit with upstream's own packaging script.
    rm -f /etc/apt/sources.list.d/openstint.list /etc/apt/preferences.d/openstint.pref

    apt_install build-essential cmake ninja-build pkg-config git dpkg-dev \
        libusb-1.0-0-dev libzmq3-dev cppzmq-dev libliquid-dev libfec-dev python3-zmq

    local want="+git${OPENSTINT_SRC_COMMIT:0:7}" have
    have=$(dpkg-query -W -f='${Version}' openstint 2>/dev/null || true)
    if [[ $have == *"$want" ]]; then
        ok "openstint $have (already built from the pinned commit)"
        return
    fi

    info "Building OpenStint ${OPENSTINT_SRC_COMMIT:0:7} (5-10 minutes on a Pi 4)..."

    # nfpm: the packager upstream uses. Checksum-pinned.
    local nfpm_deb="/var/cache/apt/archives/nfpm_${NFPM_VERSION}_arm64.deb"
    if [[ ! -f $nfpm_deb ]] || ! echo "${NFPM_SHA256_ARM64}  ${nfpm_deb}" | sha256sum -c --status 2>/dev/null; then
        curl -fsSL --retry 3 -o "$nfpm_deb" \
            "https://github.com/goreleaser/nfpm/releases/download/v${NFPM_VERSION}/nfpm_${NFPM_VERSION}_arm64.deb"
        echo "${NFPM_SHA256_ARM64}  ${nfpm_deb}" | sha256sum -c --status \
            || die "nfpm download doesn't match its pinned checksum. Not installing it."
    fi
    apt_install "$nfpm_deb"

    # Build as an unprivileged user; only the install is root.
    id "$OPENSTINT_BUILD_USER" >/dev/null 2>&1 \
        || useradd --system --home-dir "$OPENSTINT_BUILD_DIR" --create-home \
                   --shell /usr/sbin/nologin "$OPENSTINT_BUILD_USER"

    local src="${OPENSTINT_BUILD_DIR}/src"
    as_builder() { runuser -u "$OPENSTINT_BUILD_USER" -- "$@"; }

    [[ -d $src/.git ]] || as_builder git clone -q "$OPENSTINT_SRC_REPO" "$src"
    as_builder git -C "$src" fetch -q origin
    as_builder git -C "$src" checkout -q --force "$OPENSTINT_SRC_COMMIT"

    local date version
    date=$(as_builder git -C "$src" show -s --format=%cd --date=format:%y%m%d HEAD)
    version="0.${date}.0${want}"

    # Fresh build tree each time, so a stale CMake cache can't mix versions.
    rm -rf "$src/build" "$src/dist"
    ( cd "$src" \
        && as_builder cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -DSAMPLES_PER_SYMBOL=2 -B build . >/dev/null \
        && as_builder ninja -C build >/dev/null \
        && as_builder env VERSION="$version" OUT_DIR=dist packaging/build-deb.sh >/dev/null )

    apt_install "$src/dist/openstint_${version}_arm64.deb"
    OPENSTINT_RESTART=1
    ok "openstint $version (built from source)"
}

setup_openstint() {
    if [[ $OPENSTINT_METHOD == apt ]]; then
        install_openstint_apt
    else
        install_openstint_source
    fi

    # The RTL2832U is an SDR here, not a TV tuner: keep the DVB-T driver off it.
    write_file /etc/modprobe.d/blacklist-rtlsdr-dvb.conf 0644 <<'EOF' || true
# Managed by RC Race HQ install.sh. The RTL2832U is an SDR here, not a TV tuner.
blacklist dvb_usb_rtl28xxu
blacklist rtl2832
blacklist rtl2830
EOF
    modprobe -r dvb_usb_rtl28xxu 2>/dev/null || true

    # A dongle plugged in during install keeps root-only permissions until
    # udev re-applies the rtl-sdr rule ("usb_open error -3" otherwise).
    udevadm control --reload-rules
    udevadm trigger --action=add --subsystem-match=usb --attr-match=idVendor=0bda
    udevadm settle || true

    write_file /etc/openstint.conf 0644 <<EOF && OPENSTINT_RESTART=1 || true
# /etc/openstint.conf -- managed by RC Race HQ install.sh (re-running it rewrites this).
# systemd EnvironmentFile: -g gain, -s .rc4 folder, -p ZeroMQ port.
OPENSTINT_ARGS="-g ${OPENSTINT_GAIN} -s ${RC4_DIR} -p ${OPENSTINT_ZMQ_PORT}"
EOF

    # Your login user can rename/delete learned .rc4 files without sudo.
    usermod -aG users "$TARGET_USER"

    local learn
    learn=$(mktemp)
    fetch_repo_file files/openstint-learn "$learn"
    install -o root -g root -m 0755 "$learn" /usr/local/bin/openstint-learn
    rm -f "$learn"

    systemctl enable --quiet openstint.service
    if [[ $OPENSTINT_RESTART -eq 1 ]]; then
        systemctl restart openstint.service
    else
        systemctl start openstint.service
    fi
    ok "openstint.service $(systemctl is-active openstint.service), openstint-learn installed"

    if lsusb | grep -qiE '0bda:283[28]'; then
        ok "RTL-SDR found on USB"
    else
        warn "No RTL-SDR on USB yet. Plug it in; the decoder retries every 5 seconds."
    fi
}

# ════════════════════════════════════════════════════════════════════════════
#  4. Hostname + event Wi-Fi
# ════════════════════════════════════════════════════════════════════════════

setup_hostname() {
    [[ -n $NEW_HOSTNAME ]] || return 0
    hostnamectl set-hostname "$NEW_HOSTNAME"
    if grep -qE '^127\.0\.1\.1\s' /etc/hosts; then
        sed -i -E "s/^127\.0\.1\.1\s.*/127.0.1.1\t${NEW_HOSTNAME}/" /etc/hosts
    else
        printf '127.0.1.1\t%s\n' "$NEW_HOSTNAME" >>/etc/hosts
    fi
    # Ubuntu images: stop cloud-init putting the old name back at boot.
    if [[ -d /etc/cloud/cloud.cfg.d ]]; then
        write_file /etc/cloud/cloud.cfg.d/99-race-network-hostname.cfg 0644 <<'EOF' || true
# Managed by RC Race HQ install.sh
preserve_hostname: true
EOF
    fi
    ok "Hostname: $NEW_HOSTNAME"
}

setup_network_manager() {
    if [[ $OS_ID == ubuntu ]]; then
        # Ubuntu Server runs netplan/networkd. Add NetworkManager next to it for
        # Wi-Fi only (Ubuntu's package leaves eth0 to networkd, so SSH stays up).
        if netplan get wifis 2>/dev/null | grep -q "^${WIFI_IF}:"; then
            die "netplan configures ${WIFI_IF} under 'wifis:' (see /etc/netplan/).
  Remove that block, run 'sudo netplan apply', then run this again."
        fi
        apt_install network-manager
        systemctl enable --now --quiet NetworkManager.service
    fi
    [[ $(nmcli -t -f RUNNING general 2>/dev/null) == running ]] \
        || die "NetworkManager isn't running; it's needed for the event Wi-Fi."
}

setup_wifi_country() {
    # Raspberry Pi OS keeps Wi-Fi blocked until a country is set.
    if command -v raspi-config >/dev/null; then
        if [[ $(raspi-config nonint get_wifi_country 2>/dev/null | tr -d '[:space:]') != "$AP_COUNTRY" ]]; then
            raspi-config nonint do_wifi_country "$AP_COUNTRY"
        fi
    else
        apt_install iw rfkill
        write_file /etc/modprobe.d/race-hotspot-regdom.conf 0644 \
            <<<"options cfg80211 ieee80211_regdom=${AP_COUNTRY}" || true
        iw reg get | grep -q "country ${AP_COUNTRY}:" || iw reg set "$AP_COUNTRY"
        rfkill unblock wifi
    fi
    ok "Wi-Fi country $AP_COUNTRY"
}

setup_ap_profile() {
    local con=race-hotspot
    local keyfile="/etc/NetworkManager/system-connections/${con}.nmconnection"

    # Write the profile as a plain NetworkManager keyfile. On Ubuntu,
    # "nmcli connection add/modify" stores profiles through netplan, and netplan
    # turns a Wi-Fi access point into "shared" mode. That starts
    # NetworkManager's own dnsmasq on wlan0, which then blocks ours (port 53/67).
    local uuid=""
    [[ -f $keyfile ]] && uuid=$(sed -n 's/^uuid=//p' "$keyfile" | head -1)
    [[ -n $uuid ]] || uuid=$(cat /proc/sys/kernel/random/uuid)

    # Remove every other copy of the profile (e.g. a netplan-backed one from an
    # earlier install) plus NetworkManager's default "Hotspot" profile.
    local id other file
    while IFS=: read -r id other file; do
        [[ $id == "$con" || $id == Hotspot ]] || continue
        [[ $other == "$uuid" && $file == "$keyfile" ]] && continue
        nmcli connection delete "$other" >/dev/null
        info "Removed old Wi-Fi profile '$id' ($other)"
    done < <(nmcli -t -f NAME,UUID,FILENAME connection show 2>/dev/null)

    local security=""
    if [[ -n $AP_PASSPHRASE ]]; then
        security=$'\n[wifi-security]\nkey-mgmt=wpa-psk\nproto=rsn\npsk='"${AP_PASSPHRASE}"$'\n'
    fi

    write_file "$keyfile" 0600 <<EOF || true
# Managed by RC Race HQ install.sh (re-running it rewrites this).
# ipv4 is manual, not shared: dnsmasq.service does DHCP/DNS for the event Wi-Fi.
[connection]
id=${con}
uuid=${uuid}
type=wifi
interface-name=${WIFI_IF}
autoconnect=true
autoconnect-priority=100

[wifi]
mode=ap
ssid=${AP_SSID}
band=bg
channel=6
powersave=2
${security}
[ipv4]
method=manual
address1=${AP_ADDRESS}/${AP_PREFIX}

[ipv6]
method=disabled
EOF

    nmcli connection reload
    nmcli connection up "$con" >/dev/null

    [[ $(nmcli -g ipv4.method connection show "$con") == manual ]] \
        || die "The '$con' Wi-Fi profile isn't in manual mode (NetworkManager would run its own dnsmasq).
  Check: nmcli -f NAME,UUID,FILENAME connection show; ls /etc/netplan/"
    ok "Wi-Fi \"$AP_SSID\" ($([[ -n $AP_PASSPHRASE ]] && echo WPA2 || echo open)) on $WIFI_IF, ${AP_ADDRESS}"
}

setup_dnsmasq() {
    apt_install dnsmasq
    local conf
    conf=$(mktemp)
    cat >"$conf" <<EOF
# Managed by RC Race HQ install.sh. DHCP + DNS for the event Wi-Fi only.

# Only serve the event LAN; leave the Pi's own resolver alone.
interface=${WIFI_IF}
except-interface=lo
bind-dynamic

# DNS: http://${AP_HOSTNAME}/ answers locally, everything else goes upstream.
domain-needed
bogus-priv
cache-size=1000
domain=${AP_DOMAIN}
local=/${AP_DOMAIN}/
address=/${AP_HOSTNAME}/${AP_ADDRESS}
address=/${AP_HOSTNAME}.${AP_DOMAIN}/${AP_ADDRESS}
# local= too, so IPv6 lookups of the name aren't sent upstream (NXDOMAIN there).
local=/${AP_FQDN}/
address=/${AP_FQDN}/${AP_ADDRESS}

# DHCP
dhcp-authoritative
dhcp-range=${WIFI_IF},${AP_DHCP_START},${AP_DHCP_END},${AP_NETMASK},12h
dhcp-option=${WIFI_IF},option:router,${AP_ADDRESS}
dhcp-option=${WIFI_IF},option:dns-server,${AP_ADDRESS}
dhcp-option=${WIFI_IF},option:domain-search,${AP_DOMAIN}
EOF
    dnsmasq --test --conf-file="$conf" >/dev/null 2>&1 || { rm -f "$conf"; die "dnsmasq rejected its config"; }
    local changed=0
    write_file /etc/dnsmasq.d/race-dns.conf 0644 <"$conf" && changed=1 || true
    rm -f "$conf"

    # Check the whole config dnsmasq will load, not just our file: leftovers
    # in /etc/dnsmasq.conf or /etc/dnsmasq.d can clash with it.
    dnsmasq --test >/dev/null 2>&1 \
        || die "dnsmasq's full config is invalid: $(dnsmasq --test 2>&1 | tail -1)
  Check /etc/dnsmasq.conf and other files in /etc/dnsmasq.d/."

    # NetworkManager runs its own dnsmasq for "shared" profiles; it holds the
    # same ports, so ours can't start.
    if pgrep -f -- '--conf-file=/dev/null --no-hosts' >/dev/null; then
        die "NetworkManager is running its own dnsmasq (a Wi-Fi profile in 'shared' mode).
  Find it with: nmcli -f NAME,UUID,FILENAME connection show
  Delete that profile (and any /etc/netplan/90-NM-*.yaml for it), then run this again."
    fi

    systemctl enable --quiet dnsmasq.service
    local action=start
    [[ $changed -eq 1 ]] && action=restart
    if ! systemctl "$action" dnsmasq.service; then
        warn "dnsmasq didn't start. Its last log lines:"
        journalctl -u dnsmasq.service -n 15 --no-pager -o cat >&2 || true
        warn "What else is using the DNS/DHCP ports (53, 67):"
        ss -lnup '( sport = :53 or sport = :67 )' >&2 || true
        die "dnsmasq failed to start (details above)."
    fi
    ok "dnsmasq: DHCP ${AP_DHCP_START}-${AP_DHCP_END}, http://${AP_HOSTNAME}/ and http://${AP_FQDN}/ -> ${AP_ADDRESS}"
}

setup_portal_firewall() {
    # Forwarding so let-through phones can reach the internet over eth0.
    write_file /etc/sysctl.d/90-race-hotspot.conf 0644 <<'EOF' && sysctl --system >/dev/null || true
# Managed by RC Race HQ install.sh: event Wi-Fi clients -> eth0 NAT.
net.ipv4.ip_forward = 1
EOF

    # Own nftables table only; never touches the rest of the ruleset.
    local rules
    rules=$(mktemp)
    cat >"$rules" <<EOF
#!/usr/sbin/nft -f
# Managed by RC Race HQ install.sh. Loaded by race-portal-firewall.service.
table inet race_portal
delete table inet race_portal

table inet race_portal {
	# Phones that tapped Continue on the welcome page (added by race-portal).
	set allowed {
		type ipv4_addr
		flags timeout
	}

	# Not let through yet: send every plain-HTTP request to the portal.
	chain prerouting {
		type nat hook prerouting priority dstnat; policy accept;
		iifname "${WIFI_IF}" ip daddr != ${AP_ADDRESS} ip saddr != @allowed tcp dport 80 dnat ip to ${AP_ADDRESS}:${PORTAL_PORT}
	}

	# The open Wi-Fi only reaches DHCP, DNS and the portal on the Pi.
	chain input {
		type filter hook input priority filter; policy accept;
		iifname != "${WIFI_IF}" accept
		ct state established,related accept
		meta l4proto icmp accept
		tcp dport { 53, ${PORTAL_PORT} } accept
		udp dport { 53, 67 } accept
		drop
	}

	chain forward {
		type filter hook forward priority filter; policy accept;
		oifname "${WIFI_IF}" ct state established,related accept
		oifname "${WIFI_IF}" drop
		iifname "${WIFI_IF}" ip saddr @allowed oifname { "${WIRED_IF}" } accept
		# Fail fast (HTTPS etc.) instead of hanging until the portal is opened.
		iifname "${WIFI_IF}" meta l4proto tcp reject with tcp reset
		iifname "${WIFI_IF}" reject with icmpx type admin-prohibited
	}

	chain postrouting {
		type nat hook postrouting priority srcnat; policy accept;
		iifname "${WIFI_IF}" oifname { "${WIRED_IF}" } masquerade
	}
}
EOF
    nft -c -f "$rules" || { rm -f "$rules"; die "nftables rejected the portal ruleset"; }
    install -d -m 0755 /etc/race
    write_file /etc/race/race-portal.nft 0644 <"$rules" || true
    rm -f "$rules"

    write_file /etc/systemd/system/race-portal-firewall.service 0644 <<'EOF' || true
# Managed by RC Race HQ install.sh.
[Unit]
Description=Lap counter hotspot firewall (captive portal + NAT)
Before=network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/race/race-portal.nft
ExecStop=/usr/sbin/nft delete table inet race_portal

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --quiet race-portal-firewall.service
    systemctl restart race-portal-firewall.service
    ok "Firewall: Wi-Fi reaches only DHCP, DNS and the portal until let through"
}

# The portal serves the app on port 80: http://race/ on the event Wi-Fi and
# http://<hostname>.local/ on the wired side. With --no-ap it runs wired-only.
setup_portal() {
    local portal
    portal=$(mktemp)
    fetch_repo_file files/race-portal "$portal"
    install -o root -g root -m 0755 "$portal" /usr/local/sbin/race-portal
    rm -f "$portal"

    local requires="" caps="CAP_NET_BIND_SERVICE" families="AF_INET AF_UNIX"
    if [[ $WITH_AP -eq 1 ]]; then
        requires="Requires=race-portal-firewall.service"
        caps="CAP_NET_ADMIN CAP_NET_BIND_SERVICE"
        families="AF_INET AF_UNIX AF_NETLINK"
    fi

    write_file /etc/systemd/system/race-portal.service 0644 <<EOF || true
# Managed by RC Race HQ install.sh.
[Unit]
Description=Lap counter captive portal (http://${AP_HOSTNAME}/)
After=race-portal-firewall.service NetworkManager.service
${requires}

[Service]
Environment=PORTAL_GATEWAY=${AP_ADDRESS}
Environment=PORTAL_PREFIX=${AP_PREFIX}
Environment=PORTAL_LISTEN=0.0.0.0
Environment=PORTAL_PORT=${PORTAL_PORT}
Environment=PORTAL_HOSTNAME=${AP_HOSTNAME}
Environment=PORTAL_DOMAIN=${AP_DOMAIN}
Environment=PORTAL_FQDN=${AP_FQDN}
Environment=PORTAL_TIMEOUT=12h
Environment=PORTAL_APP_PORT=${APP_PORT}
Environment="PORTAL_TITLE=${AP_SSID}"
Environment=PORTAL_TV=$([[ $TV == off ]] && echo 0 || echo 1)
ExecStart=/usr/bin/python3 -I /usr/local/sbin/race-portal
Restart=always
RestartSec=2

DynamicUser=yes
AmbientCapabilities=${caps}
CapabilityBoundingSet=${caps}
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
RestrictAddressFamilies=${families}

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --quiet race-portal.service
    systemctl restart race-portal.service

    # Publish http://<hostname>.local/ on the wired side.
    apt_install avahi-daemon
    write_file /etc/avahi/services/race-web.service 0644 <<'EOF' || true
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<!-- Managed by RC Race HQ install.sh -->
<service-group>
  <name replace-wildcards="yes">RC Race HQ lap counter (%h)</name>
  <service>
    <type>_http._tcp</type>
    <port>80</port>
    <txt-record>path=/</txt-record>
  </service>
</service-group>
EOF
    systemctl enable --now --quiet avahi-daemon.service
    ok "Portal on :${PORTAL_PORT} -> app on :${APP_PORT}"
}

# --no-ap after an earlier install with the AP: take the Wi-Fi parts back out.
remove_ap() {
    local removed=0
    if command -v nmcli >/dev/null && nmcli -t -f NAME connection show 2>/dev/null | grep -qx race-hotspot; then
        nmcli connection delete race-hotspot >/dev/null; removed=1
    fi
    if [[ -f /etc/systemd/system/race-portal-firewall.service ]]; then
        systemctl disable --now --quiet race-portal-firewall.service || true
        rm -f /etc/systemd/system/race-portal-firewall.service /etc/race/race-portal.nft
        removed=1
    fi
    if [[ -f /etc/dnsmasq.d/race-dns.conf ]]; then
        rm -f /etc/dnsmasq.d/race-dns.conf
        systemctl disable --now --quiet dnsmasq.service || true
        removed=1
    fi
    rm -f /etc/sysctl.d/90-race-hotspot.conf
    systemctl daemon-reload
    if [[ $removed -eq 1 ]]; then ok "Removed the event Wi-Fi from an earlier install"; fi
    info "Event Wi-Fi skipped (--no-ap). $WIFI_IF is left as the OS set it up."
}

setup_network() {
    setup_hostname
    if [[ $WITH_AP -eq 1 ]]; then
        setup_network_manager
        setup_wifi_country
        setup_ap_profile
        setup_dnsmasq
        setup_portal_firewall
    else
        remove_ap
    fi
    setup_portal
}

# ════════════════════════════════════════════════════════════════════════════
#  5. Docker
# ════════════════════════════════════════════════════════════════════════════

setup_docker() {
    # Podman's "docker" stand-in and distro Docker packages clash with Docker's own.
    local pkg conflicts=()
    for pkg in podman-docker docker.io docker-doc docker-compose docker-compose-v2 containerd runc; do
        is_installed "$pkg" && conflicts+=("$pkg")
    done
    if [[ ${#conflicts[@]} -gt 0 ]]; then
        info "Removing packages that clash with Docker Engine: ${conflicts[*]}"
        apt_get remove -y "${conflicts[@]}" >/dev/null
    fi

    local url="https://download.docker.com/linux/${OS_ID}"

    # Docker's signing key, refused unless the fingerprint matches.
    local key
    key=$(mktemp)
    curl -fsSL --retry 3 "${url}/gpg" -o "$key"
    gpg --show-keys --with-colons "$key" 2>/dev/null | awk -F: '$1 == "fpr" {print $10}' \
        | grep -qx "$DOCKER_GPG_FINGERPRINT" \
        || { rm -f "$key"; die "Docker's apt key doesn't have the expected fingerprint. Not installing it."; }
    install -d -m 0755 /etc/apt/keyrings
    write_file /etc/apt/keyrings/docker.asc 0644 <"$key" && APT_UPDATED=0 || true
    rm -f "$key"

    # Brand-new OS releases can appear before Docker publishes a repo for them.
    local suite=$OS_CODENAME
    if ! curl -fsSI -m 15 "${url}/dists/${suite}/Release" >/dev/null 2>&1; then
        local fallback
        fallback=$([[ $OS_ID == ubuntu ]] && echo noble || echo trixie)
        warn "Docker has no '${suite}' repo yet; using '${fallback}' packages."
        suite=$fallback
    fi

    write_file /etc/apt/sources.list.d/docker.sources 0644 <<EOF && APT_UPDATED=0 || true
# Managed by RC Race HQ install.sh. Key fingerprint checked by the installer.
Types: deb
URIs: ${url}
Suites: ${suite}
Components: stable
Architectures: arm64
Signed-By: /etc/apt/keyrings/docker.asc
EOF
    apt_update
    apt_install docker-ce docker-ce-cli containerd.io docker-compose-plugin

    # Rotate container logs so a chatty container can't fill the SD card.
    local docker_restart=0
    write_file /etc/docker/daemon.json 0644 <<'EOF' && docker_restart=1 || true
{
  "log-driver": "local",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
    systemctl enable --now --quiet docker.service
    [[ $docker_restart -eq 0 ]] || systemctl restart docker.service
    ok "$(docker --version)"
}

# ════════════════════════════════════════════════════════════════════════════
#  6. App
# ════════════════════════════════════════════════════════════════════════════

RESOLVED_TAG=""; IMAGE_REF=""

# Anonymous pull token (or a login, for a private image).
registry_token() {
    local auth=()
    [[ -n ${GHCR_TOKEN:-} ]] && auth=(-u "${GHCR_USER:-token}:${GHCR_TOKEN}")
    curl -fsSL "${auth[@]}" \
        "https://${REGISTRY}/token?service=${REGISTRY}&scope=repository:${IMAGE_PATH}:pull" | jq -r .token
}

# GET a manifest or blob. Prints the body.
registry_get() {
    local token=$1 what=$2
    curl -fsSL -H "Authorization: Bearer ${token}" \
        -H 'Accept: application/vnd.oci.image.index.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
        -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
        "https://${REGISTRY}/v2/${IMAGE_PATH}/${what}"
}

# latest -> the exact build it points at today (sha-<7>), so the Pi never
# changes under you. Any other tag is just checked to exist.
resolve_tag() {
    local token manifest
    token=$(registry_token) || die "Can't get a pull token from ${REGISTRY}. Is the image public?"
    manifest=$(registry_get "$token" "manifests/${TAG}") \
        || die "Image tag '${TAG}' not found in ${IMAGE_REPO}."

    if [[ $TAG != latest ]]; then
        RESOLVED_TAG=$TAG
    else
        # A multi-arch index: use its arm64 entry.
        if jq -e '.manifests' >/dev/null <<<"$manifest"; then
            local digest
            digest=$(jq -r '.manifests[] | select(.platform.architecture == "arm64") | .digest' <<<"$manifest" | head -1)
            [[ -n $digest ]] || die "latest has no arm64 image."
            manifest=$(registry_get "$token" "manifests/${digest}")
        fi
        local config revision
        config=$(registry_get "$token" "blobs/$(jq -r .config.digest <<<"$manifest")")
        revision=$(jq -r '.config.Labels["org.opencontainers.image.revision"] // empty' <<<"$config")
        if [[ $revision =~ ^[0-9a-f]{7,40}$ ]] && registry_get "$token" "manifests/sha-${revision:0:7}" >/dev/null 2>&1; then
            RESOLVED_TAG="sha-${revision:0:7}"
        else
            die "Couldn't work out which build 'latest' is. Pass a tag instead, e.g. sha-1a2b3c4."
        fi
    fi
    IMAGE_REF="${IMAGE_REPO}:${RESOLVED_TAG}"
    ok "Image ${IMAGE_REF}$([[ $TAG == latest ]] && echo '  (latest today)')"
}

# ── Standalone license: updates window ──────────────────────────────────────
# A standalone license (RCRaceHQ-LapCounter docs/standalone-license.md)
# includes updates released up to its updatesUntil date. The app refuses to
# run standalone on a newer build; here we just don't move the Pi onto one.
# The file's signature isn't checked here (the app does that): this only
# reads the date to pick a build.
readonly LICENSE_FILE="${APP_DATA_DIR}/license.json"

# updatesUntil (YYYY-MM-DD) from this Pi's license file, or nothing.
license_updates_until() {
    [[ -f $LICENSE_FILE ]] || return 0
    local payload
    payload=$(jq -r '.payload // empty' "$LICENSE_FILE" 2>/dev/null) || return 0
    [[ -n $payload ]] || return 0
    payload=${payload//-/+}
    payload=${payload//_//}
    while (( ${#payload} % 4 )); do payload+="="; done
    base64 -d <<<"$payload" 2>/dev/null | jq -r '.updatesUntil // empty' 2>/dev/null \
        | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' || true
}

# Release date (YYYY-MM-DD) of a tag's arm64 build, from its
# org.opencontainers.image.created label. Nothing for older builds without it.
image_release_date() {
    local token=$1 tag=$2 manifest config
    manifest=$(registry_get "$token" "manifests/${tag}") || return 0
    if jq -e '.manifests' >/dev/null <<<"$manifest"; then
        local digest
        digest=$(jq -r '.manifests[] | select(.platform.architecture == "arm64") | .digest' <<<"$manifest" | head -1)
        [[ -n $digest ]] || return 0
        manifest=$(registry_get "$token" "manifests/${digest}") || return 0
    fi
    config=$(registry_get "$token" "blobs/$(jq -r .config.digest <<<"$manifest")") || return 0
    jq -r '.config.Labels["org.opencontainers.image.created"] // empty' <<<"$config" | cut -c1-10 \
        | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' || true
}

# The image this Pi runs now (from the last install's state file).
installed_image() {
    [[ -f $STATE_FILE ]] || return 0
    sed -n 's/^IMAGE=//p' "$STATE_FILE" | head -1
}

# Keep the installed build when the one we resolved is past the license's
# updates window.
check_license_updates() {
    local until released current token
    until=$(license_updates_until)
    [[ -n $until ]] || return 0
    if ! token=$(registry_token); then
        warn "Couldn't check the build's release date against the license."
        return 0
    fi
    released=$(image_release_date "$token" "$RESOLVED_TAG")
    if [[ -z $released ]]; then
        info "Standalone license: updates included until ${until}"
        return 0
    fi
    if [[ ! $released > $until ]]; then
        ok "Standalone license: this build (${released}) is within updates until ${until}"
        return 0
    fi
    if [[ $IGNORE_LICENSE_UPDATES -eq 1 ]]; then
        warn "This build (${released}) came out after the license's updates ended (${until})."
        warn "Installing anyway (--ignore-license-updates): standalone features stay off until you renew updates."
        return 0
    fi
    current=$(installed_image)
    if [[ $current == "$IMAGE_REF" ]]; then
        return 0
    fi
    if [[ -n $current ]]; then
        warn "This lap counter's license includes updates until ${until}, and the newest build came out ${released}."
        warn "Keeping the installed build (${current}). Renew updates on RC Race HQ (Account -> My licenses),"
        warn "press Refresh on the lap counter's license settings, then run the installer again."
        IMAGE_REF=$current
        RESOLVED_TAG=${current##*:}
        return 0
    fi
    die "This lap counter's license includes updates until ${until}, but build ${RESOLVED_TAG} came out ${released}.
  Install a build from before then (pass its tag, like sha-1a2b3c4), renew updates on RC Race HQ,
  or add --ignore-license-updates to install it without standalone features."
}

# Standalone license files can come on a USB stick: mount sticks read-only
# under /media/usb-<dev> (Raspberry Pi OS Lite doesn't on its own), where the
# web container can see them.
setup_usb_automount() {
    install -d -m 0755 /media
    if write_file /etc/udev/rules.d/90-lapcounter-usb.rules 0644 <<'RULES'
# Managed by RC Race HQ install.sh: mount USB sticks read-only for the lap
# counter's "Check USB stick" (standalone license files).
ACTION=="add", SUBSYSTEMS=="usb", SUBSYSTEM=="block", ENV{ID_FS_USAGE}=="filesystem", \
  RUN{program}+="/usr/bin/systemd-mount --no-block --automount=yes --collect --options=ro,nosuid,nodev,noexec $devnode /media/usb-%k"
RULES
    then
        udevadm control --reload-rules || true
    fi
}

# True if this Pi has sound devices and the image build has lapcounter.pa.
# Pulls the image so the check (and the compose start after it) use it.
pa_supported() {
    if [[ ! -d /dev/snd ]] || ! ls /dev/snd/pcmC* >/dev/null 2>&1; then
        warn "No sound devices (/dev/snd): the Pi's audio jack is off. Race audio still plays in a browser."
        return 1
    fi
    docker pull -q "$IMAGE_REF" >/dev/null || return 1
    if ! docker run --rm --network none --entrypoint python "$IMAGE_REF" -c 'import lapcounter.pa' >/dev/null 2>&1; then
        info "This build has no Pi audio jack support yet; race audio plays in a browser."
        return 1
    fi
}

setup_app() {
    resolve_tag
    check_license_updates
    setup_usb_automount

    # Private image only: same file `docker login` writes, root-only.
    if [[ -n ${GHCR_TOKEN:-} ]]; then
        install -d -m 0700 /root/.docker
        write_file /root/.docker/config.json 0600 <<EOF || true
{ "auths": { "${REGISTRY}": { "auth": "$(printf '%s:%s' "${GHCR_USER:-token}" "$GHCR_TOKEN" | base64 -w0)" } } }
EOF
    fi

    install -d -o root -g root -m 0755 "$APP_DIR"
    install -d -o "$APP_UID" -g "$APP_UID" -m 0750 "$APP_DATA_DIR"

    # The web container renames learned .rc4 files, so it joins that folder's group.
    [[ -d $RC4_DIR ]] || die "$RC4_DIR is missing; the openstint package should have created it."
    [[ $(( 8#$(stat -c %a "$RC4_DIR") & 8#020 )) -ne 0 ]] || die "$RC4_DIR isn't group-writable."
    local rc4_gid
    rc4_gid=$(stat -c %g "$RC4_DIR")

    # The Pi's audio jack (race audio page -> "Also play on the Pi's audio
    # jack"): a pa service with the sound devices, if this Pi has sound and
    # this build has pa (older builds don't).
    local pa_service=""
    if pa_supported; then
        local audio_gid
        audio_gid=$(getent group audio | cut -d: -f3)
        pa_service=$(cat <<PA
  # Plays race audio on the 3.5 mm jack and HDMI once it's switched on.
  pa:
    image: "${IMAGE_REF}"
    network_mode: host
    restart: unless-stopped
    command: ["python", "-m", "lapcounter.pa"]
    healthcheck:
      disable: true
    devices: ["/dev/snd:/dev/snd"]
    group_add: ["${audio_gid:-29}"]
    environment:
      LAPCOUNTER_DB: ${APP_DATA_DIR}/lapcounter.db
    volumes:
      - ${APP_DATA_DIR}:${APP_DATA_DIR}
PA
)
    fi

    write_file "${APP_DIR}/compose.yaml" 0644 <<EOF || true
# Managed by RC Race HQ install.sh (re-run it to change the image).
# Host networking: lapd reads the decoder on 127.0.0.1. web listens on
# 127.0.0.1:${APP_PORT} only; everyone uses port 80 (race-portal), which proxies to it.
name: lapcounter
services:
  web:
    image: "${IMAGE_REF}"
    network_mode: host
    restart: unless-stopped
    # Same as the image's CMD, but bound to the Pi itself (no outside :${APP_PORT}).
    command: ["gunicorn", "--worker-class", "gthread", "--workers", "2", "--threads", "16",
              "--bind", "127.0.0.1:${APP_PORT}", "--access-logfile", "-", "lapcounter.web:create_app()"]
    environment:
      LAPCOUNTER_DB: ${APP_DATA_DIR}/lapcounter.db
      LAPCOUNTER_DECODER_STALE_S: "5"
      OPENSTINT_RC4_DIR: "${RC4_DIR}"
      # Settings -> Link pairs this Pi with a track in RC Race HQ.
      RCRACEHQ_API_URL: "${RCRACEHQ_API_URL}"
      LAPCOUNTER_AP: "$([[ $WITH_AP -eq 1 ]] && echo on || echo off)"
    group_add: ["${rc4_gid}"]
    volumes:
      - ${APP_DATA_DIR}:${APP_DATA_DIR}
      - ${RC4_DIR}:${RC4_DIR}
      # USB sticks (standalone license files), read-only; rslave so sticks
      # plugged in after the start show up.
      - /media:/media:ro,rslave
  lapd:
    image: "${IMAGE_REF}"
    network_mode: host
    restart: unless-stopped
    command: ["python", "-m", "lapcounter.lapd"]
    healthcheck:
      disable: true
    environment:
      LAPCOUNTER_DB: ${APP_DATA_DIR}/lapcounter.db
      OPENSTINT_ZMQ: "tcp://127.0.0.1:${OPENSTINT_ZMQ_PORT}"
    volumes:
      - ${APP_DATA_DIR}:${APP_DATA_DIR}
  # Uploads learned transponders and results to RC Race HQ once paired.
  syncd:
    image: "${IMAGE_REF}"
    network_mode: host
    restart: unless-stopped
    command: ["python", "-m", "lapcounter.syncd"]
    healthcheck:
      disable: true
    environment:
      LAPCOUNTER_DB: ${APP_DATA_DIR}/lapcounter.db
      OPENSTINT_RC4_DIR: "${RC4_DIR}"
    volumes:
      - ${APP_DATA_DIR}:${APP_DATA_DIR}
      - ${RC4_DIR}:${RC4_DIR}:ro
${pa_service}
EOF
    if [[ -n $pa_service ]]; then ok "Pi audio jack ready (turn it on from the race audio page)"; fi

    info "Pulling and starting the app (first pull takes a few minutes)..."
    ( cd "$APP_DIR" && docker compose up -d --pull missing --remove-orphans --wait --wait-timeout 180 >/dev/null )
    ok "Containers: $(cd "$APP_DIR" && docker compose ps --format '{{.Service}}={{.State}}' | paste -sd ' ')"
    prune_old_app_images
}

# After an update the previous build's image stays on disk (about 0.5 GB), and
# two builds together filled an 8 GB card. Remove this app's images that no
# container (running or stopped) uses any more. Other images are never touched,
# and a failure here never fails the install.
prune_old_app_images() {
    local used id removed=0
    used=$(docker ps -aq | xargs -r docker inspect --format '{{.Image}}' 2>/dev/null) || return 0
    [[ -n $used ]] || return 0   # can't tell what's in use: keep everything
    while read -r id; do
        [[ -n $id ]] || continue
        grep -qF -- "$id" <<<"$used" && continue
        docker rmi "$id" >/dev/null 2>&1 && removed=$((removed + 1))
    done < <(docker images --no-trunc --format '{{.ID}}' "$IMAGE_REPO" 2>/dev/null | sort -u)
    docker image prune -f >/dev/null 2>&1 || true   # dangling layers only
    [[ $removed -eq 0 ]] || ok "Removed $removed old lap counter image(s) to free disk space"
    return 0
}

# ════════════════════════════════════════════════════════════════════════════
#  7. Status screen
# ════════════════════════════════════════════════════════════════════════════

# ── Small SPI LCD (--lcd) ───────────────────────────────────────────────────
# Both OSes read /boot/firmware/config.txt. Where the overlay file goes differs:
#   Raspberry Pi OS  /boot/firmware/overlays/
#   Ubuntu           /boot/firmware/current/overlays/ (A/B boot; a kernel
#                    update fills new/ and then swaps it in)
# So the file is kept in LCD_SHARE_DIR and copied into every overlays folder
# that exists, now and by a hook after each kernel/initramfs update.

LCD_REBOOT=0

lcd_boot_dir() {
    if [[ -f /boot/firmware/config.txt ]]; then echo /boot/firmware
    elif [[ -f /boot/config.txt ]]; then echo /boot
    else return 1
    fi
}

# Print the config.txt with our block removed and any other line that loads
# a 3.5" LCD overlay commented out (only one may own the SPI bus). With $2 set,
# append our block (under [all], so a [pi4]/[cm4] section can't hide it).
lcd_config_text() {
    local config=$1 block=${2:-}
    awk -v begin="$LCD_BEGIN" -v end="$LCD_END" '
        $0 == begin { skip = 1; next }
        $0 == end   { skip = 0; next }
        skip        { next }
        /^[[:space:]]*dtoverlay=(waveshare35[a-z]*|piscreen|tft35a)([,:].*)?[[:space:]]*$/ {
            print "#" $0 "   # disabled by RC Race HQ install.sh (--lcd)"; next
        }
        { print }
    ' "$config"
    [[ -z $block ]] || printf '%s\n' "$block"
}

lcd_overlay_dirs() {
    local boot=$1 d
    for d in "$boot/current/overlays" "$boot/new/overlays" "$boot/overlays"; do
        if [[ -d $d ]]; then echo "$d"; fi
    done
    return 0
}

readonly LCD_GUARD=/usr/local/sbin/lapcounter-lcd-overlay

# Copy our overlay(s) into every overlays folder that lacks them.
lcd_sync_overlays() {
    local boot=$1 f d
    for f in "$LCD_SHARE_DIR"/*.dtbo; do
        [[ -f $f ]] || continue
        while read -r d; do
            [[ -n $d ]] || continue
            cmp -s "$f" "$d/$(basename "$f")" || { cp -f "$f" "$d/"; LCD_REBOOT=1; }
        done < <(lcd_overlay_dirs "$boot")
    done
}

# One script, run three ways: after kernel installs, after initramfs
# updates, and at boot. At boot, if it had to put the overlay back and the
# LCD isn't up, it reboots once (the next boot finds nothing to copy).
lcd_install_guard() {
    local boot=$1
    write_file "$LCD_GUARD" 0755 <<EOF || true
#!/bin/sh
# Managed by RC Race HQ install.sh (--lcd). Kernel updates and Ubuntu's
# A/B boot swap can leave the boot partition without the LCD overlay.
copied=0
for f in ${LCD_SHARE_DIR}/*.dtbo; do
    [ -f "\$f" ] || continue
    for d in ${boot}/current/overlays ${boot}/new/overlays ${boot}/overlays; do
        [ -d "\$d" ] || continue
        cmp -s "\$f" "\$d/\$(basename "\$f")" && continue
        cp -f "\$f" "\$d/" && copied=1 && echo "restored \$(basename "\$f") in \$d"
    done
done
if [ "\$1" = "--boot" ] && [ \$copied -eq 1 ] && ! grep -qs '^fb_' /sys/class/graphics/fb*/name; then
    echo "LCD overlay was missing; rebooting once to load it"
    sync
    systemctl --no-block reboot
fi
exit 0
EOF
    local hook
    for hook in "/etc/kernel/postinst.d/$LCD_HOOK_NAME" "/etc/initramfs/post-update.d/$LCD_HOOK_NAME"; do
        [[ -d $(dirname "$hook") ]] || continue
        write_file "$hook" 0755 <<EOF || true
#!/bin/sh
exec $LCD_GUARD
EOF
    done
    write_file /etc/systemd/system/lapcounter-lcd-overlay.service 0644 <<EOF || true
[Unit]
Description=Put the lap counter LCD overlay back if an update removed it
After=local-fs.target
Before=lapcounter-status.service

[Service]
Type=oneshot
ExecStart=$LCD_GUARD --boot

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --quiet lapcounter-lcd-overlay.service || true
}

remove_lcd() {
    local boot config
    boot=$(lcd_boot_dir) || return 0
    config="$boot/config.txt"
    if grep -qxF "$LCD_BEGIN" "$config"; then
        lcd_config_text "$config" | write_file "$config" 0755 && LCD_REBOOT=1 || true
    fi
    if [[ -d $LCD_SHARE_DIR ]]; then
        local f d
        for f in "$LCD_SHARE_DIR"/*.dtbo; do
            [[ -f $f ]] || continue
            while read -r d; do rm -f "$d/$(basename "$f")"; done < <(lcd_overlay_dirs "$boot")
        done
        rm -rf "$LCD_SHARE_DIR"
    fi
    rm -f "/etc/kernel/postinst.d/$LCD_HOOK_NAME" "/etc/initramfs/post-update.d/$LCD_HOOK_NAME"
    if [[ -f /etc/systemd/system/lapcounter-lcd-overlay.service ]]; then
        systemctl disable --quiet lapcounter-lcd-overlay.service || true
        rm -f /etc/systemd/system/lapcounter-lcd-overlay.service
        systemctl daemon-reload
    fi
    rm -f "$LCD_GUARD"
    ok "LCD removed$([[ $LCD_REBOOT -eq 1 ]] && echo '; reboot to finish')"
}

setup_lcd() {
    case $LCD_MODEL in
        "")   if grep -qsxF "$LCD_BEGIN" "$(lcd_boot_dir 2>/dev/null)/config.txt"; then
                  info "LCD: keeping the one set up earlier (--lcd none removes it)"
                  # Older installs only had the kernel hook, which can miss
                  # Ubuntu's new/ -> current/ swap. Refresh the guard and put
                  # a missing overlay back.
                  lcd_install_guard "$(lcd_boot_dir)"
                  lcd_sync_overlays "$(lcd_boot_dir)"
              fi
              return 0 ;;
        none) remove_lcd; return 0 ;;
    esac

    lcd_profile "$LCD_MODEL"
    local boot config tmp dtbo
    boot=$(lcd_boot_dir) || die "No config.txt in /boot/firmware or /boot; is this a Raspberry Pi image?"
    config="$boot/config.txt"

    # 1. The overlay file, checked.
    dtbo="$LCD_SHARE_DIR/${LCD_OVERLAY}.dtbo"
    if ! { [[ -f $dtbo ]] && echo "$LCD_SHA256  $dtbo" | sha256sum -c --status; }; then
        tmp=$(mktemp)
        curl -fsSL --retry 3 --max-time 60 "$LCD_URL" -o "$tmp" \
            || { rm -f "$tmp"; die "Couldn't download the $LCD_MODEL overlay from $LCD_URL"; }
        echo "$LCD_SHA256  $tmp" | sha256sum -c --status \
            || { rm -f "$tmp"; die "The $LCD_MODEL overlay download doesn't match its checksum; not installing it."; }
        install -D -o root -g root -m 0644 "$tmp" "$dtbo"
        rm -f "$tmp"
    fi

    # 2. Copy it into every overlays folder, now, after kernel updates and
    #    at every boot (Ubuntu's A/B boot can swap new/ into current/ after
    #    the kernel hook has already run).
    lcd_install_guard "$boot"
    [[ -n $(lcd_overlay_dirs "$boot") ]] \
        || die "No overlays folder under $boot (looked for current/, new/ and overlays/)."
    lcd_sync_overlays "$boot"

    # 3. config.txt: SPI on and the overlay, in our own [all] block at the end.
    local block
    block=$(printf '%s\n[all]\ndtparam=spi=on\ndtoverlay=%s,rotate=%s\n%s' \
        "$LCD_BEGIN" "$LCD_OVERLAY" "$LCD_ROTATE" "$LCD_END")
    # Keep the original once, before the first change.
    [[ -f $config.lapcounter-bak ]] || cp -p "$config" "$config.lapcounter-bak"
    if lcd_config_text "$config" "$block" | write_file "$config" 0755; then
        LCD_REBOOT=1
    fi

    if [[ $LCD_REBOOT -eq 0 ]] && grep -qs '^fb_' /sys/class/graphics/fb*/name; then
        ok "LCD $LCD_MODEL (rotate $LCD_ROTATE) is on"
    else
        LCD_REBOOT=1
        ok "LCD $LCD_MODEL (rotate $LCD_ROTATE) set up; reboot to turn it on"
    fi
}

# The console (tty1), so an attached LCD or HDMI screen shows the wired
# IP, the event Wi-Fi, the race on track and any problems. tty1 has no login
# prompt while it runs; Alt+F2 still gives one.
setup_status_screen() {
    local unit=/etc/systemd/system/lapcounter-status.service
    if [[ $WITH_SCREEN -eq 0 ]]; then
        if [[ -f $unit ]]; then
            systemctl disable --now --quiet lapcounter-status.service || true
            rm -f "$unit" /usr/local/sbin/lapcounter-status
            systemctl daemon-reload
            systemctl start getty@tty1.service || true
        fi
        info "Status screen skipped (--no-screen)"
        return 0
    fi

    # With an LCD set up, give its driver time to load at boot so the
    # dashboard lands on the LCD and not on HDMI.
    local lcd_wait=0
    grep -qsxF "$LCD_BEGIN" "$(lcd_boot_dir 2>/dev/null)/config.txt" && lcd_wait=$LCD_WAIT_S

    # Pillow + fonts draw the colour dashboard (qrcode: its scan-me code); without a framebuffer the
    # script falls back to coloured console text.
    apt_install python3-pil python3-qrcode fonts-dejavu-core
    # The Stream Deck window is painted with SDL (Wayland), only with --rd-station.
    [[ $RD_STATION != on ]] || apt_install python3-pygame

    local script
    script=$(mktemp)
    fetch_repo_file files/lapcounter-status "$script"
    install -o root -g root -m 0755 "$script" /usr/local/sbin/lapcounter-status
    rm -f "$script"

    # --rd-station: no console. The touch UI is one window that the compositor puts on
    # the touchscreen's output; it runs as root to read the deck token.
    local unit_head unit_tty unit_env="" protect_home=yes
    if [[ $RD_STATION == on ]]; then
        local uid
        uid=$(id -u "$TARGET_USER")
        # ProtectHome=yes also hides /run/user, so the wait for the compositor's
        # Wayland socket below would always time out (exit 124).
        protect_home=no
        unit_head="After=network-online.target openstint.service race-portal.service ${RD_UNIT##*/}
BindsTo=${RD_UNIT##*/}
StartLimitIntervalSec=0"
        unit_env="Environment=STATUS_BACKEND=window
Environment=STATUS_DECK=on
Environment=STATUS_TOUCH=on
Environment=STATUS_DECK_TOKEN_FILE=${APP_DATA_DIR}/deck.token
Environment=SDL_VIDEODRIVER=wayland
Environment=XDG_RUNTIME_DIR=/run/user/${uid}
Environment=WAYLAND_DISPLAY=wayland-0
CPUWeight=50
Nice=5
TimeoutStartSec=infinity
ExecStartPre=/bin/sh -c 'until [ -S /run/user/${uid}/wayland-0 ]; do sleep 1; done'"
        unit_tty="StandardInput=null
StandardOutput=journal
StandardError=journal"
    else
        unit_head="After=network-online.target openstint.service race-portal.service getty@tty1.service
Conflicts=getty@tty1.service"
        unit_tty="StandardInput=null
StandardOutput=tty
StandardError=journal
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes"
    fi

    write_file "$unit" 0644 <<EOF || true
# Managed by RC Race HQ install.sh.
[Unit]
Description=Lap counter status screen$([[ $RD_STATION == on ]] && echo ' (touchscreen Stream Deck)' || echo ' (tty1)')
${unit_head}

[Service]
${unit_env}
Environment=STATUS_APP_PORT=${APP_PORT}
Environment=STATUS_WIRED_IF=${WIRED_IF}
Environment=STATUS_WIFI_IF=${WIFI_IF}
Environment=STATUS_STATE_FILE=${STATE_FILE}
Environment=STATUS_RACE_URL=http://${AP_FQDN}/
Environment=STATUS_LCD_WAIT=${lcd_wait}
ExecStart=/usr/bin/python3 -I /usr/local/sbin/lapcounter-status
${unit_tty}
Restart=always
RestartSec=3

NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=${protect_home}
PrivateTmp=yes
RestrictAddressFamilies=AF_INET AF_UNIX AF_NETLINK

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    # The status screen is optional and may still be waiting for the display
    # session. Enable it for boot and start it in the background; never fail
    # or hold up the install (or a nightly update) because of it.
    STATUS_SCREEN_START_FAILED=0
    if ! systemctl enable --quiet lapcounter-status.service; then
        STATUS_SCREEN_START_FAILED=1
    fi
    if ! systemctl --no-block restart lapcounter-status.service; then
        STATUS_SCREEN_START_FAILED=1
    fi
    local screen_warning
    screen_warning=$(status_screen_warning)
    if [[ -n $screen_warning ]]; then
        warn "$screen_warning"
    elif [[ $RD_STATION == on ]]; then
        ok "Touchscreen Stream Deck (Race tab) on the touchscreen"
    else
        ok "Status screen on the console (tty1)"
    fi
}

STATUS_SCREEN_START_FAILED=0
status_screen_warning() {
    [[ $WITH_SCREEN -eq 1 ]] || return 0
    local uid="" pending=0
    if [[ $STATUS_SCREEN_START_FAILED -eq 1 ]]; then
        pending=1
    elif [[ $RD_STATION == on ]]; then
        uid=$(id -u "$TARGET_USER" 2>/dev/null) || uid=""
        if [[ -z $uid || ! -S /run/user/$uid/wayland-0 ]]; then
            pending=1
        fi
    fi
    if [[ $pending -eq 1 ]]; then
        if [[ $RD_STATION == on ]]; then
            echo "Status screen didn't start yet; it will start automatically when the display session is up, or after a reboot. Logs: journalctl -u lapcounter-rd -u lapcounter-status -n 40"
        else
            echo "Status screen didn't start yet; it will try again after a reboot. Logs: journalctl -u lapcounter-status -n 40"
        fi
    fi
    return 0
}

# ════════════════════════════════════════════════════════════════════════════
#  Race Director station (--rd-station)
# ════════════════════════════════════════════════════════════════════════════
#
# One Pi, two screens. The main HDMI monitor runs labwc (a small Wayland
# compositor) with one full-screen Chromium on the web app; keyboard and mouse
# work as on any PC. The touchscreen shows lapcounter-status's own window (the
# Stream Deck + troubleshooting tabs), pinned to its output by labwc, and the
# touchscreen's input device is mapped to that output only, so taps never move
# the mouse cursor on the race monitor. Chromium and labwc run at low CPU
# priority; the decoder gets a boost. Without --rd-station none of this is
# installed (no browser, no compositor).

readonly RD_UNIT=/etc/systemd/system/lapcounter-rd.service
readonly RD_LAUNCHER=/usr/local/sbin/lapcounter-rd-launcher
readonly RD_CONFIG=/usr/local/sbin/lapcounter-rd-config
readonly RD_CONF=/etc/lapcounter-rd.conf
readonly RD_PAM=/etc/pam.d/lapcounter-rd
readonly RD_DROPIN_DIR=/etc/systemd/system/openstint.service.d
readonly RD_URL="http://localhost/"

remove_rd_station() {
    # Chromium policies are only for the station; drop them even if the unit is gone.
    rm -f /etc/chromium/policies/managed/lapcounter-rd.json \
          /etc/chromium-browser/policies/managed/lapcounter-rd.json
    [[ -f $RD_UNIT ]] || return 0
    systemctl disable --now --quiet lapcounter-rd.service || true
    rm -f "$RD_UNIT" "$RD_LAUNCHER" "$RD_CONFIG" "$RD_CONF" "$RD_PAM" "$RD_DROPIN_DIR/10-rd-priority.conf"
    rmdir "$RD_DROPIN_DIR" 2>/dev/null || true
    systemctl daemon-reload
    systemctl enable --quiet getty@tty1.service 2>/dev/null || true
    systemctl start getty@tty1.service 2>/dev/null || true
    info "Race Director station turned off (--no-rd-station). Its packages are left installed."
}

setup_rd_station() {
    if [[ $RD_STATION != on ]]; then
        remove_rd_station
        return 0
    fi

    if grep -qsE 'Raspberry Pi [1-3]( |$)|Zero' /proc/device-tree/model; then
        warn "--rd-station is meant for a Raspberry Pi 4 or newer; this one will struggle."
    fi

    apt_update
    # wlr-randr moves the touchscreen away from the main monitor (see the launcher).
    apt_install labwc wlr-randr fonts-dejavu-core
    if apt-cache show chromium >/dev/null 2>&1 && ! is_installed chromium-browser; then
        apt_install chromium
    else
        apt_install chromium-browser
    fi
    usermod -aG video,render,input,audio "$TARGET_USER"

    # No "Save password?" bubble and no address/card autofill popups. A managed
    # policy overrides whatever the existing profile already saved. Debian and
    # Raspberry Pi OS read /etc/chromium; older chromium-browser builds read
    # /etc/chromium-browser; Ubuntu's chromium snap bind-mounts /etc/chromium.
    local policy
    for policy in /etc/chromium/policies/managed/lapcounter-rd.json \
                  /etc/chromium-browser/policies/managed/lapcounter-rd.json; do
        write_file "$policy" 0644 <<'EOF' || true
{
  "PasswordManagerEnabled": false,
  "AutofillAddressEnabled": false,
  "AutofillCreditCardEnabled": false
  }
EOF
    done

    local changed=0

    # Which output is the touchscreen (empty = decided at each start).
    write_file "$RD_CONF" 0644 <<EOF && changed=1 || true
# Managed by RC Race HQ install.sh (--rd-station).
$([[ -n $RD_TOUCH_OUTPUT ]] && echo "TOUCH_OUTPUT=${RD_TOUCH_OUTPUT}")
EOF

    # Runs as root before labwc: finds the outputs and the touchscreen, writes
    # labwc's config for this boot.
    write_file "$RD_CONFIG" 0755 <<'EOF' && changed=1 || true
#!/bin/bash
# Managed by RC Race HQ install.sh (--rd-station). Usage: lapcounter-rd-config USER
# Writes ~USER/.config/labwc/rc.xml: the touchscreen's input device is mapped to
# the touchscreen's output only, the Stream Deck window goes full screen on that
# output, and Chromium goes on the main monitor.
user=$1
home=$(getent passwd "$user" | cut -d: -f6)
[[ -n $home ]] || exit 0
# Output name of a /sys/class/drm connector dir, e.g. card1-HDMI-A-1 -> HDMI-A-1.
drm_output_name() { local n=${1%/status}; n=${n##*/}; printf '%s\n' "${n#*-}"; }

# Pixel area of a connector's preferred mode (first line of its "modes" file),
# e.g. 800x480 -> 384000. Prints nothing if it can't be read.
drm_mode_area() {
    local mode w h
    mode=$(head -n1 "${1%/status}/modes" 2>/dev/null) || return 0
    [[ $mode =~ ^([0-9]+)x([0-9]+) ]] || return 0
    w=${BASH_REMATCH[1]} h=${BASH_REMATCH[2]}
    printf '%s\n' "$((w * h))"
    }

# Connected HDMI outputs, one "NAME AREA" line each (AREA empty if unknown).
connected_hdmi() {
    local s
    for s in /sys/class/drm/card*-HDMI-A-*/status; do
        [[ -r $s ]] && grep -qx connected "$s" || continue
        printf '%s %s\n' "$(drm_output_name "$s")" "$(drm_mode_area "$s")"
    done
    }

touch_out=$(sed -n 's/^TOUCH_OUTPUT=//p' /etc/lapcounter-rd.conf 2>/dev/null | tail -1)
if [[ -z $touch_out ]]; then
    for s in /sys/class/drm/card*-DSI-*/status; do
        if [[ -r $s ]] && grep -qx connected "$s"; then
            touch_out=$(drm_output_name "$s")
            break
        fi
    done
fi
if [[ -z $touch_out ]]; then
    # No DSI panel: with two HDMI screens (e.g. a BTT HDMI5 800x480 touchscreen
    # and a 2560x1080 monitor) the touchscreen is the smaller one. Fall back to
    # HDMI-A-2 unless exactly two HDMI screens are connected and both sizes
    # are known and different.
    touch_out=HDMI-A-2
    mapfile -t hdmi < <(connected_hdmi)
    if [[ ${#hdmi[@]} -eq 2 ]]; then
        read -r name_a area_a <<<"${hdmi[0]}"
        read -r name_b area_b <<<"${hdmi[1]}"
        if [[ $area_a =~ ^[0-9]+$ && $area_b =~ ^[0-9]+$ && $area_a -ne $area_b ]]; then
            if [[ $area_a -lt $area_b ]]; then touch_out=$name_a; else touch_out=$name_b; fi
        fi
    fi
fi
# The main monitor is the other connected HDMI output, else the other HDMI name.
main_out=""
while read -r name _; do
    [[ -n $name && $name != "$touch_out" ]] || continue
    main_out=$name
    break
done < <(connected_hdmi)
if [[ -z $main_out ]]; then
    main_out=HDMI-A-1
    [[ $touch_out != HDMI-A-1 ]] || main_out=HDMI-A-2
fi
esc() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }
tmp=$(mktemp)
{
    echo '<?xml version="1.0"?>'
    echo '<labwc_config>'
    while IFS= read -r name; do
        [[ -n $name ]] || continue
        printf '  <touch deviceName="%s" mapToOutput="%s" mouseEmulation="no"/>\n' "$(printf '%s' "$name" | esc)" "$touch_out"
    done < <(python3 -I /usr/local/sbin/lapcounter-status --touch-names 2>/dev/null)
    echo '  <windowRules>'
    # lapcounter-status already opens its window full screen (pygame.FULLSCREEN),
    # so ToggleFullscreen here would turn full screen back OFF and leave a title bar.
    echo '    <windowRule title="lapcounter-deck" serverDecoration="no">'
    echo "      <action name=\"MoveToOutput\" output=\"$touch_out\"/>"
    # Belt and braces for the title bar ("python"): drop decorations even if the
    # window is not full screen. Ignored by labwc versions without this action.
    echo '      <action name="SetDecorations" decorations="none"/>'
    echo "      <action name=\"FocusOutput\" output=\"$main_out\"/>"
    echo '    </windowRule>'
    # Any other window on this kiosk station gets no title bar either.
    echo '    <windowRule identifier="*" serverDecoration="no"/>'
    # Chromium --kiosk maps full screen, possibly at the touchscreen's size.
    # Leave full screen, move it to the main monitor, then make it full screen
    # again there, so it fills that monitor (labwc centres a full-screen window
    # that kept the smaller screen's size, which looked like a white box).
    # SetFullscreen only exists in very new labwc, so ToggleFullscreen is used.
    echo '    <windowRule identifier="*chromium*" serverDecoration="no">'
    echo '      <action name="ToggleFullscreen"/>'
    echo "      <action name=\"MoveToOutput\" output=\"$main_out\"/>"
    echo '      <action name="ToggleFullscreen"/>'
    echo "      <action name=\"FocusOutput\" output=\"$main_out\"/>"
    echo '      <action name="WarpCursor" to="window" x="center" y="center"/>'
    echo '    </windowRule>'
    echo '  </windowRules>'
    echo '</labwc_config>'
} >"$tmp"
install -D -o "$user" -g "$user" -m 0644 "$tmp" "$home/.config/labwc/rc.xml"
rm -f "$tmp"
# The launcher reads these to place the outputs (see lapcounter-rd-launcher).
tmp=$(mktemp)
printf 'MAIN_OUTPUT=%s\nTOUCH_OUTPUT=%s\n' "$main_out" "$touch_out" >"$tmp"
install -D -o "$user" -g "$user" -m 0644 "$tmp" "$home/.config/labwc/outputs.env"
rm -f "$tmp"
echo "lapcounter-rd-config: touchscreen output $touch_out, main monitor $main_out" >&2
EOF

    write_file "$RD_LAUNCHER" 0755 <<'EOF' && changed=1 || true
#!/bin/bash
# Managed by RC Race HQ install.sh (--rd-station). Runs inside labwc.
# Waits for the app, opens it full screen (keyboard and mouse work), and starts
# over if the app goes away and comes back. Exiting ends labwc; systemd
# starts it again.
# systemd's PATH has no /snap/bin, where Ubuntu's chromium snap lives.
export PATH="/snap/bin:$PATH"
url=$1
browser=$(command -v chromium || command -v chromium-browser)
# Keep the mouse pointer on the main monitor. Side by side, the two outputs
# share an edge and the pointer crosses onto the touchscreen. Placed far away,
# the touchscreen shares no edge with the main monitor, so the pointer stays
# there, while touches still go straight to the touchscreen (mapToOutput).
# Runs here, not in labwc's autostart, because labwc -s always runs this script.
if [[ -r ${HOME}/.config/labwc/outputs.env ]] && command -v wlr-randr >/dev/null 2>&1; then
    MAIN_OUTPUT="" TOUCH_OUTPUT=""
    . "${HOME}/.config/labwc/outputs.env"
    if [[ -n $MAIN_OUTPUT && -n $TOUCH_OUTPUT && $MAIN_OUTPUT != "$TOUCH_OUTPUT" ]]; then
        wlr-randr --output "$MAIN_OUTPUT" --pos 0,0 \
                  --output "$TOUCH_OUTPUT" --pos 10000,10000 >/dev/null 2>&1 || true
    fi
fi
up() { curl -fs -m 4 -o /dev/null "$url"; }
until up; do sleep 3; done
"$browser" --kiosk --noerrdialogs --disable-infobars \
    --disable-session-crashed-bubble --disable-features=Translate \
    --check-for-update-interval=31536000 --no-first-run \
    --ozone-platform=wayland --autoplay-policy=no-user-gesture-required \
    --user-data-dir="${HOME}/.config/lapcounter-rd-chromium" "$url" &
pid=$!
down=0
while kill -0 "$pid" 2>/dev/null; do
    sleep 5
    if up; then
        if [[ $down -ge 2 ]]; then kill "$pid"; exit 1; fi
        down=0
    else
        down=$((down + 1))
    fi
done
exit 1
EOF

    write_file "$RD_PAM" 0644 <<'EOF' && changed=1 || true
# Managed by RC Race HQ install.sh (--rd-station): login session for labwc.
auth     required pam_unix.so nullok
account  required pam_unix.so
session  required pam_unix.so
session  required pam_systemd.so
EOF

    # Low priority for the browser and compositor (CPUWeight is the share
    # under contention, Nice the scheduler priority); the decoder gets more.
    write_file "$RD_UNIT" 0644 <<EOF && changed=1 || true
# Managed by RC Race HQ install.sh (--rd-station).
[Unit]
Description=RC Race HQ Race Director station (labwc + Chromium on ${RD_URL})
After=systemd-user-sessions.service plymouth-quit-wait.service network-online.target openstint.service
Wants=network-online.target
Conflicts=getty@tty1.service

[Service]
User=${TARGET_USER}
PAMName=lapcounter-rd
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty1
UtmpMode=user
Nice=10
CPUWeight=20
Environment=PATH=/snap/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStartPre=+${RD_CONFIG} ${TARGET_USER}
ExecStart=/usr/bin/labwc -s "${RD_LAUNCHER} ${RD_URL}"
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

    write_file "$RD_DROPIN_DIR/10-rd-priority.conf" 0644 <<'EOF' && changed=1 || true
# Managed by RC Race HQ install.sh (--rd-station): decoding beats the browser.
[Service]
Nice=-5
CPUWeight=200
EOF

    # A desktop image's login screen would fight labwc for the screens.
    if systemctl is-enabled --quiet display-manager.service 2>/dev/null; then
        systemctl disable --quiet display-manager.service || true
        systemctl set-default multi-user.target >/dev/null
        warn "Turned off the desktop login screen; this Pi now boots straight to the race director page."
    fi
    local cmdline
    for cmdline in /boot/firmware/cmdline.txt /boot/cmdline.txt; do
        [[ -f $cmdline ]] || continue
        grep -qw 'consoleblank=0' "$cmdline" || sed -i '1s/$/ consoleblank=0/' "$cmdline"
        break
    done

    systemctl daemon-reload
    systemctl disable --quiet getty@tty1.service 2>/dev/null || true
    systemctl enable --quiet lapcounter-rd.service
    # A new decoder priority applies at its next start; no heat is on track now.
    if [[ $changed -eq 1 ]] && systemctl is-active --quiet openstint.service; then
        systemctl restart openstint.service || true
    fi
    # First run: the status service (installed next) pulls labwc up. On a re-run
    # with changes, restart it here (the status service follows via BindsTo).
    if [[ $changed -eq 1 ]] && systemctl is-active --quiet lapcounter-rd.service; then
        systemctl restart lapcounter-rd.service
    fi
    ok "Race Director station: main monitor -> ${RD_URL} (Chromium), touchscreen -> Stream Deck"
}

# ════════════════════════════════════════════════════════════════════════════
#  Troubleshooting desktop (--rd-station, Ctrl+Alt+F2)
# ════════════════════════════════════════════════════════════════════════════
#
# A simple desktop on tty2 for someone who isn't technical: big buttons for a
# web browser, files, a terminal, the lap counter app and its diagnostics,
# restarting the app, rebooting, shutting down and going back to the race
# screen. It is a second labwc on tty2 with its own config directory and its
# own XDG_RUNTIME_DIR, so its Wayland socket never takes wayland-0, which
# lapcounter-status connects to. Both compositors share seat0 through logind;
# only the VT on screen owns the displays, so Ctrl+Alt+F1 / F2 swap which one
# is shown. On by default with --rd-station; --no-troubleshoot-desktop turns it
# off (saved, so re-runs and nightly updates keep the choice).

readonly TS_UNIT=/etc/systemd/system/lapcounter-troubleshoot.service
readonly TS_START=/usr/local/sbin/lapcounter-troubleshoot-start
readonly TS_SESSION=/usr/local/sbin/lapcounter-troubleshoot-session
readonly TS_MENU=/usr/local/sbin/lapcounter-troubleshoot-menu
readonly TS_ACTION=/usr/local/sbin/lapcounter-troubleshoot-action
readonly TS_CONF_DIR=/etc/lapcounter-troubleshoot/labwc
readonly TS_PAM=/etc/pam.d/lapcounter-troubleshoot
readonly TS_SUDOERS=/etc/sudoers.d/lapcounter-troubleshoot
TS_WARNING=""         # set when the optional desktop couldn't be set up

remove_troubleshoot_desktop() {
    [[ -f $TS_UNIT || -f $TS_MENU ]] || return 0
    systemctl disable --now --quiet lapcounter-troubleshoot.service 2>/dev/null || true
    rm -f "$TS_UNIT" "$TS_START" "$TS_SESSION" "$TS_MENU" "$TS_ACTION" "$TS_PAM" "$TS_SUDOERS"
    rm -rf /etc/lapcounter-troubleshoot
    systemctl daemon-reload || true
    systemctl enable --quiet getty@tty2.service 2>/dev/null || true
    systemctl start --no-block getty@tty2.service 2>/dev/null || true
    info "Troubleshooting desktop turned off. Ctrl+Alt+F2 is a text login again. Its packages are left installed."
}

setup_troubleshoot_desktop() {
    if [[ $RD_STATION != on || $TROUBLESHOOT_DESKTOP != on ]]; then
        remove_troubleshoot_desktop
        return 0
    fi
    if ! setup_troubleshoot_desktop_files; then
        TS_WARNING="The troubleshooting desktop (Ctrl+Alt+F2) couldn't be set up; the race director screen is unaffected. See $LOG_FILE."
        warn "$TS_WARNING"
        systemctl enable --quiet getty@tty2.service 2>/dev/null || true
    fi
    return 0
}

setup_troubleshoot_desktop_files() {
    local changed=0 f tmp

    apt_update || return 1
    # pcmanfm: Files. foot: terminal. Both small; no desktop environment.
    apt_install --no-install-recommends pcmanfm foot || return 1
    command -v labwc >/dev/null 2>&1 || apt_install labwc || return 1

    local -a ts_files=(
        "lapcounter-troubleshoot-session:$TS_SESSION"
        "lapcounter-troubleshoot-menu:$TS_MENU"
        "lapcounter-troubleshoot-action:$TS_ACTION"
    )
    local dest
    for f in "${ts_files[@]}"; do
        dest=${f#*:}
        tmp=$(mktemp)
        fetch_repo_file "files/${f%%:*}" "$tmp" || { rm -f "$tmp"; return 1; }
        install -o root -g root -m 0755 "$tmp" "$dest" || { rm -f "$tmp"; return 1; }
        rm -f "$tmp"
    done

    # Its own labwc config: never the race director's ~/.config/labwc/rc.xml,
    # which pins the touchscreen. Windows here get normal title bars so they
    # can be closed; the menu itself has none.
    write_file "$TS_CONF_DIR/rc.xml" 0644 <<'EOF' && changed=1 || true
<?xml version="1.0"?>
<!-- Managed by RC Race HQ install.sh (troubleshooting desktop on tty2). -->
<labwc_config>
  <windowRules>
    <windowRule title="lapcounter-troubleshoot" serverDecoration="no"/>
  </windowRules>
</labwc_config>
EOF

    # Separate runtime dir: labwc then creates its socket at
    # /run/user/<uid>/lapcounter-troubleshoot/wayland-0 instead of
    # /run/user/<uid>/wayland-0, which the Stream Deck window uses.
    write_file "$TS_START" 0755 <<'EOF' && changed=1 || true
#!/bin/bash
# Managed by RC Race HQ install.sh (troubleshooting desktop on tty2).
set -u
base=/run/user/$(id -u)
for _ in $(seq 1 60); do
    [[ -d $base ]] && break
    sleep 1
done
export XDG_RUNTIME_DIR="$base/lapcounter-troubleshoot"
mkdir -p "$XDG_RUNTIME_DIR" && chmod 0700 "$XDG_RUNTIME_DIR"
unset WAYLAND_DISPLAY DISPLAY
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=labwc
exec /usr/bin/labwc -C /etc/lapcounter-troubleshoot/labwc -s /usr/local/sbin/lapcounter-troubleshoot-session
EOF

    write_file "$TS_PAM" 0644 <<'EOF' && changed=1 || true
# Managed by RC Race HQ install.sh (troubleshooting desktop on tty2).
auth     required pam_unix.so nullok
account  required pam_unix.so
session  required pam_unix.so
session  required pam_systemd.so
EOF

    # Only the four fixed actions, only for the Pi user, no password.
    local sudoers_tmp
    sudoers_tmp=$(mktemp)
    cat >"$sudoers_tmp" <<EOF
# Managed by RC Race HQ install.sh (troubleshooting desktop on tty2).
${TARGET_USER} ALL=(root) NOPASSWD: ${TS_ACTION} restart-app, ${TS_ACTION} reboot, ${TS_ACTION} poweroff, ${TS_ACTION} race-screen
EOF
    chmod 0440 "$sudoers_tmp"
    if ! visudo -cf "$sudoers_tmp" >/dev/null 2>&1; then
        rm -f "$sudoers_tmp"
        return 1
    fi
    if ! cmp -s "$sudoers_tmp" "$TS_SUDOERS"; then
        install -o root -g root -m 0440 "$sudoers_tmp" "$TS_SUDOERS" || { rm -f "$sudoers_tmp"; return 1; }
        changed=1
    fi
    rm -f "$sudoers_tmp"

    write_file "$TS_UNIT" 0644 <<EOF && changed=1 || true
# Managed by RC Race HQ install.sh (troubleshooting desktop on tty2).
[Unit]
Description=RC Race HQ troubleshooting desktop (labwc on tty2, Ctrl+Alt+F2)
After=systemd-user-sessions.service plymouth-quit-wait.service lapcounter-rd.service
Conflicts=getty@tty2.service

[Service]
User=${TARGET_USER}
PAMName=lapcounter-troubleshoot
TTYPath=/dev/tty2
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty2
UtmpMode=user
Nice=15
CPUWeight=10
Environment=PATH=/snap/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=${TS_START}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload || return 1
    systemctl disable --quiet getty@tty2.service 2>/dev/null || true
    systemctl stop --no-block getty@tty2.service 2>/dev/null || true
    systemctl enable --quiet lapcounter-troubleshoot.service || return 1
    if [[ $changed -eq 1 ]] || ! systemctl is-active --quiet lapcounter-troubleshoot.service; then
        # Don't wait on the display; a failure here must not fail the install.
        systemctl restart --no-block lapcounter-troubleshoot.service || return 1
    fi
    ok "Troubleshooting desktop on Ctrl+Alt+F2 (Ctrl+Alt+F1 returns to the race screen)"
}

setup_decoder_control() {
    # The app runs in containers; this host service starts and stops the SDR to
    # match Settings -> Decoder. Keep OpenStint installed so ticking SDR works
    # without running the installer again.
    local helper
    helper=$(mktemp)
    if fetch_repo_file files/lapcounter-decoder-control "$helper"; then
        install -o root -g root -m 0755 "$helper" /usr/local/sbin/lapcounter-decoder-control
        rm -f "$helper"
    else
        rm -f "$helper"
        warn "Couldn't install decoder control; the SDR decoder keeps running as before."
        return 0
    fi
    write_file /etc/systemd/system/lapcounter-decoder-control.service 0644 <<EOF || true
[Unit]
Description=RC Race HQ: run the SDR decoder only when it is enabled
After=docker.service network-online.target

[Service]
Type=simple
Environment=LAPCOUNTER_APP_PORT=${APP_PORT}
ExecStart=/usr/bin/python3 -I /usr/local/sbin/lapcounter-decoder-control
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    if systemctl enable --quiet lapcounter-decoder-control.service &&
       systemctl restart lapcounter-decoder-control.service &&
       /usr/bin/python3 -I /usr/local/sbin/lapcounter-decoder-control --once >/dev/null; then
        ok "SDR decoder follows Settings -> Decoder"
    else
        warn "Decoder control isn't running. Logs: journalctl -u lapcounter-decoder-control -n 30"
    fi
}

setup_backup_usb() {
    # Settings -> Backup keeps nightly backups in the data folder. This host
    # service copies them to a USB stick an admin chose on Settings -> Backup (sticks are
    # mounted read-only for the app). Optional: the app works without it.
    local helper
    helper=$(mktemp)
    if fetch_repo_file files/lapcounter-backup-usb "$helper"; then
        if ! install -o root -g root -m 0755 "$helper" /usr/local/sbin/lapcounter-backup-usb; then
            rm -f "$helper"
            warn "Couldn't install USB backup copies; backups still work on the lap counter itself."
            return 0
        fi
        rm -f "$helper"
    else
        rm -f "$helper"
        warn "Couldn't install USB backup copies; backups still work on the lap counter itself."
        return 0
    fi
    write_file /etc/systemd/system/lapcounter-backup-usb.service 0644 <<EOF || true
[Unit]
Description=RC Race HQ: copy lap counter backups to a USB stick
After=local-fs.target

[Service]
Type=simple
Environment=LAPCOUNTER_DATA_DIR=${APP_DATA_DIR}
ExecStart=/usr/bin/python3 -I /usr/local/sbin/lapcounter-backup-usb
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    if systemctl enable --quiet lapcounter-backup-usb.service &&
       systemctl restart lapcounter-backup-usb.service; then
        ok "USB backup copies are ready (off until turned on for a stick in Settings -> Backup)"
    else
        warn "USB backup copies aren't running. Logs: journalctl -u lapcounter-backup-usb -n 30"
    fi
}

# ════════════════════════════════════════════════════════════════════════════
#  8. Check
# ════════════════════════════════════════════════════════════════════════════

check_result() {
    local failed=0

    for _ in {1..20}; do
        curl -fsS -m 3 -o /dev/null "http://127.0.0.1:${APP_PORT}/healthz" && break
        sleep 3
    done
    if curl -fsS -m 3 -o /dev/null "http://127.0.0.1:${APP_PORT}/healthz"; then
        ok "App answers on 127.0.0.1:${APP_PORT} (Pi only)"
    else
        warn "App isn't answering on :${APP_PORT}. Logs: cd ${APP_DIR} && sudo docker compose logs web"
        failed=1
    fi

    if curl -sS -m 3 -o /dev/null "http://127.0.0.1:${PORTAL_PORT}/"; then
        ok "Portal answers on :${PORTAL_PORT}"
    else
        warn "Portal isn't answering on :${PORTAL_PORT}. Logs: journalctl -u race-portal -n 30"
        failed=1
    fi

    if systemctl is-active --quiet openstint.service; then
        ok "Decoder running"
    elif [[ -x /usr/local/sbin/lapcounter-decoder-control ]] &&
         [[ $(curl -fsS -m 3 "http://127.0.0.1:${APP_PORT}/api/live" 2>/dev/null | jq -r '.decoder.source // empty' 2>/dev/null || true) == mylaps ]]; then
        ok "SDR decoder stopped: Settings uses MyLaps only"
    else
        warn "Decoder isn't running. Logs: journalctl -u openstint -n 30"
        failed=1
    fi

    local lcd_state=none boot
    if boot=$(lcd_boot_dir) && grep -qsxF "$LCD_BEGIN" "$boot/config.txt"; then
        lcd_state=$(awk -v b="$LCD_BEGIN" -v e="$LCD_END" \
            '$0 == b {in_ = 1} $0 == e {in_ = 0} in_ && sub(/^dtoverlay=/, "") {print}' "$boot/config.txt")
    fi

    write_file "$STATE_FILE" 0644 <<EOF || true
# Written by RC Race HQ install.sh on $(date -Is). For reference only.
IMAGE=${IMAGE_REF}
REQUESTED_TAG=${TAG}
EVENT_WIFI=$([[ $WITH_AP -eq 1 ]] && echo on || echo off)
SSID=${AP_SSID}
COUNTRY=${AP_COUNTRY}
SCREEN=$([[ $WITH_SCREEN -eq 1 ]] && echo on || echo off)
RD_STATION=${RD_STATION}
RD_TOUCH_OUTPUT=${RD_TOUCH_OUTPUT}
TROUBLESHOOT_DESKTOP=${TROUBLESHOOT_DESKTOP}
USER=${TARGET_USER}
INSTALL_REF=${INSTALL_REF}
LCD=${lcd_state}
TV=${TV}
RCRACEHQ_API_URL=${RCRACEHQ_API_URL}
EOF
    return $failed
}

print_summary() {
    local host wired_ip
    host=$(hostname)
    wired_ip=$(ip -4 -o addr show "$WIRED_IF" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)

    printf '\n%s== Lap counter installed ==%s\n' "$C_BOLD$C_GREEN" "$C_OFF"
    printf '  Image:        %s\n' "$IMAGE_REF"
    printf '  Wired side:   http://%s.local/   (or http://%s/)\n' "$host" "${wired_ip:-<pi address>}"
    if [[ $WITH_AP -eq 1 ]]; then
        printf '  Event Wi-Fi:  join "%s", then open http://%s/  (/checkin, /kiosk)\n' "$AP_SSID" "$AP_FQDN"
        if [[ $TV != off ]]; then
            printf '  TV screens:   http://%s/tv, or a display Pi:  ... | sudo bash -s -- --display\n' "$AP_ADDRESS"
        fi
    fi
    if [[ $RD_STATION == on ]]; then
        printf '  RD station:   main HDMI monitor shows %s (keyboard + mouse); the touchscreen is the Stream Deck\n' "$RD_URL"
        printf '                Logs: journalctl -u lapcounter-rd -u lapcounter-status -f\n'
        if [[ $TROUBLESHOOT_DESKTOP == on ]]; then
            printf '  Troubleshoot: Ctrl+Alt+F2 opens the troubleshooting desktop (big buttons); Ctrl+Alt+F1 goes back to the race screen\n'
            printf '                Ctrl+Alt+F3 is a text terminal. Turn the desktop off with --no-troubleshoot-desktop\n'
        else
            printf '  Troubleshoot: desktop off (--no-troubleshoot-desktop); Ctrl+Alt+F2 and F3 are text logins\n'
        fi
    fi
    if [[ -n $TS_WARNING ]]; then
        printf '  %s! %s%s\n' "$C_YELLOW" "$TS_WARNING" "$C_OFF"
    fi
    printf '  RC Race HQ:   %s  (%s)\n' "$(api_env_name "$RCRACEHQ_API_URL")" "$RCRACEHQ_API_URL"
    if [[ $API_URL_SWITCHED -eq 1 ]]; then
        printf '  %s! Switched from %s.%s Link this Pi again: open the app -> Settings -> Link.\n' \
            "$C_BOLD$C_YELLOW" "$API_URL_BEFORE" "$C_OFF"
        printf '                Pairing and certificates belong to one RC Race HQ environment.\n'
    fi
    printf '  Pair a club:  open the app -> Settings -> Link, enter the code from RC Race HQ\n'
    printf '  Learn a car:  openstint-learn <transponder number>\n'
    printf '\n'
    printf '  Decoder log:  journalctl -u openstint -f   (an "S" line every second)\n'
    printf '  App logs:     cd %s && sudo docker compose logs -f\n' "$APP_DIR"
    printf '  Update:       run the installer again (same command) for the newest build\n'
    printf '\n  Log out and back in once so %s can edit learned transponder files.\n' "$TARGET_USER"
    if [[ $LCD_REBOOT -eq 1 ]]; then
        printf '\n  %sReboot to finish the LCD:%s  sudo reboot\n' "$C_BOLD$C_YELLOW" "$C_OFF"
    fi
    if [[ $WITH_SCREEN -eq 1 ]]; then
        local screen_warning screen_state
        screen_warning=$(status_screen_warning)
        # The restart is asynchronous, so a later failure only shows up here.
        if [[ -z $screen_warning ]]; then
            screen_state=$(systemctl is-active lapcounter-status.service 2>/dev/null) || true
            if [[ $screen_state == failed ]]; then
                screen_warning="Status screen didn't start yet; it will try again automatically or after a reboot. Logs: journalctl -u lapcounter-status -n 40"
            fi
        fi
        if [[ -n $screen_warning ]]; then
            printf '\n  %sWarning:%s %s\n' "$C_BOLD$C_YELLOW" "$C_OFF" "$screen_warning"
        fi
    fi
    return 0
}

# ════════════════════════════════════════════════════════════════════════════
#  TV display Pi (--display)
# ════════════════════════════════════════════════════════════════════════════
#
# A second Pi plugged into a TV: it joins the event Wi-Fi and boots straight to
# the lap counter's /tv page, full screen, with sound allowed (no "tap once").
# cage is a one-window Wayland compositor: no desktop, nothing to close.

readonly TV_UNIT=/etc/systemd/system/lapcounter-tv.service
readonly TV_LAUNCHER=/usr/local/sbin/lapcounter-tv

check_display_platform() {
    case $(uname -m) in
        aarch64|armv7l) ;;
        *) die "A TV display needs a Raspberry Pi OS install (arm64 or armhf). This one is $(uname -m)." ;;
    esac
    # shellcheck source=/dev/null
    . /etc/os-release
    OS_ID=${ID:-}
    OS_VERSION=${VERSION_ID:-0}
    case $OS_ID in
        debian|raspbian)
            [[ ${OS_VERSION%%.*} -ge 12 ]] \
                || die "Raspberry Pi OS / Debian $OS_VERSION is too old. Use Bookworm (12) or newer."
            OS_ID=debian ;;
        ubuntu) ;;
        *) die "Unsupported OS '${PRETTY_NAME:-$OS_ID}'. Use Raspberry Pi OS Bookworm or Trixie." ;;
    esac
    ok "${PRETTY_NAME:-$OS_ID $OS_VERSION} on $(uname -m)"

    if [[ -d $APP_DIR || -f /etc/systemd/system/race-portal.service ]]; then
        die "This Pi is set up as a lap counter. A TV display needs its own Pi
  (the lap counter's own HDMI already shows the race on its status screen)."
    fi
    curl -sS -m 10 -o /dev/null https://deb.debian.org/ 2>/dev/null \
        || die "No internet. A display Pi downloads its browser once, so set it up on
  your home network (wired or Wi-Fi) first; it joins the event Wi-Fi by itself later."
    ok "Internet is up"
}

install_display_packages() {
    apt_update
    apt_install ca-certificates curl cage fonts-dejavu-core network-manager
    if apt-cache show chromium >/dev/null 2>&1 && ! is_installed chromium-browser; then
        apt_install chromium
    else
        apt_install chromium-browser
    fi
    systemctl enable --now --quiet NetworkManager.service
    ok "cage + Chromium"
}

# Join the event Wi-Fi whenever it's in range: a saved profile with a higher
# priority than home Wi-Fi. It isn't brought up now, so SSH over Wi-Fi stays up.
setup_display_wifi() {
    if [[ $WITH_AP -eq 0 ]]; then
        if nmcli -t -f NAME connection show 2>/dev/null | grep -qx "$DISPLAY_CON"; then
            nmcli connection delete "$DISPLAY_CON" >/dev/null
        fi
        info "Not joining the event Wi-Fi (--no-ap); using this Pi's own network."
        return 0
    fi
    setup_wifi_country
    local sec=()
    if [[ -n $AP_PASSPHRASE ]]; then
        sec=(wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$AP_PASSPHRASE")
    fi
    nmcli connection delete "$DISPLAY_CON" >/dev/null 2>&1 || true
    nmcli connection add type wifi ifname "$WIFI_IF" con-name "$DISPLAY_CON" ssid "$AP_SSID" \
        connection.autoconnect yes connection.autoconnect-priority 100 \
        ipv4.method auto ipv6.method ignore "${sec[@]}" >/dev/null
    ok "Joins \"$AP_SSID\" by itself whenever it's in range"
}

setup_display_kiosk() {
    local url="http://${TV_HOST}/tv"

    write_file "$TV_LAUNCHER" 0755 <<'EOF' || true
#!/bin/bash
# Managed by RC Race HQ install.sh (--display). Runs inside cage.
# Waits for the lap counter, opens its TV page full screen, and starts over if
# the lap counter goes away and comes back (so the screen never sticks on an
# error page). Exiting ends cage; systemd starts it again.
url=$1
browser=$(command -v chromium || command -v chromium-browser)
up() { curl -fs -m 4 -o /dev/null "$url"; }
until up; do sleep 3; done
"$browser" --kiosk --incognito --noerrdialogs --disable-infobars \
    --disable-session-crashed-bubble --disable-features=Translate \
    --check-for-update-interval=31536000 --no-first-run \
    --ozone-platform=wayland --autoplay-policy=no-user-gesture-required \
    --user-data-dir="${XDG_RUNTIME_DIR:-/tmp}/lapcounter-tv" "$url" &
pid=$!
down=0
while kill -0 "$pid" 2>/dev/null; do
    sleep 5
    if up; then
        if [[ $down -ge 2 ]]; then kill "$pid"; exit 1; fi
        down=0
    else
        down=$((down + 1))
    fi
done
exit 1
EOF

    write_file /etc/pam.d/lapcounter-tv 0644 <<'EOF' || true
# Managed by RC Race HQ install.sh: login session for the TV display (cage).
auth     required pam_unix.so nullok
account  required pam_unix.so
session  required pam_unix.so
session  required pam_systemd.so
EOF

    usermod -aG video,render,input,audio "$TARGET_USER"

    write_file "$TV_UNIT" 0644 <<EOF || true
# Managed by RC Race HQ install.sh (--display).
[Unit]
Description=RC Race HQ TV display (${url})
After=systemd-user-sessions.service plymouth-quit-wait.service network-online.target
Wants=network-online.target
Conflicts=getty@tty1.service

[Service]
User=${TARGET_USER}
PAMName=lapcounter-tv
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty1
UtmpMode=user
ExecStart=/usr/bin/cage -d -s -- ${TV_LAUNCHER} ${url}
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

    # A desktop image's login screen would fight cage for the HDMI output.
    if systemctl is-enabled --quiet display-manager.service 2>/dev/null; then
        systemctl disable --quiet display-manager.service || true
        systemctl set-default multi-user.target >/dev/null
        warn "Turned off the desktop login screen; this Pi now boots straight to the TV page."
    fi

    # No console blanking (cage itself never blanks the screen).
    local cmdline
    for cmdline in /boot/firmware/cmdline.txt /boot/cmdline.txt; do
        [[ -f $cmdline ]] || continue
        grep -qw 'consoleblank=0' "$cmdline" || sed -i '1s/$/ consoleblank=0/' "$cmdline"
        break
    done

    systemctl daemon-reload
    systemctl disable --quiet getty@tty1.service 2>/dev/null || true
    systemctl enable --quiet lapcounter-tv.service
    systemctl restart lapcounter-tv.service
    ok "Boots full screen to ${url}, sound on"

    write_file "$DISPLAY_STATE_FILE" 0644 <<EOF || true
# Written by RC Race HQ install.sh on $(date -Is). Marks this Pi as a TV display.
TV_HOST=${TV_HOST}
EVENT_WIFI=$([[ $WITH_AP -eq 1 ]] && echo "$AP_SSID" || echo off)
INSTALL_REF=${INSTALL_REF}
EOF
}

display_main() {
    step "Checks (TV display)"
    check_user
    touch "$LOG_FILE" && chmod 0640 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
    printf '\n--- %s  install.sh %s ---\n' "$(date -Is)" "$*" >>"$LOG_FILE"
    check_display_platform
    check_apt

    step "Packages"
    install_display_packages

    step "Event Wi-Fi"
    setup_display_wifi

    step "TV page"
    setup_display_kiosk

    printf '\n%s== TV display set up ==%s\n' "$C_BOLD$C_GREEN" "$C_OFF"
    printf '  Shows:     http://%s/tv  (waits on a black screen until the lap counter answers)\n' "$TV_HOST"
    if [[ $WITH_AP -eq 1 ]]; then
        printf '  Network:   joins "%s" by itself; power it on at the track\n' "$AP_SSID"
    fi
    printf '  Sound:     plays through the TV (HDMI) with no tap needed\n'
    printf '  Logs:      journalctl -u lapcounter-tv -f\n'
    printf '  Update:    run the same one-liner again (it stays a display)\n'
}

# ════════════════════════════════════════════════════════════════════════════
#  Main
# ════════════════════════════════════════════════════════════════════════════

main() {
    parse_args "$@"
    if [[ $DISPLAY_MODE -eq 1 ]]; then
        display_main "$@"
        return
    fi

    step "Checks"
    check_user
    # Everything from here on also goes to the log file.
    touch "$LOG_FILE" && chmod 0640 "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
    printf '\n--- %s  install.sh %s ---\n' "$(date -Is)" "$*" >>"$LOG_FILE"
    check_platform
    check_network
    check_race_idle
    check_apt

    step "Packages"
    install_base_packages

    step "OpenStint decoder"
    setup_openstint

    step "Network$([[ $WITH_AP -eq 1 ]] && echo ' + event Wi-Fi')"
    setup_network

    step "Docker"
    setup_docker

    step "Lap counter app"
    setup_app
    setup_decoder_control
    setup_backup_usb

    step "Screen"
    setup_lcd
    setup_rd_station
    setup_status_screen
    setup_troubleshoot_desktop

    step "Check"
    if check_result; then
        print_summary
    else
        print_summary
        die "Installed, but something above isn't running yet."
    fi
}

main "$@"
