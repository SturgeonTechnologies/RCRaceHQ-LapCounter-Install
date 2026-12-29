"""Troubleshooting desktop on Ctrl+Alt+F2 for --rd-station Pis.

Runs the installer through the same stubbed harness as
test_install_status_start.py (system paths point into a temp root), plus
static checks of the unit, the helper scripts and the menu.
"""

import importlib.util
import os
import pathlib
import re
import shlex
import subprocess
import sys

import pytest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import test_install_status_start as base  # noqa: E402

pi = base.pi  # the temp-root fixture
REPO = pathlib.Path(__file__).resolve().parent.parent
SRC = base.SRC
FILES = REPO / "files"
RD = ("--no-ap", "--rd-station", "--dev")


def function_body(name):
    m = re.search(rf"^{name}\(\) \{{\n(.*?)^\}}\n", SRC, re.S | re.M)
    assert m, name
    return m.group(1)


def run(pi, args=RD):
    return base.run(pi, args=args)


def sysroot(pi):
    return pi / "sys"


def unit(pi):
    return sysroot(pi) / "etc/systemd/system/lapcounter-troubleshoot.service"


def saved(pi):
    return (pi / "install.conf").read_text()


def calls(pi):
    return (pi / "systemctl.log").read_text().splitlines()


def options(pi, args, state=None):
    """Parse args and load saved options; print the resulting choice."""
    if state is not None:
        (pi / "install.conf").write_text(state)
    elif (pi / "install.conf").exists():
        (pi / "install.conf").unlink()
    script = (
        'source "$T/lib.sh"\n'
        f"parse_args {shlex.join(args)}\n"
        'echo "RD=$RD_STATION TS=$TROUBLESHOOT_DESKTOP"\n'
    )
    return subprocess.run(["bash", "-c", script], env=dict(os.environ, T=str(pi)),
                          capture_output=True, text=True, timeout=15)


# ── Options ─────────────────────────────────────────────────────────────────

def test_options_documented():
    help_text = SRC.split("# SPDX", 1)[0]
    assert "--troubleshoot-desktop" in help_text
    assert "--no-troubleshoot-desktop" in help_text
    assert "--troubleshoot-desktop) TROUBLESHOOT_DESKTOP=on" in SRC
    assert "--no-troubleshoot-desktop) TROUBLESHOOT_DESKTOP=off" in SRC


def test_default_on_with_rd_station(pi):
    res = options(pi, RD)
    assert res.returncode == 0, res.stderr
    assert "RD=on TS=on" in res.stdout


def test_off_without_rd_station(pi):
    res = options(pi, ("--no-ap",))
    assert res.returncode == 0, res.stderr
    assert "RD=off TS=off" in res.stdout
    res = options(pi, ("--troubleshoot-desktop",))
    assert res.returncode != 0
    assert "needs --rd-station" in res.stdout + res.stderr


def test_saved_off_survives_reruns_and_updates(pi):
    state = "RD_STATION=on\nTROUBLESHOOT_DESKTOP=off\n"
    for args in ((), ("--unattended",), ("current", "--unattended"), RD):
        res = options(pi, args, state=state)
        assert res.returncode == 0, res.stderr
        assert "RD=on TS=off" in res.stdout, args
    # Turning it back on explicitly.
    res = options(pi, ("--troubleshoot-desktop",), state=state)
    assert "RD=on TS=on" in res.stdout
    # A saved RD station without the key (installed before this option) gets it.
    res = options(pi, (), state="RD_STATION=on\n")
    assert "RD=on TS=on" in res.stdout


def test_explicit_off_and_saved_rd_station(pi):
    res = options(pi, ("--no-troubleshoot-desktop",), state="RD_STATION=on\nTROUBLESHOOT_DESKTOP=on\n")
    assert "RD=on TS=off" in res.stdout


def test_choice_is_saved():
    assert re.search(r"^TROUBLESHOOT_DESKTOP=\$\{TROUBLESHOOT_DESKTOP\}$", SRC, re.M)


# ── Install, keep, remove ───────────────────────────────────────────────────

