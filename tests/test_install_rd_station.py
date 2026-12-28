"""Static checks for install.sh --rd-station (it can't be run here: it needs a Pi)."""

import pathlib
import re
import subprocess

INSTALL = pathlib.Path(__file__).resolve().parent.parent / "install.sh"
SRC = INSTALL.read_text()


def function_body(name: str) -> str:
    m = re.search(rf"^{name}\(\) \{{\n(.*?)^\}}\n", SRC, re.S | re.M)
    assert m, name
    return m.group(1)


def test_syntax():
    subprocess.run(["bash", "-n", str(INSTALL)], check=True)


def test_opt_in_and_documented():
    assert re.search(r'^RD_STATION=""', SRC, re.M)  # off unless asked (or saved)
    assert "--rd-station)  RD_STATION=on" in SRC
    assert "--no-rd-station" in SRC and "--rd-touch-output" in SRC
    help_text = SRC.split("# SPDX", 1)[0]
    assert "--rd-station" in help_text and "--rd-touch-output" in help_text


def test_headless_stays_lean():
    """No compositor or browser outside setup_rd_station / the TV display Pi."""
    for fn in ("install_base_packages", "setup_app", "setup_status_screen", "main"):
        body = function_body(fn)
        assert "labwc" not in body and "chromium" not in body, fn
    # Without --rd-station the function only removes what it set up earlier.
    body = function_body("setup_rd_station")
    guard = body.index("remove_rd_station")
    assert body.index("RD_STATION != on") < guard < body.index("apt_install labwc")
    # pygame is installed for the Stream Deck window only in rd mode.
    assert "[[ $RD_STATION != on ]] || apt_install python3-pygame" in function_body("setup_status_screen")


def test_priorities_and_touch_mapping():
    unit = function_body("setup_rd_station")
    assert "Nice=10" in unit and "CPUWeight=20" in unit      # browser/compositor yield
    assert "Nice=-5" in unit and "CPUWeight=200" in unit     # decoder wins
    assert 'mapToOutput="%s"' in unit                        # touch device pinned to its output
    assert "--touch-names" in unit
    assert 'title="lapcounter-deck"' in unit                 # deck window -> touchscreen output
    assert "http://localhost/" in SRC
    for out in ("-DSI-", "HDMI-A-2"):                        # DSI + HDMI and dual-HDMI
        assert out in unit


def test_status_unit_in_rd_mode_uses_window_backend():
    body = function_body("setup_status_screen")
    assert "STATUS_BACKEND=window" in body and "STATUS_DECK=on" in body
    assert "deck.token" in body
    assert "BindsTo=" in body
    assert "TTYPath=/dev/tty1" in body  # still the console unit without --rd-station


# ── Fixes from the CM4 --rd-station test ────────────────────────────────────

import os
import pwd


def heredoc(var):
    """The script install.sh writes with write_file "$VAR" ... <<'EOF'."""
    m = re.search(r"write_file \"\$" + var + r"\" 0\d+ <<'EOF'[^\n]*\n(.*?)^EOF\n", SRC, re.S | re.M)
    assert m, var
    return m.group(1) + "\n"


def test_status_unit_rd_mode_can_see_wayland_socket():
    """ProtectHome=yes hides /run/user, so the wait for wayland-0 timed out (exit 124)."""
    body = function_body("setup_status_screen")
    assert "ProtectHome=" + "${protect_home}" in body
    assert "protect_home=yes" in body
    rd = body.index("if [[ $RD_STATION == on ]]; then")
    assert rd < body.index("protect_home=no") < body.index("\n    else\n", rd)


def test_launcher_finds_chromium_snap():
    assert 'export PATH="/snap/bin:$PATH"' in heredoc("RD_LAUNCHER")
    unit = function_body("setup_rd_station")
    assert re.search(r"^Environment=PATH=/snap/bin:", unit, re.M)


def window_rule(xml, attr):
    m = re.search(rf"<windowRule {attr}[^>]*>(.*?)</windowRule>", xml, re.S)
    assert m, attr
    return m.group(0)


def run_rd_config(tmp_path, outputs, conf=None):
    """outputs: {"HDMI-A-1": ("connected", "800x480" or None), ...}. Returns (log, rc.xml)."""
    tmp_path.mkdir(exist_ok=True)
    drm = tmp_path / "drm"
    drm.mkdir(exist_ok=True)
    for name, (status, mode) in outputs.items():
        d = drm / f"card1-{name}"
        d.mkdir()
        (d / "status").write_text(status + "\n")
        if mode:
            (d / "modes").write_text(mode + "\n")
    conf_path = tmp_path / "rd.conf"
    conf_path.write_text("" if conf is None else f"TOUCH_OUTPUT={conf}\n")
    status = tmp_path / "status"
    status.write_text("#!/usr/bin/env python3\nprint('BIQU BTT-HDMI5')\n")
    status.chmod(0o755)
    home = tmp_path / "home"
    home.mkdir(exist_ok=True)
    script = heredoc("RD_CONFIG")
    script = script.replace("/sys/class/drm", str(drm))
    script = script.replace("/etc/lapcounter-rd.conf", str(conf_path))
    script = script.replace("/usr/local/sbin/lapcounter-status", str(status))
    cfg = tmp_path / "rd-config"
    cfg.write_text(script)
    user = pwd.getpwuid(os.getuid()).pw_name
    # getent gives the real home; point it at tmp_path instead.
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir(exist_ok=True)
    (fake_bin / "getent").write_text(f"#!/bin/sh\necho '{user}:x:0:0::{home}:/bin/sh'\n")
    (fake_bin / "getent").chmod(0o755)
    env = dict(os.environ, PATH=f"{fake_bin}:{os.environ['PATH']}")
    res = subprocess.run(["bash", str(cfg), user], env=env, capture_output=True, text=True, check=True)
    return res.stderr, (home / ".config/labwc/rc.xml").read_text()


