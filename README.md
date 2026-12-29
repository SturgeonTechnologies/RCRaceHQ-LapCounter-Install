# RCRaceHQ-LapCounter-Install

One bash script that turns a Raspberry Pi 4 + RTL-SDR into an [RC Race HQ](https://www.rcracehq.com)
lap counter: the OpenStint decoder, the event Wi-Fi with its captive portal,
and the lap counter app.

The app (lapd + web UI) lives in
[RCRaceHQ-LapCounter-App](https://github.com/SturgeonTechnologies/RCRaceHQ-LapCounter-App)
(a source snapshot from November 2026) and ships as a public container image,
`ghcr.io/sturgeontechnologies/rcracehq-lapcounter`, which is newer.

How to use it once it's running:
[Lap counter docs](https://www.rcracehq.com/docs/lap-counter).
The optional RF front-end board is in
[RCRaceHQ-LapCounter-HAT](https://github.com/SturgeonTechnologies/RCRaceHQ-LapCounter-HAT).

The lap counter works on its own at the track. Event sync, uploads and the
shared transponder library need an RC Race HQ club to pair with
(Settings → Link on the Pi).

## Quick install (one command, on the Pi)

Image the Pi with **Raspberry Pi OS Lite (64-bit, Trixie)**, the recommended
OS. Ubuntu 24.04+ arm64 works too, but the first install takes longer (OpenStint
is built from source) and it has more moving parts (netplan, A/B boot). Plug in
Ethernet and the RTL-SDR (not needed if you'll read a MyLaps RC4 decoder over the
network: Settings → Decoder), log in as your normal user and run:

```bash
curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/install.sh | sudo bash
```

That's the script on `main`, straight from this repo. (A copy is meant to live at
`https://www.rcracehq.com/lapcounter/install.sh`, but that address isn't serving yet: see
[Publishing](#publishing-the-installer).)

Options go after `bash -s --`:

```bash
# no event Wi-Fi, a specific build
curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/install.sh \
  | sudo bash -s -- --no-ap sha-1a2b3c4
```

| Option | Default | What it does |
|---|---|---|
| `TAG` (first plain argument) or `--tag TAG` | `latest` | Image build: `latest`, `sha-1a2b3c4`, `1a2b3c4` or `v1.2.3`. `latest` is resolved to its exact build when you install, so the Pi doesn't change until you re-run. |
| `--no-ap` | event Wi-Fi on | Don't turn `wlan0` into the event Wi-Fi. The app is still at `http://<hostname>.local/` on the wired side. |
| `--hostname NAME` | unchanged | Rename the Pi (and its `.local` name). |
| `--ssid NAME` | `RC Race Event` | Event Wi-Fi name. |
| `--passphrase PASS` | open | Event Wi-Fi password (8-63 characters). |
| `--country CC` | `US` | Wi-Fi country code. |
| `--no-screen` | status screen on | Leave the console (tty1) as a login prompt instead of the status screen. |
| `--lcd MODEL` | left as is | Set up a small SPI LCD on the GPIO header: `waveshare35a` (Waveshare / SpotPear 3.5" RPi LCD (A), incl. V3). `none` removes one set up earlier. Reboot once afterwards. See [Small LCD](#small-lcd). |
| `--lcd-rotate DEG` | `270` | LCD rotation: `0`, `90`, `180` or `270`. |
| `--no-tv` | TV page on | Give TVs on the event Wi-Fi the welcome page like phones. Normally `http://race/tv` (and `http://10.77.0.1/tv`) opens straight away so TV screens and [display Pis](#tv-displays) just work. Kept on re-runs; `--tv` turns it back on. |
| `--rd-station` | off | Make this lap counter an all-in-one [Race Director station](#race-director-station): web app on the main HDMI monitor, Stream Deck on the touchscreen. Kept on re-runs; `--no-rd-station` turns it off. |
| `--rd-touch-output NAME` | auto | With `--rd-station`: the output the touchscreen is on (`DSI-1`, `HDMI-A-1`, `HDMI-A-2`). Auto = `DSI-1` if a DSI panel is connected, else the smaller of the two HDMI screens (`HDMI-A-2` if that can't be told). |
| `--display` | — | Set up **this** Pi as a [TV display](#tv-displays) instead of a lap counter. |
| `--tv-host HOST` | `10.77.0.1` | With `--display`: the lap counter to show. The default is the lap counter's address on its own event Wi-Fi. |
| `--ignore-license-updates` | off | On a lap counter with a [standalone license](#standalone-license), install a build released after the license's updates ended. Normally the installer keeps the build you have instead. |
| `--dev` | production | Point this Pi at the dev RC Race HQ (`https://www-dev.rcracehq.com/api`) instead of production (`https://www.rcracehq.com/api`). Saved in `/etc/lapcounter-install.conf`, so later runs without `--dev` or `--prod` keep dev, including a nightly auto-update cron and [remote updates](#remote-updates-aws-systems-manager). See [Dev RC Race HQ](#dev-rc-race-hq). |
| `--prod` | production | Point this Pi back at production RC Race HQ. Also saved. |
| `--api-url URL` | production | Point this Pi at another RC Race HQ API base URL (`https://...`). Also saved. |

**Freshly imaged Pi?** It usually runs its automatic updates in the first
10-15 minutes after booting. The installer checks for that first and stops
straight away with "apt is busy" (and the command to stop the updates) instead
of waiting behind them. While it runs, it pauses the automatic updates and
turns them back on when it finishes.

`install.sh` is plain bash. Re-run it to update or change options; finished
steps are skipped. Prefer to read it first? `curl -fsSLO …/install.sh`, read
it, then `sudo bash install.sh`. Full log: `/var/log/lapcounter-install.log`.

On Ubuntu the installer builds OpenStint from a pinned upstream commit, so the
first run takes about 5-10 minutes on a Pi 4.

After it finishes: open `http://<hostname>.local/` from the wired side, or join
the **RC Race Event** Wi-Fi, tap **Continue** on the welcome page, or open `http://race.rcracehq.com`. On the Pi,
`journalctl -u openstint -f` shows decoder `S` lines every second.

## Standalone license

A lap counter can run without a club link on RC Race HQ with a standalone
license (`/var/lib/lapcounter/license.json`; how to buy and activate one is in the
[lap counter docs](https://www.rcracehq.com/docs/lap-counter#standalone)). A license includes updates released up to its
*updates until* date. Re-running the installer is still how you update, but on a
licensed Pi it won't move to a build released after that date: it keeps the
build you have and says so. Renew updates on RC Race HQ (Account → My licenses),
press **Refresh** on the lap counter's license settings, then run it again.

The installer also mounts USB sticks read-only at `/media/usb-<device>` (a udev
rule, `/etc/udev/rules.d/90-lapcounter-usb.rules`) so the lap counter's
**Check USB stick** can load a license file at a track without internet.

## TV displays

The lap counter's own HDMI port shows the [status screen](#status-screen). For
more screens around the track, any TV with a browser can open
`http://race/tv` on the event Wi-Fi (tap the screen or press OK once for sound).

For a screen that just works, plug a **second Pi** into the TV (Pi 4 2 GB or
Pi 5; a Pi Zero 2 W is too slow for Chromium). Image it with Raspberry Pi OS
(Lite is fine, 64- or 32-bit, Bookworm or Trixie), connect it to your home
network once, and run:

```bash
curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/install.sh | sudo bash -s -- --display
```

It installs Chromium and [cage](https://github.com/cage-kiosk/cage) and saves
the event Wi-Fi (same `--ssid` / `--passphrase` options as the lap counter).
From then on it boots straight to `http://10.77.0.1/tv`, full screen, with
race audio playing through the TV with no tap needed, and never blanks the
screen. It waits on a black screen until the lap counter answers, and reloads
by itself if the lap counter restarts. At the track you only power it on.

- Wired instead of the event Wi-Fi: `--display --no-ap --tv-host <lap-counter>.local`
- Update: run the same one-liner again. A display Pi stays a display
  (`/etc/lapcounter-display.conf`), even without `--display`.
- Logs: `journalctl -u lapcounter-tv -f`

## Status screen

Any screen on the Pi's console (HDMI, or a small SPI LCD once its overlay is
set up) shows a status page that refreshes every 2 seconds:

- **Wired:** the `eth0` address and whether there's internet, or `OFFLINE`
- **Wi-Fi:** the event Wi-Fi name, the race page address, and how many devices joined
- **Race:** the heat on track (starting / racing / time left / leader), else
  the last one
- **Problems** in red: SDR not plugged in, decoder stopped or silent, noisy
  RF (noise floor above -30 dBFS), app or portal not answering, Wi-Fi down

On a colour screen it draws a dashboard: a header with the clock, Network and
Race cards (the race clock in big digits, coloured by phase), and a bottom
panel that is green with an RF noise meter when all is well, or red with the
problems listed. It's laid out for a 480x320 LCD and scaled to bigger screens.
Without a framebuffer, or with `STATUS_MODE=text` in the unit, it shows the
same information as coloured text.

![Status screen: all OK, SDR unplugged, noisy RF](docs/status-screen.png)

It replaces the login prompt on tty1; press Alt+F2 for a login. Logs:
`journalctl -u lapcounter-status`.

### Touchscreen

When a touchscreen is found, the status screen becomes a touch UI with four
tabs along the bottom: **Status**, **Passes**, **RD QR** and **System**. This
includes a DSI or HDMI touch panel such as the BigTreeTech CM touchscreen,
which the screen detection otherwise treats like HDMI. The tabs are laid out
in fractions of the screen, so they fit 480x320 and scale to larger panels.
Touch is read straight from `/dev/input/event*` with the Python standard
library (multitouch and single-touch); no X11, Wayland, browser or extra
package is needed. A screen plugged in later is picked up within a few
seconds. With no touch device, every screen draws what it did before.

- **Status:** the usual dashboard, above the tab bar.
- **Passes:** the latest transponder passes, newest first, refreshed about
  once a second: transponder ID, racer name when the current race knows it,
  time and age, and signal (rssi, plus hits when present).
- **RD QR:** a large QR code for the Race Director page at `http://<eth0-ip>/`,
  with the URL printed below it. If there is no wired address it uses another
  network address, or says "No wired address". When an event is checked out, a
  button switches to the event's public QR code.
- **System:** **Safe Reboot**, **Safe Shutdown**, **Restart Decoder**
  (`openstint.service`) and **Restart App** (`docker compose restart` in
  `/opt/lapcounter`). Each asks for **Confirm** or **Cancel**, and the question
  goes away after 10 seconds. The result is shown on the tab and logged to
  `journalctl -u lapcounter-status`.

If an SPI LCD and another screen are both connected, the touch UI goes on the
other screen and the LCD keeps its dashboard.

`STATUS_TOUCH=off` in the service turns touch off, `STATUS_TOUCH=on` shows the
touch UI even when no touch device is found, and
`STATUS_TOUCH_DEV=/dev/input/eventN` uses one specific input device.

### Race Director station

For a Race Director who wants one box on the table: a Raspberry Pi 4 or newer
with the main HDMI monitor (keyboard and mouse) and a touchscreen.

```bash
curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/install.sh | sudo bash -s -- --rd-station
```

- **Main monitor:** [labwc](https://labwc.github.io/) (a small Wayland
  compositor) runs one full-screen Chromium on `http://localhost/`: the full web
  app, with keyboard and mouse. `lapcounter-rd.service` runs it, restarts the
  page if the app restarts, and never blanks the screen. Chromium never asks to
  save passwords and shows no autofill popups (managed policy
  `/etc/chromium/policies/managed/lapcounter-rd.json`).
- **Touchscreen:** the status screen's touch UI, as one full-screen window that
  labwc puts on the touchscreen's output (native Python, no second browser).
  It gets a **Race** tab next to **Status**, **Passes**, **RD QR** and
  **System**, so troubleshooting still works if the web app is down.
- **Race tab:** six big tiles: **Start countdown**, **Stop / Abort** (asks
  Confirm / Cancel), **Call heat**, **Club clips** (opens the club's clip
  slots), **Audio / Mute** and **Next heat**. They call the app's local-only
  deck API (`/api/deck/*` on `127.0.0.1`) with the token in
  `/var/lib/lapcounter/deck.token`, which only root can read, so only
  `lapcounter-status` (running as root) can press them. Without the token or
  while the app is down, the tab says so and the other tabs keep working.
- **Taps stay on the touchscreen:** the touchscreen's input device is mapped to
  its output in labwc's config (`~/.config/labwc/rc.xml`, rewritten on each
  start), so touching it never moves the mouse cursor on the main monitor.
- **Mouse stays on the main monitor:** at session start the launcher moves the
  touchscreen's output far away from the main monitor with `wlr-randr`, so the
  two screens share no edge and the mouse pointer can't cross onto the
  touchscreen. Taps still land on the touchscreen.
- **Priority:** the compositor and Chromium run with `Nice=10` / `CPUWeight=20`;
  `openstint.service` gets `Nice=-5` / `CPUWeight=200`, so decoding comes first.
- **Screens:** one DSI touchscreen plus HDMI, or two HDMI screens (a BigTreeTech
  HDMI5/HDMI7 on one micro-HDMI port, the race monitor on the other). By
  default the touchscreen is `DSI-1` when a DSI panel is connected and else
  the smaller of the two HDMI screens (for example an 800x480 HDMI touchscreen
  next to a larger monitor), falling back to `HDMI-A-2` when the sizes can't be
  compared. The main monitor is the other HDMI. To choose yourself, add
  `--rd-touch-output HDMI-A-1` (or `HDMI-A-2`).
- **Plain installs stay lean:** without `--rd-station` no browser, compositor
  or pygame is installed, and the status screen stays on the console (tty1).
  `--no-rd-station` removes the station's services and files again (packages
  stay) and gives tty1 back to the status screen.
- If the touchscreen display session isn't up yet, the installer still finishes
  and shows a warning in its summary. The touchscreen status screen starts in
  the background when the display session is ready.
- Logs: `journalctl -u lapcounter-rd -u lapcounter-status -f`.
  `--rd-station` can't be combined with `--display` or `--no-screen`.

#### Troubleshooting desktop (Ctrl+Alt+F2)

An `--rd-station` Pi also gets a simple desktop on **Ctrl+Alt+F2**, meant for
someone who isn't technical and needs to fix something at the track. The race
screen stays on Ctrl+Alt+F1, and **Ctrl+Alt+F3** is a normal text login.

- **Switching:** press **Ctrl+Alt+F2** for the troubleshooting desktop and
  **Ctrl+Alt+F1** to go back to the race screen. The **Back to race screen**
  button does the same.
- **Buttons:** big buttons for **Web browser**, **Files**, **Terminal**,
  **Lap Counter**, **Lap Counter diagnostics**, **Restart lap counter**,
  **Reboot**, **Shut down** and **Back to race screen**. Restart, Reboot and
  Shut down ask for confirmation first, because timing stops while the app or
  the Pi is down. Diagnostics opens `/settings/diagnostics`, or `/admin` on an
  older app build that doesn't have that page.
- **Main monitor:** the menu opens on the main monitor, placed the same way as
  the race director session, so the touchscreen keeps showing the Stream Deck
  layout.
- **How it runs:** `lapcounter-troubleshoot.service` starts a second labwc on
  tty2 with its own config in `/etc/lapcounter-troubleshoot/labwc` and its own
  runtime directory (`/run/user/<uid>/lapcounter-troubleshoot`), so it never
  takes the `wayland-0` socket the status screen uses. It runs at low priority
  (`Nice=15`). The menu is drawn with pygame, which `--rd-station` already
  installs. The extra packages are `pcmanfm` (Files) and `foot` (Terminal),
  installed with `--no-install-recommends`: about 4.4 MB and 5.8 MB on top of
  Chromium.
- **Permissions:** the menu runs the four root actions (restart the app,
  reboot, shut down, back to the race screen) through
  `/usr/local/sbin/lapcounter-troubleshoot-action` with `sudo -n`. The sudoers
  file `/etc/sudoers.d/lapcounter-troubleshoot` allows only those four, with no
  extra arguments.
- **Turning it off:** add `--no-troubleshoot-desktop`. The choice is saved in
  `/etc/lapcounter-install.conf`, so re-runs and nightly updates keep it off,
  and Ctrl+Alt+F2 is a text login again. `--troubleshoot-desktop` turns it back
  on. `--no-rd-station` removes it too. Packages stay installed.
- If the desktop can't be set up, the installer shows a warning and finishes;
  the race screen isn't affected.
- Logs: `journalctl -u lapcounter-troubleshoot -f`.

**No Wi-Fi hardware.** When the Pi has no `wlan*` interface (for example a
BigTreeTech CM wired into a router), the Wi-Fi section is left off the
dashboard, the text screen and the HDMI bottom strip. Pis with `wlan0` show
Wi-Fi as before.

### Small LCD

A 3.5" SPI LCD on the GPIO header makes the Pi show its status with no monitor:

```bash
curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/install.sh | sudo bash -s -- --lcd waveshare35a
sudo reboot
```

| Model | Screens | Overlay |
|---|---|---|
| `waveshare35a` | Waveshare 3.5" RPi LCD (A), SpotPear 3.5" RPi LCD (A) V3, other ILI9486 + XPT2046 "3.5 inch (A)" clones | `waveshare35a` |

What `--lcd` does, on both Raspberry Pi OS and Ubuntu:

- Downloads the overlay from a pinned Waveshare commit and checks its sha256
  (Raspberry Pi dropped `waveshare35a` from its firmware; Ubuntu never shipped it).
- Copies it into every overlays folder on the boot partition: `overlays/` on
  Raspberry Pi OS, `current/` and `new/overlays/` on Ubuntu's A/B boot.
- Adds a kernel/initramfs hook (`zzz-lapcounter-lcd`) that copies it back after
  updates, which can rewrite those folders.
- Adds `dtparam=spi=on` and the overlay line in its own marked `[all]` block at
  the end of `config.txt`, and comments out any other 3.5" LCD overlay line
  (`piscreen`, `tft35a`, an older `waveshare35a`). The original is saved once as
  `config.txt.lapcounter-bak`.
- The status screen then draws on the LCD, waiting up to 30 s at boot for its
  driver. On Raspberry Pi OS the LCD is usually `fb1` and HDMI `fb0`.

**LCD and HDMI together.** When both are connected, each gets its own layout:
the LCD keeps the status dashboard, and HDMI (a TV or monitor at the driver
stand) shows the race big: heat name, phase, race clock and the standings for
up to 12 racers (position, laps, total time, last lap, best lap, with the
fastest lap in green). Network, Wi-Fi, RF noise and any problems sit in one
thin strip along the bottom, which turns red when something needs attention.
HDMI needs the KMS graphics driver: keep `dtoverlay=vc4-kms-v3d` in
`config.txt` (don't comment it out for the LCD). `STATUS_FB=/dev/fbN` in the
service limits it to one screen.

Don't run the vendor's `LCD-show` script: it rewrites `config.txt` and turns
off the graphics driver. If the screen stays **white** after a reboot, the
overlay didn't load: check `cat /sys/class/graphics/fb*/name` shows `fb_ili9486`
and that the board sits on pins 1-26 without being shifted a row.

Pins: the LCD uses SPI0 (both chip selects), GPIO24 and 25, and GPIO17 for touch.
GPIO22 stays free for the RF board's relay. The burst-detector HAT's BURST
line is also GPIO17, so it can't share a Pi with this LCD.

To add another screen later: add a model to `lcd_profile()` in `install.sh`
(overlay name, pinned URL, sha256).

## Dev RC Race HQ

To test a lap counter against the dev site (`https://www-dev.rcracehq.com`):

```bash
curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/install.sh   | sudo bash -s -- --no-ap --rd-station --dev
```

The installer writes the dev API URL into `/opt/lapcounter/compose.yaml` and
saves the choice in `/etc/lapcounter-install.conf` (`RCRACEHQ_API_URL=...`).
Re-running the installer without `--dev`, `--prod` or `--api-url` keeps the
saved choice, so updates (by hand, a nightly cron, or Systems Manager) don't
put the Pi back on production. `--prod` switches back. Check with:

```bash
grep RCRACEHQ_API_URL /opt/lapcounter/compose.yaml /etc/lapcounter-install.conf
```

The summary at the end of each run shows which RC Race HQ the Pi points at
(`RC Race HQ:   dev  (...)`). After switching, link the Pi again
(**Settings → Link**): pairing and certificates belong to one environment.
A Pi that was pointed at dev by editing `compose.yaml` by hand before this
option existed keeps that URL on its next run, and it is saved from then on.

## Remote updates (AWS Systems Manager)

A lap counter registered with AWS Systems Manager can be updated and reached
from a browser, with no SSH and no open ports (the agent only calls out on 443):

- **Merge = update.** A merge to `main` here (installer) or in
  RCRaceHQ-LapCounter (app) re-runs `install.sh --unattended` on the Pi
  through Run Command. The run in GitHub Actions shows the Pi's output.
- **On a schedule.** State Manager re-runs it every 30 minutes (Tag=latest),
  which catches up a Pi that was offline during a merge.
- **By hand.** Actions → **update-lapcounter** → Run workflow (works in the
  GitHub phone app): pick the app build, an installer branch to try before
  merging, or force it.
- **Shell in a browser.** Systems Manager → Fleet Manager → the Pi → Start
  session (Session Manager).

`--unattended` keeps the Pi's own options (event Wi-Fi on/off, name, password,
country, status screen, build with `current`) and **won't start while a heat
is starting or on track**; `Force=yes` overrides that. The update needs the Pi
to have internet on its wired port, as the installer always does.

AWS side: [`infrastructure/lapcounter-ssm.yml`](https://github.com/SturgeonTechnologies/RCRaceHQ/blob/dev/infrastructure/lapcounter-ssm.yml)
in RCRaceHQ (node role, the `RCRaceHQ-LapCounter-Update` document, the
schedule, and the GitHub role, which can only send that document to nodes
tagged `Role=lapcounter`).

### Setup, once

From a machine with the AWS CLI, or **AWS CloudShell** in the console (a
browser is enough):

1. **Stack** (in RCRaceHQ):

   ```bash
   aws cloudformation deploy --region us-west-2 --stack-name RCRaceHQ-LapCounter-SSM \
     --template-file infrastructure/lapcounter-ssm.yml --capabilities CAPABILITY_NAMED_IAM
   ```

   `--parameter-overrides UpdateSchedule=off` (or `"rate(1 hour)"`) changes the schedule.

2. **Advanced tier**, only for Session Manager (browser shell) on a Pi. About
   $0.00695 per Pi-hour, roughly $5 a month per Pi. Run Command, the schedule
   and merge updates work without it.

   ```bash
   aws ssm update-service-setting --region us-west-2 \
     --setting-id arn:aws:ssm:us-west-2:$(aws sts get-caller-identity --query Account --output text):servicesetting/ssm/managed-instance/activation-tier \
     --setting-value advanced
   ```

3. **GitHub:** in both RCRaceHQ-LapCounter and RCRaceHQ-LapCounter-Install,
   Settings → Secrets and variables → Actions → Variables → New repository
   variable `LAPCOUNTER_SSM_ROLE_ARN` = the stack's `DeployRoleArn` output:

   ```bash
   aws cloudformation describe-stacks --region us-west-2 --stack-name RCRaceHQ-LapCounter-SSM \
     --query "Stacks[0].Outputs[?OutputKey=='DeployRoleArn'].OutputValue" --output text
   ```

   The jobs use the `lapcounter-deploy` Environment (created on first run;
   limit it to `main` under Settings → Environments if you like). Delete the
   variable to turn merge updates off.

### Each Pi, once

1. **Activation** (valid 24 hours, one Pi; console: Systems Manager → Hybrid
   Activations → Create, IAM role `rcracehq-lapcounter-ssm-node`):

   ```bash
   aws ssm create-activation --region us-west-2 --iam-role rcracehq-lapcounter-ssm-node \
     --registration-limit 1 --default-instance-name lapcounter --description "RC Race HQ lap counter"
   ```

   It prints `ActivationCode` and `ActivationId`.

2. **On the Pi** (SSH, or a keyboard and screen: press Alt+F2 for a login
   when the status screen is up), with the Pi on wired internet:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/SturgeonTechnologies/RCRaceHQ-LapCounter-Install/main/files/lapcounter-ssm-register \
     | sudo bash -s -- ACTIVATION_CODE ACTIVATION_ID
   ```

   It installs `amazon-ssm-agent`, registers, saves the login user for
   unattended runs, and prints the Pi's `mi-...` ID.

3. **Tag it** so updates find it (the script prints this with the real ID):

   ```bash
   aws ssm add-tags-to-resource --region us-west-2 --resource-type ManagedInstance \
     --resource-id mi-XXXXXXXXXXXXXXXXX --tags Key=Role,Value=lapcounter
   ```

4. **Test:** Actions → update-lapcounter → Run workflow (defaults: keep the
   app build, installer from `main`). A green run with the installer's
   summary means it works.

Re-registering (a new Pi image, a different account): new activation, then
the same command with `--reregister`. Logs on the Pi:
`journalctl -u amazon-ssm-agent -f`, and the installer's own
`/var/log/lapcounter-install.log`.

## Hardware

Parts list, loop wiring and an ASCII schematic: [docs/hardware.md](docs/hardware.md).

## What's in this repo

| Path | What it is |
|---|---|
| `install.sh` | The installer |
| `files/race-portal` | Port 80 captive portal / proxy to the app (installed to `/usr/local/sbin`) |
| `files/openstint-learn` | Transponder learning helper (installed to `/usr/local/bin`) |
| `files/lapcounter-decoder-control` | Starts or stops `openstint.service` to match Settings → Decoder (SDR, MyLaps, or both) |
| `files/lapcounter-status` | Console / LCD status screen (installed to `/usr/local/sbin`) |
| `files/lapcounter-troubleshoot-*` | Troubleshooting desktop menu, session and root helper for `--rd-station` Pis (Ctrl+Alt+F2) |
| `files/lapcounter-ssm-register` | Registers the Pi with AWS Systems Manager ([Remote updates](#remote-updates-aws-systems-manager)) |
| `.github/workflows/update-lapcounter.yml` | Re-runs the installer on the Pis through Systems Manager after a merge, or by hand |
| `tests/` | pytest for the two helpers |
| `docs/hardware.md` | Parts list and loop wiring |
| `.github/workflows/` | CI (tests, shellcheck) and publishing |

## What runs on a finished Pi

| Component | How | Port | Data |
|---|---|---|---|
| OpenStint decoder | `openstint.service` | ZeroMQ PUB :5556 | `/var/lib/openstint/*.rc4` |
| lapd | container `lapcounter-lapd-1` | reads :5556 | `/var/lib/lapcounter/lapcounter.db` |
| web | container `lapcounter-web-1` (gunicorn) | 127.0.0.1:8080 (Pi only; use :80) | same DB |
| syncd | container `lapcounter-syncd-1` | — | same DB; ends heats on time, and on a linked Pi sends results, laps, check-ins and learned transponders to RC Race HQ |
| pa (Pi audio jack) | container `lapcounter-pa-1`, only if the Pi has sound and the build has it | — | plays race audio on the 3.5 mm jack + HDMI when switched on from Admin → Race audio |
| Event hotspot | NetworkManager `race-hotspot`, `race-portal-firewall.service` | — | — |
| Captive portal | `race-portal.service` | :80 | welcome page (Continue turns on internet for 12 h), then the app at `http://race.rcracehq.com/`, `http://race/` and `http://<pi>.local/`. Staff and display pages (`/kiosk`, `/overlay`, `/tv`, ...) skip the welcome page. |
| DHCP/DNS | `dnsmasq` (`/etc/dnsmasq.d/race-dns.conf`) | 53, 67 on `wlan0` | |

## OpenStint

[OpenStint](https://github.com/zsellera/openstint) is a separate program by
its own authors under GPL-3.0. The installer installs it from upstream (or builds it from source on Ubuntu); none
of its code is in this repo.

## Tests

```bash
python3 -m pip install --user pytest pyzmq
python3 -m pytest tests -q
shellcheck install.sh
```

## License

Source-available under [FSL-1.1-ALv2](LICENSE) (each version becomes Apache-2.0
two years after its release). Plain-language summary: [LICENSING.md](LICENSING.md).
"RC Race HQ" is a trademark of Sturgeon Technologies LLC.

## Publishing the installer

> **Not working yet (Dec 2026).** Every publish run has failed at the AWS sign-in,
> so the rcracehq.com address answers 403. Its AWS role needs redeploying (RCRaceHQ
> `docs/aws-permissions.md`), then this workflow re-running. Until then use the
> GitHub address above.

`.github/workflows/publish.yml` runs after CI passes on `main`. It:

1. Pins `INSTALL_REF` in `install.sh` to that commit, so the helper files it
   downloads (portal, `openstint-learn`) always match the script.
2. Uploads `lapcounter/install.sh` and `lapcounter/install.sh.sha256` to the RC
   Race HQ prod site bucket (5-minute cache).
3. Invalidates `/lapcounter/*`, waits, then downloads the public URL and checks
   the checksum.

AWS access is the `rcracehq-lapcounter-publish` OIDC role
(`infrastructure/lapcounter-publish-oidc.yml` in RCRaceHQ). It can only write
`lapcounter/*` and invalidate that distribution. The job runs in the
`lapcounter-publish` Environment (main branch only), whose variables are
`AWS_ROLE_ARN`, `SITE_BUCKET` and `DISTRIBUTION_ID`.

Check a download by hand:

```bash
curl -fsSLO https://www.rcracehq.com/lapcounter/install.sh
curl -fsSL https://www.rcracehq.com/lapcounter/install.sh.sha256 | sha256sum -c -
```