def test_rd_station_install_sets_up_tty2_desktop(pi):
    res = run(pi)
    assert res.returncode == 0, res.stdout + res.stderr
    text = unit(pi).read_text()
    assert "TTYPath=/dev/tty2" in text
    assert "Conflicts=getty@tty2.service" in text
    assert "PAMName=lapcounter-troubleshoot" in text
    assert "User=pi" in text
    assert "Restart=always" in text
    for name in ("start", "session", "menu", "action"):
        f = sysroot(pi) / f"usr/local/sbin/lapcounter-troubleshoot-{name}"
        assert f.exists(), name
        assert f.stat().st_size > 0, name
    assert (sysroot(pi) / "etc/lapcounter-troubleshoot/labwc/rc.xml").exists()
    assert (sysroot(pi) / "etc/pam.d/lapcounter-troubleshoot").exists()
    log = calls(pi)
    assert "disable --quiet getty@tty2.service" in log
    assert "enable --quiet lapcounter-troubleshoot.service" in log
    assert "restart --no-block lapcounter-troubleshoot.service" in log
    summary = base.summary(pi)
    assert "Ctrl+Alt+F2 opens the troubleshooting desktop" in summary
    assert "couldn't be set up" not in summary


def test_start_script_keeps_its_own_wayland_socket(pi):
    assert run(pi).returncode == 0
    start = (sysroot(pi) / "usr/local/sbin/lapcounter-troubleshoot-start").read_text()
    assert 'XDG_RUNTIME_DIR="$base/lapcounter-troubleshoot"' in start
    assert "-C " in start and "labwc" in start
    assert "unset WAYLAND_DISPLAY DISPLAY" in start


def test_sudoers_allows_only_four_actions(pi):
    assert run(pi).returncode == 0
    text = (sysroot(pi) / "etc/sudoers.d/lapcounter-troubleshoot").read_text()
    line = [l for l in text.splitlines() if "NOPASSWD" in l][0]
    cmds = [c.strip().split()[-1] for c in line.split("NOPASSWD:")[1].split(",")]
    assert cmds == ["restart-app", "reboot", "poweroff", "race-screen"]
    assert "ALL" not in line.split("NOPASSWD:")[1]


def test_no_troubleshoot_desktop_removes_it_and_stays_off(pi):
    assert run(pi).returncode == 0
    assert unit(pi).exists()
    res = run(pi, args=("--no-troubleshoot-desktop",))
    assert res.returncode == 0, res.stdout + res.stderr
    assert not unit(pi).exists()
    assert not (sysroot(pi) / "usr/local/sbin/lapcounter-troubleshoot-menu").exists()
    assert not (sysroot(pi) / "etc/sudoers.d/lapcounter-troubleshoot").exists()
    assert "enable --quiet getty@tty2.service" in calls(pi)
    assert "desktop off (--no-troubleshoot-desktop)" in base.summary(pi)

    # Nightly update / plain re-run keeps it off.
    for args in (("--unattended",), ()):
        res = run(pi, args=args)
        assert res.returncode == 0, res.stdout + res.stderr
        assert not unit(pi).exists()

    res = run(pi, args=("--troubleshoot-desktop",))
    assert res.returncode == 0, res.stdout + res.stderr
    assert unit(pi).exists()


def test_plain_install_has_no_desktop(pi):
    res = run(pi, args=("--no-ap",))
    assert res.returncode == 0, res.stdout + res.stderr
    assert not unit(pi).exists()
    assert "Troubleshoot:" not in base.summary(pi)
    assert not any("lapcounter-troubleshoot" in c for c in calls(pi))


def test_no_rd_station_removes_desktop(pi):
    assert run(pi).returncode == 0
    assert unit(pi).exists()
    res = run(pi, args=("--no-rd-station",))
    assert res.returncode == 0, res.stdout + res.stderr
    assert not unit(pi).exists()


def test_setup_failure_is_a_warning(pi):
    # visudo rejects the sudoers file: the desktop can't be set up.
    harness = base.HARNESS.replace('source "$T/lib.sh"', 'source "$T/lib.sh"\nvisudo() { return 1; }', 1)
    script = harness.replace("@@ARGS@@", shlex.join(RD))
    res = subprocess.run(["bash", "-c", script], env=dict(os.environ, T=str(pi), FAIL_ENABLE="0",
                         FAIL_RESTART="0", LATER_FAILED="0", DISPLAY_LATER="0", CORE_FAILED="0"),
                         capture_output=True, text=True, timeout=15)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "Failed at line" not in res.stdout + res.stderr
    assert "troubleshooting desktop (Ctrl+Alt+F2) couldn't be set up" in base.summary(pi)
    assert "enable --quiet getty@tty2.service" in calls(pi)


def test_runs_after_status_screen_and_is_not_fatal():
    main = function_body("main")
    assert main.index("setup_status_screen") < main.index("setup_troubleshoot_desktop")
    body = function_body("setup_troubleshoot_desktop")
    assert "if ! setup_troubleshoot_desktop_files; then" in body
    assert "die" not in body
    files = function_body("setup_troubleshoot_desktop_files")
    assert "apt_install --no-install-recommends pcmanfm foot" in files
    assert "--no-block" in files


