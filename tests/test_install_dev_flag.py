"""--dev / --prod / --api-url: which RC Race HQ the lap counter talks to.

install.sh needs a Pi to run for real, so these tests load its functions
(everything but the final `main "$@"`) with the state file and app folder
moved into a temporary directory, then run the option parsing, the state
file write and the compose.yaml write.
"""

import pathlib
import re
import shlex
import subprocess

INSTALL = pathlib.Path(__file__).resolve().parent.parent / "install.sh"
SRC = INSTALL.read_text()
PROD = "https://www.rcracehq.com/api"
DEV = "https://www-dev.rcracehq.com/api"


def function_body(name: str) -> str:
    m = re.search(rf"^{name}\(\) \{{\n(.*?)^\}}\n", SRC, re.S | re.M)
    assert m, name
    return m.group(1)


def make_lib(tmp: pathlib.Path) -> pathlib.Path:
    src = SRC
    for name, value in (
        ("APP_DIR", tmp / "opt"),
        ("STATE_FILE", tmp / "etc" / "lapcounter-install.conf"),
        ("DISPLAY_STATE_FILE", tmp / "etc" / "lapcounter-display.conf"),
    ):
        src, n = re.subn(rf'^readonly {name}=.*$', f'readonly {name}="{value}"', src, flags=re.M)
        assert n == 1, name
    assert src.rstrip().endswith('main "$@"')
    src = src.rstrip()[: -len('main "$@"')]
    lib = tmp / "install-lib.sh"
    lib.write_text(src)
    (tmp / "etc").mkdir(exist_ok=True)
    (tmp / "opt").mkdir(exist_ok=True)
    return lib


def run(tmp: pathlib.Path, args=(), script_tail: str = "") -> subprocess.CompletedProcess:
    lib = make_lib(tmp)
    script = f'''
source "{lib}"
parse_args {shlex.join(args)}
echo "URL=$RCRACEHQ_API_URL"
echo "SWITCHED=$API_URL_SWITCHED"
{script_tail}
'''
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True)


def url_of(res: subprocess.CompletedProcess) -> str:
    assert res.returncode == 0, res.stderr
    return re.search(r"^URL=(.*)$", res.stdout, re.M).group(1)


def save_state(tmp: pathlib.Path, args=()) -> None:
    """Run the real state-file write from check_result."""
    body = function_body("check_result")
    m = re.search(r'(write_file "\$STATE_FILE" 0644 <<EOF \|\| true\n.*?\nEOF\n)', body, re.S)
    assert m
    tail = 'IMAGE_REF=img; TARGET_USER=pi; LCD_REBOOT=0; lcd_state=none\n' + m.group(1)
    res = run(tmp, args, tail)
    assert res.returncode == 0, res.stderr


def write_compose(tmp: pathlib.Path, args=()) -> str:
    body = function_body("setup_app")
    m = re.search(r'(write_file "\$\{APP_DIR\}/compose\.yaml" 0644 <<EOF \|\| true\n.*?\nEOF\n)', body, re.S)
    assert m
    tail = 'IMAGE_REF=img; rc4_gid=0; pa_service=""\n' + m.group(1)
    res = run(tmp, args, tail)
    assert res.returncode == 0, res.stderr
    return (tmp / "opt" / "compose.yaml").read_text()


def compose_url(text: str) -> str:
    return re.search(r'^\s*RCRACEHQ_API_URL:\s*"([^"]*)"', text, re.M).group(1)


def test_default_is_prod(tmp_path):
    assert url_of(run(tmp_path)) == PROD
    assert compose_url(write_compose(tmp_path)) == PROD
    save_state(tmp_path)
    assert f"RCRACEHQ_API_URL={PROD}" in (tmp_path / "etc" / "lapcounter-install.conf").read_text()


def test_dev_sets_and_saves_dev(tmp_path):
    assert url_of(run(tmp_path, ["--dev"])) == DEV
    assert compose_url(write_compose(tmp_path, ["--dev"])) == DEV
    save_state(tmp_path, ["--dev"])
    assert f"RCRACEHQ_API_URL={DEV}" in (tmp_path / "etc" / "lapcounter-install.conf").read_text()


def test_later_plain_run_keeps_dev(tmp_path):
    write_compose(tmp_path, ["--dev"])
    save_state(tmp_path, ["--dev"])
    # A plain re-run, the nightly cron, or --unattended remote update.
    for args in ([], ["--no-ap", "--rd-station"], ["--unattended", "current"], ["current"]):
        assert url_of(run(tmp_path, args)) == DEV, args
    assert compose_url(write_compose(tmp_path, ["--no-ap", "--rd-station"])) == DEV
    save_state(tmp_path, ["--no-ap"])
    assert f"RCRACEHQ_API_URL={DEV}" in (tmp_path / "etc" / "lapcounter-install.conf").read_text()


def test_prod_switches_back_and_stays(tmp_path):
    write_compose(tmp_path, ["--dev"])
    save_state(tmp_path, ["--dev"])
    res = run(tmp_path, ["--prod"])
    assert url_of(res) == PROD
    assert "SWITCHED=1" in res.stdout
    assert compose_url(write_compose(tmp_path, ["--prod"])) == PROD
    save_state(tmp_path, ["--prod"])
    assert url_of(run(tmp_path)) == PROD
    assert compose_url(write_compose(tmp_path)) == PROD


def test_switch_to_dev_is_flagged_for_relink(tmp_path):
    write_compose(tmp_path)
    save_state(tmp_path)
    res = run(tmp_path, ["--dev"])
    assert url_of(res) == DEV and "SWITCHED=1" in res.stdout
    write_compose(tmp_path, ["--dev"])
    save_state(tmp_path, ["--dev"])
    assert "SWITCHED=0" in run(tmp_path).stdout   # already on dev: no switch


def test_hand_edited_compose_dev_is_kept(tmp_path):
    """Pointed at dev by editing compose.yaml before --dev existed; no saved value."""
    (tmp_path / "opt").mkdir(exist_ok=True)
    (tmp_path / "opt" / "compose.yaml").write_text(f'      RCRACEHQ_API_URL: "{DEV}"\n')
    assert url_of(run(tmp_path)) == DEV
    # ...unless --prod says otherwise.
    assert url_of(run(tmp_path, ["--prod"])) == PROD


def test_api_url_custom_and_validation(tmp_path):
    custom = "https://api.example.com/stage"
    assert url_of(run(tmp_path, ["--api-url", custom + "/"])) == custom
    assert url_of(run(tmp_path, [f"--api-url={custom}"])) == custom
    save_state(tmp_path, ["--api-url", custom])
    assert url_of(run(tmp_path)) == custom
    for bad in ("http://example.com/api", "example.com", 'https://x.com/"evil', "https://"):
        res = run(tmp_path, ["--api-url", bad])
        assert res.returncode != 0, bad
        assert "https://" in res.stderr


def test_dev_and_prod_together_fail(tmp_path):
    res = run(tmp_path, ["--dev", "--prod"])
    assert res.returncode != 0
    assert "Pick one" in res.stderr


def test_summary_and_help_mention_environment():
    summary = function_body("print_summary")
    assert "RC Race HQ:" in summary and "Settings -> Link" in summary
    help_text = subprocess.run(["bash", str(INSTALL), "--help"], capture_output=True, text=True, check=True).stdout
    for opt in ("--dev", "--prod", "--api-url"):
        assert opt in help_text
    readme = (INSTALL.parent / "README.md").read_text()
    assert "--dev" in readme and DEV in readme
