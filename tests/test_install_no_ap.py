"""--no-ap tells the app the hotspot is off, so it hides the hotspot settings."""

import importlib.util
import pathlib
import re

import pytest

_spec = importlib.util.spec_from_file_location(
    "install_dev_flag_helpers", pathlib.Path(__file__).with_name("test_install_dev_flag.py"))
helpers = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(helpers)


def ap_value(compose: str) -> str:
    found = re.findall(r'^      LAPCOUNTER_AP: "(.*)"$', compose, re.M)
    assert len(found) == 1
    web = compose.split("\n  web:\n", 1)[1].split("\n  lapd:\n", 1)[0]
    env = web.split("    environment:\n", 1)[1].split("    group_add:", 1)[0]
    assert f'LAPCOUNTER_AP: "{found[0]}"' in env
    return found[0]


@pytest.mark.parametrize("args,expected", [
    ([], "on"),
    (["--rd-station"], "on"),
    (["--no-ap"], "off"),
    (["--no-ap", "--rd-station", "--dev"], "off"),
])
def test_compose_tells_web_app_whether_hotspot_is_on(tmp_path, args, expected):
    assert ap_value(helpers.write_compose(tmp_path, args)) == expected


def test_unattended_update_keeps_hotspot_off_and_reinstall_can_enable_it(tmp_path):
    helpers.save_state(tmp_path, ["--no-ap"])
    body = helpers.function_body("setup_app")
    start = body.index('write_file "' + "$" + '{APP_DIR}/compose.yaml" 0644 <<EOF')
    end = body.index("\nEOF\n", start) + len("\nEOF\n")
    tail = 'load_saved_options\nIMAGE_REF=img; rc4_gid=0; pa_service=""\n' + body[start:end]
    res = helpers.run(tmp_path, ["--unattended"], tail)
    assert res.returncode == 0, res.stderr
    assert ap_value((tmp_path / "opt" / "compose.yaml").read_text()) == "off"
    # A manual reinstall without --no-ap turns the hotspot back on.
    assert ap_value(helpers.write_compose(tmp_path, [])) == "on"


@pytest.mark.parametrize("args,shows", [(["--no-ap"], False), ([], True)])
def test_summary_shows_event_wifi_only_when_on(tmp_path, args, shows):
    tail = """
hostname() { echo race-pi; }
ip() { echo "2: eth0    inet 192.168.1.20/24 brd 192.168.1.255 scope global eth0"; }
systemctl() { echo active; }
status_screen_warning() { :; }
IMAGE_REF=img; TARGET_USER=pi
print_summary
"""
    res = helpers.run(tmp_path, args, tail)
    assert res.returncode == 0, res.stderr
    assert "Lap counter installed" in res.stdout
    assert ("Event Wi-Fi:" in res.stdout) is shows
    assert "http://race-pi.local/" in res.stdout