# ── Helper scripts and menu ─────────────────────────────────────────────────

ACTION = FILES / "lapcounter-troubleshoot-action"


def action_copy(tmp_path, bin_dir):
    """The helper with its fixed PATH pointed at the stub commands."""
    text = ACTION.read_text()
    assert "PATH=/usr/local/sbin:" in text
    copy = tmp_path / "action"
    copy.write_text(text.replace("PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
                                 f"PATH={bin_dir}", 1))
    return copy


def test_scripts_syntax():
    for f in ("lapcounter-troubleshoot-session", "lapcounter-troubleshoot-action"):
        subprocess.run(["bash", "-n", str(FILES / f)], check=True)
    compile((FILES / "lapcounter-troubleshoot-menu").read_text(), "menu", "exec")


def fake_bin(tmp_path):
    b = tmp_path / "bin"
    b.mkdir()
    log = tmp_path / "calls.log"
    for name in ("systemctl", "chvt", "docker"):
        p = b / name
        p.write_text(f'#!/bin/sh\necho "{name} $*" >> "{log}"\n')
        p.chmod(0o755)
    return b, log


def call_action(tmp_path, *args):
    b, log = fake_bin(tmp_path) if not (tmp_path / "bin").exists() else (tmp_path / "bin", tmp_path / "calls.log")
    res = subprocess.run(["bash", str(action_copy(tmp_path, b)), *args], capture_output=True, text=True,
                         env=dict(os.environ, PATH=f"{b}:/usr/bin:/bin"), timeout=10)
    return res, (log.read_text() if log.exists() else "")


@pytest.mark.parametrize("args", [(), ("halt",), ("reboot", "now"), ("race-screen", "2"),
                                  ("restart-app;reboot",), ("--help",)])
def test_action_rejects_anything_else(tmp_path, args):
    res, log = call_action(tmp_path, *args)
    assert res.returncode == 2
    assert log == ""


def test_action_runs_fixed_commands(tmp_path):
    res, log = call_action(tmp_path, "reboot")
    assert res.returncode == 0, res.stderr
    res, log = call_action(tmp_path, "poweroff")
    assert res.returncode == 0, res.stderr
    res, log = call_action(tmp_path, "race-screen")
    assert res.returncode == 0, res.stderr
    assert log.splitlines() == ["systemctl reboot", "systemctl poweroff", "chvt 1"]


def load_menu():
    import importlib.machinery
    spec = importlib.util.spec_from_loader(
        "lapcounter_troubleshoot_menu",
        importlib.machinery.SourceFileLoader("lapcounter_troubleshoot_menu", str(FILES / "lapcounter-troubleshoot-menu")),
    )
    module = importlib.util.module_from_spec(spec)
    loader = spec.loader
    loader.exec_module(module)
    return module


def test_menu_buttons_and_layout():
    menu = load_menu()
    keys = [k for k, _l, _c in menu.BUTTONS]
    assert keys == ["browser", "files", "terminal", "app", "diag", "restart", "reboot", "poweroff", "race"]
    assert {k for k, _l, c in menu.BUTTONS if c} == {"restart", "reboot", "poweroff"}
    for w, h in ((800, 480), (1024, 600), (1280, 720), (1920, 1080)):
        rects = menu.layout(w, h)
        assert len(rects) == 9
        for x, y, tw, th in rects:
            assert x >= 0 and y >= int(h * 0.13) - 1
            assert x + tw <= w and y + th <= int(h * 0.86) + 1
        for i, a in enumerate(rects):
            for b in rects[i + 1:]:
                apart = (a[0] + a[2] <= b[0] or b[0] + b[2] <= a[0]
                         or a[1] + a[3] <= b[1] or b[1] + b[3] <= a[1])
                assert apart, (w, h)


def test_menu_diagnostics_prefers_settings_page_with_admin_fallback():
    menu = load_menu()
    assert menu.DIAG_PATHS == ("/settings/diagnostics", "/admin")
    assert menu.diagnostics_url(lambda url: True).endswith("/settings/diagnostics")
    assert menu.diagnostics_url(lambda url: url.endswith("/admin")).endswith("/admin")
    assert menu.diagnostics_url(lambda url: False).endswith("/admin")


def test_session_places_menu_like_rd_session():
    text = (FILES / "lapcounter-troubleshoot-session").read_text()
    assert "outputs.env" in text and "wlr-randr" in text
    assert "--pos 10000,10000" in text
    assert "lapcounter-troubleshoot-menu" in text
