"""The optional status screen must not stop or hold up the installer."""

import os
import pathlib
import re
import shlex
import socket
import subprocess
import tempfile
import time

import pytest

INSTALL = pathlib.Path(__file__).resolve().parent.parent / "install.sh"
SRC = INSTALL.read_text()
RD = ("--no-ap", "--rd-station", "--dev")


@pytest.fixture
def pi():
    # Short path: Unix socket names are limited to 108 bytes.
    with tempfile.TemporaryDirectory(prefix="lc-", dir="/tmp") as d:
        root = pathlib.Path(d)
        (root / "run" / "1000").mkdir(parents=True)
        src = SRC.rstrip()
        assert src.endswith('main "$@"')
        src = src[: -len('main "$@"')]
        src = src.replace("/run/user", str(root / "run"))
        src = src.replace("/etc/systemd/system/lapcounter-status.service", str(root / "status.service"))
        src = src.replace("/usr/local/sbin/lapcounter-status", str(root / "lapcounter-status"))
        # Decoder control and the troubleshooting desktop install into system
        # directories too; keep them inside the temp root.
        for system_path in (
            "/usr/local/sbin/lapcounter-decoder-control",
            "/usr/local/sbin/lapcounter-backup-usb",
            "/etc/systemd/system/lapcounter-backup-usb.service",
            "/etc/systemd/system/lapcounter-decoder-control.service",
            # Also matches "/usr/local/sbin/$f" in the troubleshoot file loop.
            "/usr/local/sbin/lapcounter-troubleshoot",
            "/etc/lapcounter-troubleshoot",
            "/etc/pam.d/lapcounter-troubleshoot",
            "/etc/sudoers.d/lapcounter-troubleshoot",
            "/etc/systemd/system/lapcounter-troubleshoot.service",
        ):
            src = src.replace(system_path, str(root / "sys" / system_path.lstrip("/")))
        for d in ("usr/local/sbin", "etc/systemd/system", "etc/pam.d", "etc/sudoers.d"):
            (root / "sys" / d).mkdir(parents=True)
        for name, value in (
            ("APP_DIR", root / "opt"),
            ("STATE_FILE", root / "install.conf"),
            ("DISPLAY_STATE_FILE", root / "display.conf"),
            ("LOG_FILE", root / "install.log"),
        ):
            src, n = re.subn(rf"^readonly {name}=.*$", f'readonly {name}="{value}"', src, flags=re.M)
            assert n == 1, name
        (root / "lib.sh").write_text(src)
        yield root


def open_display(pi):
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.bind(str(pi / "run" / "1000" / "wayland-0"))
    return sock


HARNESS = r"""
source "$T/lib.sh"
export T
PATH="$PATH:/usr/sbin:/sbin"   # visudo
systemctl() {
    echo "$*" >> "$T/systemctl.log"
    case " $* " in
        *" enable "*) [[ $FAIL_ENABLE == 1 ]] && return 1 ;;
        *" restart "*) [[ $FAIL_RESTART == 1 ]] && return 1 ;;
        *" is-active "*)
            if [[ $LATER_FAILED == 1 ]]; then echo failed; return 3; fi
            echo active; return 0 ;;
    esac
    return 0
}
id() { if [[ $1 == -u ]]; then echo 1000; else command id "$@"; fi; }
lcd_boot_dir() { return 1; }
apt_install() { :; }
apt_update() { :; }
fetch_repo_file() { echo test > "$2"; }
install() {
    local args=("$@")
    cp "${args[-2]}" "${args[-1]}"
}
write_file() {
    local tmp
    tmp=$(mktemp)
    cat > "$tmp"
    if [[ -f $1 ]] && cmp -s "$tmp" "$1"; then
        rm -f "$tmp"
        return 1
    fi
    mkdir -p "$(dirname "$1")"   # like install -D
    mv "$tmp" "$1"
}
check_user() { TARGET_USER=pi; }
for fn in check_platform check_network check_race_idle check_apt install_base_packages \
          setup_openstint setup_network setup_docker setup_app setup_lcd setup_rd_station; do
    eval "$fn() { :; }"
done

check_result() {
    echo checked > "$T/checked"
    printf 'RD_STATION=%s\nSCREEN=on\nRCRACEHQ_API_URL=%s\nTROUBLESHOOT_DESKTOP=%s\n' "$RD_STATION" "$RCRACEHQ_API_URL" "$TROUBLESHOOT_DESKTOP" > "$STATE_FILE"
    if [[ $DISPLAY_LATER == 1 ]]; then
        python3 -c 'import os, socket; s = socket.socket(socket.AF_UNIX); s.bind(os.environ["T"] + "/run/1000/wayland-0")'
    fi
    [[ $CORE_FAILED != 1 ]]
}
hostname() { echo rctest; }
ip() { :; }

main @@ARGS@@
"""


def run(pi, args=RD, fail=(), later_failed=False, display_later=False, core_failed=False):
    env = dict(
        os.environ,
        T=str(pi),
        FAIL_ENABLE=str(int("enable" in fail)),
        FAIL_RESTART=str(int("restart" in fail)),
        LATER_FAILED=str(int(later_failed)),
        DISPLAY_LATER=str(int(display_later)),
        CORE_FAILED=str(int(core_failed)),
    )
    script = HARNESS.replace("@@ARGS@@", shlex.join(args))
    return subprocess.run(
        ["bash", "-c", script], env=env, capture_output=True, text=True, timeout=15
    )


def summary(pi):
    log = (pi / "install.log").read_text()
    assert "== Lap counter installed ==" in log, log
    return log.split("== Lap counter installed ==")[-1]


