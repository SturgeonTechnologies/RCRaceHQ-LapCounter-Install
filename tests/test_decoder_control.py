import importlib.machinery
import importlib.util
import io
import json
import pathlib
import subprocess
import sys

import pytest

from test_lapcounter_status import healthy, text

ls = sys.modules["lapcounter_status"]
SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "files" / "lapcounter-decoder-control"


def _load():
    loader = importlib.machinery.SourceFileLoader("lapcounter_decoder_control", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


dc = _load()


def dual(sdr=True, my=True, present=True):
    return healthy(sdr_present=present, decoder_active=present, decoder={
        "source": "both", "online": sdr or my, "noise": -42.0,
        "mylaps": {"online": my, "statusLate": False, "summary": "noise 6 · decoder 273936"},
        "decoders": {
            "openstint": {"online": sdr, "noise": -42.0},
            "mylaps": {"online": my, "noise": 6},
        },
    })


def test_both_decoders_online():
    st = dual()
    boxes = ls.decoder_boxes(st)
    assert [b["key"] for b in boxes] == ["sdr", "mylaps"]
    assert boxes[0]["detail"] == "-42 dBFS"
    assert ls.problems(st) == []
    assert "RTL-SDR / OpenStint: OK" in text(st)
    assert "MyLaps RC4: OK" in text(st)
    ls.draw_screen(st, now=0)


@pytest.mark.parametrize("sdr,my,problem", [
    (False, True, "Decoder silent: no status lines"),
    (True, False, "MyLaps RC4 offline"),
])
def test_each_decoder_reports_its_own_failure(sdr, my, problem):
    assert ls.problems(dual(sdr=sdr, my=my)) == [problem]


def test_both_enabled_warns_when_sdr_is_unplugged():
    assert "SDR not plugged in (USB)" in ls.problems(dual(sdr=False, present=False))


def test_mylaps_only_does_not_warn_about_intentionally_stopped_sdr():
    st = healthy(sdr_present=True, decoder_active=False,
                 decoder={"source": "mylaps", "online": True, "mylaps": {"online": True}})
    assert [b["key"] for b in ls.decoder_boxes(st)] == ["mylaps"]
    assert ls.problems(st) == []


@pytest.mark.parametrize("source,state,expected", [
    ("openstint", "inactive", ["start"]),
    ("both", "inactive", ["start"]),
    ("both", "active", []),
    ("both", "activating", []),
    ("mylaps", "active", ["stop"]),
    ("mylaps", "activating", ["stop"]),
    ("mylaps", "inactive", []),
    (None, "active", []),
    (None, "inactive", []),
])
def test_service_follows_decoder_setting(monkeypatch, source, state, expected):
    monkeypatch.setattr(dc, "desired", lambda: {
        "openstint": "on", "both": "on", "mylaps": "off"}.get(source))
    calls = []

    def run(cmd, **kw):
        if cmd[1] == "is-active":
            return subprocess.CompletedProcess(cmd, 0, stdout=state + chr(10), stderr="")
        calls.append(cmd[1])
        assert cmd[2] == "openstint.service"
        return subprocess.CompletedProcess(cmd, 0)

    monkeypatch.setattr(dc.subprocess, "run", run)
    dc.reconcile()
    assert calls == expected


@pytest.mark.parametrize("source,expected", [
    ("openstint", "on"), ("both", "on"), ("mylaps", "off"), ("unknown", None)])
def test_reads_setting_from_local_app(monkeypatch, source, expected):
    def urlopen(url, timeout):
        assert url.startswith("http://127.0.0.1:")
        return io.BytesIO(json.dumps({"decoder": {"source": source}}).encode())
    monkeypatch.setattr(dc.urllib.request, "urlopen", urlopen)
    assert dc.desired() == expected


def test_unreachable_app_leaves_service_alone(monkeypatch):
    def urlopen(url, timeout):
        raise OSError("down")
    monkeypatch.setattr(dc.urllib.request, "urlopen", urlopen)
    assert dc.desired() is None