def outputs_from_log(log):
    m = re.search(r"touchscreen output (\S+), main monitor (\S+)", log)
    assert m, log
    return m.group(1), m.group(2)


def test_smaller_hdmi_screen_is_the_touchscreen(tmp_path):
    # Riley's CM4: BTT HDMI5 800x480 on HDMI-A-1, 2560x1080 monitor on HDMI-A-2.
    log, xml = run_rd_config(tmp_path, {
        "HDMI-A-1": ("connected", "800x480"),
        "HDMI-A-2": ("connected", "2560x1080"),
    })
    assert outputs_from_log(log) == ("HDMI-A-1", "HDMI-A-2")
    assert 'deviceName="BIQU BTT-HDMI5"' in xml


def test_smaller_hdmi_screen_on_second_port(tmp_path):
    log, _ = run_rd_config(tmp_path, {
        "HDMI-A-1": ("connected", "2560x1080"),
        "HDMI-A-2": ("connected", "1024x600"),
    })
    assert outputs_from_log(log) == ("HDMI-A-2", "HDMI-A-1")


def test_dsi_panel_wins_over_hdmi_sizes(tmp_path):
    log, _ = run_rd_config(tmp_path, {
        "DSI-1": ("connected", "800x480"),
        "HDMI-A-1": ("connected", "1920x1080"),
        "HDMI-A-2": ("disconnected", None),
    })
    assert outputs_from_log(log) == ("DSI-1", "HDMI-A-1")


def test_hdmi_fallback_when_sizes_unknown_or_equal(tmp_path):
    log, _ = run_rd_config(tmp_path / "unknown", {
        "HDMI-A-1": ("connected", None),
        "HDMI-A-2": ("connected", "2560x1080"),
    })
    assert outputs_from_log(log) == ("HDMI-A-2", "HDMI-A-1")
    log, _ = run_rd_config(tmp_path / "equal", {
        "HDMI-A-1": ("connected", "1920x1080"),
        "HDMI-A-2": ("connected", "1920x1080"),
    })
    assert outputs_from_log(log) == ("HDMI-A-2", "HDMI-A-1")
    log, _ = run_rd_config(tmp_path / "single", {
        "HDMI-A-1": ("connected", "1920x1080"),
        "HDMI-A-2": ("disconnected", None),
    })
    assert outputs_from_log(log) == ("HDMI-A-2", "HDMI-A-1")


def test_touch_output_override(tmp_path):
    log, _ = run_rd_config(tmp_path, {
        "HDMI-A-1": ("connected", "800x480"),
        "HDMI-A-2": ("connected", "2560x1080"),
    }, conf="HDMI-A-2")
    assert outputs_from_log(log) == ("HDMI-A-2", "HDMI-A-1")


def test_window_rules_keep_both_windows_full_screen(tmp_path):
    _, xml = run_rd_config(tmp_path, {
        "HDMI-A-1": ("connected", "800x480"),
        "HDMI-A-2": ("connected", "2560x1080"),
    })
    deck = window_rule(xml, 'title="lapcounter-deck"')
    # lapcounter-status opens full screen itself; toggling would undo that (title bar).
    assert 'serverDecoration="no"' in deck
    assert 'MoveToOutput" output="HDMI-A-1"' in deck
    assert "ToggleFullscreen" not in deck
    chromium = window_rule(xml, 'identifier="chromium\\*"')
    # Leave full screen, move to the main monitor, full screen again there.
    actions = re.findall(r'<action name="(\w+)"(?: output="([\w-]+)")?', chromium)
    assert actions == [("ToggleFullscreen", ""), ("MoveToOutput", "HDMI-A-2"), ("ToggleFullscreen", "")]


def test_deck_window_opens_full_screen():
    status = (INSTALL.parent / "files/lapcounter-status").read_text()
    assert 'WINDOW_TITLE = "lapcounter-deck"' in status
    assert re.search(r"set_mode\(\(800, 480\), pygame\.FULLSCREEN", status)


def test_disk_cleanup_is_safe():
    assert "apt-get clean" in function_body("apt_install")
    app = function_body("setup_app")
    assert app.index("docker compose up") < app.index("prune_old_app_images")
    prune = function_body("prune_old_app_images")
    assert '"$IMAGE_REPO"' in prune            # only this app's images
    assert "docker ps -aq" in prune            # running and stopped containers
    assert "docker image prune -af" not in SRC  # never all unused images
    assert "return 0" in prune