def calls(pi):
    return (pi / "systemctl.log").read_text().splitlines()


def test_missing_wayland_socket_warns_and_finishes(pi):
    res = run(pi)
    assert res.returncode == 0, res.stdout + res.stderr
    assert (pi / "checked").exists()
    assert "Failed at line" not in res.stdout + res.stderr
    assert "enable --quiet lapcounter-status.service" in calls(pi)
    assert "--no-block restart lapcounter-status.service" in calls(pi)
    assert "restart lapcounter-status.service" not in calls(pi)
    final = summary(pi)
    assert "Warning:" in final
    assert "Status screen didn't start yet" in final
    assert "display session" in final
    assert "✓ Touchscreen Stream Deck" not in res.stdout

    unit = (pi / "status.service").read_text()
    assert "BindsTo=lapcounter-rd.service" in unit
    assert "StartLimitIntervalSec=0" in unit
    assert "TimeoutStartSec=infinity" in unit
    assert "Restart=always" in unit
    assert "ProtectHome=no" in unit
    assert "WantedBy=multi-user.target" in unit


@pytest.mark.parametrize("args", [RD, ()])
@pytest.mark.parametrize("fail", [("enable",), ("restart",)])
def test_service_errors_are_warnings(pi, args, fail):
    sock = open_display(pi)
    try:
        res = run(pi, args=args, fail=fail)
    finally:
        sock.close()
    assert res.returncode == 0, res.stdout + res.stderr
    assert (pi / "checked").exists()
    assert "Failed at line" not in res.stdout + res.stderr
    assert "enable --quiet lapcounter-status.service" in calls(pi)
    assert "--no-block restart lapcounter-status.service" in calls(pi)
    assert "Status screen didn't start yet" in res.stdout + res.stderr
    assert "Warning:" in summary(pi)


@pytest.mark.parametrize("args", [RD, ()])
def test_ready_screen_has_no_warning(pi, args):
    sock = open_display(pi)
    try:
        res = run(pi, args=args)
    finally:
        sock.close()
    assert res.returncode == 0, res.stdout + res.stderr
    assert "Status screen didn't start yet" not in (pi / "install.log").read_text()
    assert "--no-block restart lapcounter-status.service" in calls(pi)
    unit = (pi / "status.service").read_text()
    if not args:
        assert "TTYPath=/dev/tty1" in unit
        assert "ExecStartPre=" not in unit


def test_rerun_and_unattended_update_continue(pi):
    # Upgrade over the previous unit, as after an install that stopped here.
    (pi / "status.service").write_text("[Service]\nExecStartPre=/usr/bin/timeout 60\n")
    first = run(pi, fail=("restart",))
    assert first.returncode == 0, first.stdout + first.stderr
    unit = (pi / "status.service").read_text()
    assert "timeout" not in unit
    saved = (pi / "install.conf").read_text()
    assert "RD_STATION=on" in saved

    for args in ((), ("--unattended",), ("current", "--unattended")):
        res = run(pi, args=args)
        assert res.returncode == 0, res.stdout + res.stderr
        assert (pi / "status.service").read_text() == unit
        assert (pi / "install.conf").read_text() == saved

    sock = open_display(pi)
    try:
        res = run(pi, args=("--unattended",))
    finally:
        sock.close()
    assert res.returncode == 0, res.stdout + res.stderr
    assert "Warning:" not in summary(pi)
    assert calls(pi).count("--no-block restart lapcounter-status.service") == 5


def test_summary_rechecks_display_after_asynchronous_start(pi):
    res = run(pi, display_later=True)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "Status screen didn't start yet" in res.stdout + res.stderr
    time.sleep(0.1)
    assert "Warning:" not in summary(pi)


def test_asynchronous_failure_appears_in_summary(pi):
    res = run(pi, args=(), later_failed=True)
    assert res.returncode == 0, res.stdout + res.stderr
    time.sleep(0.1)
    assert "Warning:" in summary(pi)


def test_core_app_failure_still_fails_install(pi):
    res = run(pi, core_failed=True)
    assert res.returncode != 0
    assert "Installed, but something above isn't running yet." in res.stdout + res.stderr
    time.sleep(0.1)
    assert "Warning:" in summary(pi)


def test_no_screen_removes_status_service(pi):
    (pi / "status.service").write_text("old")
    res = run(pi, args=("--no-screen",))
    assert res.returncode == 0, res.stdout + res.stderr
    assert not (pi / "status.service").exists()
    assert "disable --now --quiet lapcounter-status.service" in calls(pi)
    assert not any("restart lapcounter-status.service" in c for c in calls(pi))
    assert "Status screen didn't start yet" not in (pi / "install.log").read_text()


def test_unit_waits_until_wayland_socket_appears(pi):
    res = run(pi)
    assert res.returncode == 0, res.stdout + res.stderr
    unit = (pi / "status.service").read_text()
    line = next(l for l in unit.splitlines() if l.startswith("ExecStartPre="))
    cmd = shlex.split(line.split("=", 1)[1])
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    sock = None
    try:
        try:
            proc.wait(timeout=1.3)
        except subprocess.TimeoutExpired:
            pass
        else:
            pytest.fail(f"wait ended before the display was up: {proc.returncode}")
        sock = open_display(pi)
        out, err = proc.communicate(timeout=5)
        assert proc.returncode == 0, err
        assert out == ""
        # Already up on the next run: return immediately and quietly.
        again = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        assert again.returncode == 0
        assert again.stdout == ""
    finally:
        if proc.poll() is None:
            proc.terminate()
            proc.communicate(timeout=5)
        if sock:
            sock.close()
