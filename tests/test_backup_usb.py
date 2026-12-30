import importlib.machinery
import importlib.util
import json
import os
import pathlib

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "files" / "lapcounter-backup-usb"
INSTALL = pathlib.Path(__file__).resolve().parents[1] / "install.sh"


def _load():
    loader = importlib.machinery.SourceFileLoader("lapcounter_backup_usb", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


bu = _load()


def setup(tmp_path, monkeypatch):
    data = tmp_path / "data"
    backups = data / "backups"
    backups.mkdir(parents=True)
    media = tmp_path / "media"
    stick = media / "usb-sda1"
    stick.mkdir(parents=True)
    monkeypatch.setattr(bu, "BACKUPS", str(backups))
    monkeypatch.setattr(bu, "STATUS", str(backups / "usb-status.json"))
    monkeypatch.setattr(bu, "MEDIA", str(media))
    monkeypatch.setattr(bu.os.path, "ismount", lambda p: True)
    calls = []

    def fake_remount(path, mode):
        calls.append(mode)
    monkeypatch.setattr(bu, "remount", fake_remount)
    monkeypatch.setattr(bu.subprocess, "run", lambda *a, **k: None)
    return backups, stick, calls


def test_copies_backups_but_not_safety_copies(tmp_path, monkeypatch):
    backups, stick, calls = setup(tmp_path, monkeypatch)
    (backups / "lapcounter-nightly-20261230-030000.lcbak").write_bytes(b"n")
    (backups / "lapcounter-safety-20261230-030000.lcbak").write_bytes(b"s")
    (backups / "status.json").write_text("{}", encoding="utf-8")
    bu.run_once()
    names = sorted(os.listdir(stick / "lapcounter-backups"))
    assert names == ["lapcounter-nightly-20261230-030000.lcbak"]
    assert calls == ["rw", "ro"]
    status = json.loads((backups / "usb-status.json").read_text(encoding="utf-8"))
    assert status["stick"] == "usb-sda1" and "error" not in status
    bu.run_once()  # second pass copies nothing new
    assert calls == ["rw", "ro", "rw", "ro"]


def test_keeps_seven_nightly_on_the_stick(tmp_path, monkeypatch):
    backups, stick, _ = setup(tmp_path, monkeypatch)
    for i in range(9):
        (backups / f"lapcounter-nightly-2026123{i}-030000.lcbak").write_bytes(b"n")
    bu.run_once()
    assert len(os.listdir(stick / "lapcounter-backups")) == 7


def test_no_stick_does_nothing(tmp_path, monkeypatch):
    backups, stick, calls = setup(tmp_path, monkeypatch)
    monkeypatch.setattr(bu.os.path, "ismount", lambda p: False)
    (backups / "lapcounter-nightly-20261230-030000.lcbak").write_bytes(b"n")
    bu.run_once()
    assert calls == []
    assert not (backups / "usb-status.json").exists()


def test_write_failure_is_reported(tmp_path, monkeypatch):
    backups, stick, calls = setup(tmp_path, monkeypatch)
    (backups / "lapcounter-nightly-20261230-030000.lcbak").write_bytes(b"n")

    def boom(path, mode):
        calls.append(mode)
        if mode == "rw":
            raise OSError("read-only")
    monkeypatch.setattr(bu, "remount", boom)
    bu.run_once()
    status = json.loads((backups / "usb-status.json").read_text(encoding="utf-8"))
    assert status["error"] == "Couldn't write to the USB stick"


def test_installer_sets_up_the_helper():
    text = INSTALL.read_text(encoding="utf-8")
    assert "files/lapcounter-backup-usb" in text
    assert "lapcounter-backup-usb.service" in text
    assert "    setup_backup_usb\n" in text
