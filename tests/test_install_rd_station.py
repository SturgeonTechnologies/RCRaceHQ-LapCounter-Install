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
