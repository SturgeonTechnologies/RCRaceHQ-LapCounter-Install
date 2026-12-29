"""Tests for files/lapcounter-status (render + problem detection, no hardware)."""

import importlib.machinery
import importlib.util
import pathlib
import sys

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "files" / "lapcounter-status"


def _load():
    loader = importlib.machinery.SourceFileLoader("lapcounter_status", str(SCRIPT))
    spec = importlib.util.spec_from_loader("lapcounter_status", loader)
    module = importlib.util.module_from_spec(spec)
    sys.modules["lapcounter_status"] = module
    loader.exec_module(module)
    return module


ls = _load()

import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def pi_with_wifi(monkeypatch):
    """The original tests describe a Pi that has wlan0, where the Wi-Fi
    section is shown. Tests for the no-Wi-Fi case override this."""
    monkeypatch.setattr(ls, "wifi_hardware_present", lambda: True)


def healthy(**kw):
    base = dict(host="race-pi", wired_ip="192.168.1.20", wired_link=True, internet=True,
                wifi_on=True, wifi_up=True, ssid="RC Race Event", wifi_clients=3,
                sdr_present=True, decoder_active=True, portal_active=True, app_ok=True,
                decoder={"online": True, "noise": -41.2})
    base.update(kw)
    return ls.State(**base)


def text(st):
    return "\n".join(ls.render(st, 60))


def test_all_ok_shows_ip_ssid_and_noise():
    out = text(healthy())
    assert "Wired  192.168.1.20  (internet)" in out
    assert "Wi-Fi  RC Race Event" in out
    assert "3 joined" in out
    assert "Race   none yet" in out
    assert "All OK  noise -41 dBFS" in out
    assert "PROBLEMS" not in out


def test_offline_wired():
    out = text(healthy(wired_ip=None, wired_link=False, internet=False))
    assert "Wired  OFFLINE (no cable)" in out
    out = text(healthy(wired_ip=None, wired_link=True))
    assert "cable in, no address" in out


def test_sdr_unplugged_is_a_problem():
    st = healthy(sdr_present=False, decoder={"online": False})
    assert ls.problems(st)[0] == "SDR not plugged in (USB)"
    # Not also reported as "decoder silent": the SDR is the cause.
    assert not any("silent" in p for p in ls.problems(st))


def test_decoder_stopped_and_silent():
    assert "Decoder stopped" in ls.problems(healthy(decoder_active=False))
    assert any("silent" in p for p in ls.problems(healthy(decoder={"online": False})))


def test_noisy_rf():
    assert any(p.startswith("Noisy RF: -20") for p in ls.problems(healthy(decoder={"online": True, "noise": -20.0})))
    assert not ls.problems(healthy(decoder={"online": True, "noise": -38.0}))


MY_OK = {"online": True, "statusLate": False, "decoderId": "1234567",
         "summary": "noise 20 · 31C · 12.1V · #1234567"}


def mylaps(my=None, **kw):
    dec = {"source": "mylaps", "online": True, "mylaps": dict(MY_OK, **(my or {}))}
    base = dict(sdr_present=False, decoder_active=False, decoder=dec)
    base.update(kw)
    return healthy(**base)


def both(my=None, sdr=None, **kw):
    dec = {"source": "mylaps", "mylaps": dict(MY_OK, **(my or {}))}
    base = dict(sdr_present=True, decoder_active=True, decoder=dec)
    base.update(kw)
    return healthy(**base)


def test_rtl_sdr_only_unchanged():
    st = healthy(decoder={"source": "openstint", "online": True, "noise": -41.2})
    assert [b["key"] for b in ls.decoder_boxes(st)] == ["sdr"]
    assert not ls.problems(st)
    assert "All OK  noise -41 dBFS" in text(st)


def test_mylaps_only_ok_has_no_sdr_errors():
    st = mylaps()
    assert [b["key"] for b in ls.decoder_boxes(st)] == ["mylaps"]
    assert ls.problems(st) == []
    out = text(st)
    assert "SDR" not in out and "Decoder stopped" not in out
    assert "MyLaps RC4: OK" in out and "12.1V" in out
    px = ls.draw_screen(st, now=0).getpixel((460, 306))
    assert px[1] > px[0]


@pytest.mark.parametrize("my", [{"online": False}, {"statusLate": True}])
def test_mylaps_only_offline_or_late_is_red(my):
    st = mylaps(my)
    found = ls.problems(st)
    assert len(found) == 1 and found[0].startswith("MyLaps RC4")
    assert "SDR not plugged in (USB)" not in found
    px = ls.draw_screen(st, now=0).getpixel((460, 306))
    assert px[0] > px[1]
    assert "MyLaps RC4: PROBLEM" in text(st)


def live_mylaps(online=True, late=False, sdr=False):
    """The decoder object as /api/live returns it: connection state is top-level."""
    return healthy(sdr_present=sdr, decoder_active=sdr, decoder={
        "updated_at_ms": 100_000, "noise": 6, "received": 23, "processed": 1,
        "learn_event": None, "learn_transponder": None, "learn_at_ms": None,
        "online": online, "seen": True, "age_s": 1.0, "source": "mylaps",
        "mylaps": {"summary": "noise 6 · 30 °C · 12.1 V · no GPS · decoder 273936",
                   "noise": 6, "decoderId": 273936, "statusLate": late},
    })


@pytest.mark.parametrize("sdr", [False, True])
@pytest.mark.parametrize("online,late,expected", [
    (True, False, []),
    (False, False, ["MyLaps RC4 offline"]),
    (False, True, ["MyLaps RC4 offline"]),
    (True, True, ["MyLaps RC4 status late"]),
])
def test_live_api_mylaps_status(sdr, online, late, expected):
    st = live_mylaps(online=online, late=late, sdr=sdr)
    assert "online" not in st.decoder["mylaps"]
    assert ls.mylaps_online(st) is online
    box = next(b for b in ls.decoder_boxes(st) if b["key"] == "mylaps")
    assert box["issues"] == expected
    assert box["detail"] == "noise 6 · 30 °C · 12.1 V · no GPS · decoder 273936"
    assert ls.problems(st) == expected
    if sdr:
        assert ls.decoder_boxes(st)[0]["issues"] == []
    else:
        px = ls.draw_screen(st, now=0).getpixel((460, 306))
        if expected:
            assert px[0] > px[1]
            assert "MyLaps RC4: PROBLEM" in text(st)
        else:
            assert px[1] > px[0]
            assert "MyLaps RC4: OK" in text(st)
    if not expected:
        assert any("decoder 273936" in part for part, _ in ls.status_strip(st))


@pytest.mark.parametrize("top,explicit", [(True, False), (False, True), (True, None)])
def test_explicit_mylaps_online_takes_precedence(top, explicit):
    st = live_mylaps(online=top, sdr=True)
    st.decoder["mylaps"]["online"] = explicit
    assert ls.mylaps_online(st) is bool(explicit)
    assert ls.problems(st) == ([] if explicit else ["MyLaps RC4 offline"])


def test_live_api_mylaps_never_seen():
    st = healthy(sdr_present=False, decoder_active=False,
                 decoder={"online": False, "seen": False, "source": "mylaps"})
    assert not ls.mylaps_online(st)
    assert ls.problems(st) == ["MyLaps RC4 offline"]
    assert ls.mylaps_summary(st) == ""


def test_mylaps_summary_falls_back_to_decoder_id():
    st = live_mylaps()
    st.decoder["mylaps"]["summary"] = ""
    assert ls.mylaps_summary(st) == "decoder 273936"


def test_mylaps_online_does_not_use_sdr_status():
    st = healthy(decoder={"source": "openstint", "online": True, "noise": -41.2})
    assert not ls.mylaps_online(st)
    assert ls.problems(st) == []


def test_mylaps_not_online_when_app_down_or_decoder_empty():
    assert not ls.mylaps_online(ls.State())
    assert not ls.mylaps_online(healthy(decoder={}))
    down = healthy(app_ok=False, decoder={})
    assert not ls.mylaps_online(down)
    assert ls.problems(down) == ["App not answering"]
    for explicit in (False, True):
        st = live_mylaps()
        st.app_ok = False
        if explicit:
            st.decoder["mylaps"]["online"] = True
        assert not ls.mylaps_online(st)
        assert ls.problems(st) == ["MyLaps RC4 offline", "App not answering"]


def test_both_decoders_ok_split_boxes_green():
    st = both()
    assert [b["key"] for b in ls.decoder_boxes(st)] == ["sdr", "mylaps"]
    assert ls.problems(st) == []
    img = ls.draw_screen(st, now=0)
    for x in (60, 420):
        px = img.getpixel((x, 306))
        assert px[1] > px[0]
    assert img.getpixel((240, 306)) == ls.BG  # gap between the two boxes


def test_both_decoders_one_red_one_green():
    # MyLaps offline, SDR healthy.
    st = both({"online": False})
    img = ls.draw_screen(st, now=0)
    left, right = img.getpixel((60, 306)), img.getpixel((420, 306))
    assert left[1] > left[0] and right[0] > right[1]
    assert ls.problems(st) == ["MyLaps RC4 offline"]
    # SDR service stopped, MyLaps healthy.
    st = both(decoder_active=False)
    st.decoder["source"] = "both"  # both enabled, so a stopped SDR is a problem
    img = ls.draw_screen(st, now=0)
    left, right = img.getpixel((60, 306)), img.getpixel((420, 306))
    assert left[0] > left[1] and right[1] > right[0]
    assert ls.problems(st) == ["Decoder stopped"]


def test_both_decoders_other_problem_strip():
    st = both(portal_active=False)
    assert ls.problems(st) == ["Web portal (port 80) stopped"]
    img = ls.draw_screen(st, now=0)
    px = img.getpixel((300, 306))
    assert px[0] > px[1]


def test_app_and_portal_down():
    found = ls.problems(healthy(app_ok=False, portal_active=False, decoder={}))
    assert "App not answering" in found
    assert "Web portal (port 80) stopped" in found


def test_wifi_off_and_down():
    off = text(healthy(wifi_on=False))
    assert "Wi-Fi" not in off
    assert "Wired  192.168.1.20" in off
    st = healthy(wifi_up=False)
    assert "DOWN" in text(st)
    assert "Event Wi-Fi is down" in ls.problems(st)


def test_running_race():
    race = {"phase": "running", "title": "Stock Rock Crawlers A-Main", "nowMs": 10_000,
            "timeUpAtMs": 100_000, "standings": [{"racerName": "Riley", "laps": 4}]}
    out = text(healthy(race=race))
    assert "Race   RACING" in out
    assert "Stock Rock Crawlers A-Main" in out
    assert "1:30 left" in out
    assert "1st Riley (4 laps)" in out


def test_countdown():
    race = {"phase": "countdown", "title": "Q1", "nowMs": 0, "goAtMs": 12_000, "standings": []}
    assert "starts in 0:12" in text(healthy(race=race))


def test_lines_fit_width():
    st = healthy(ssid="x" * 80, race={"phase": "finished", "title": "y" * 80, "nowMs": 0})
    assert all(len(line) <= 30 for line in ls.render(st, 30))


def test_lease_count(tmp_path):
    f = tmp_path / "leases"
    f.write_text("0 aa:bb 10.77.0.50 phone *\n9999999999 cc:dd 10.77.0.51 tab *\n1 ee:ff 10.77.0.52 old *\n")
    assert ls.lease_count(str(f)) == 2


def test_paint_marks_problems_red():
    out = ls.paint([" ! SDR not plugged in (USB)", "All OK"])
    assert ls.RED in out and ls.GREEN in out


# ── Graphics ────────────────────────────────────────────────────────────────

PIL = pytest.importorskip("PIL")


RACING = {"phase": "running", "title": "Stock Rock Crawlers Q2", "nowMs": 0,
          "timeUpAtMs": 185000, "standings": [{"racerName": "Riley Schuit", "laps": 7}]}


@pytest.mark.parametrize("st", [
    healthy(),
    healthy(race=RACING),
    healthy(sdr_present=False, decoder={"online": False}, wired_ip=None),
    healthy(decoder={"online": True, "noise": -24.0}),
    healthy(app_ok=False, portal_active=False, sdr_present=False, decoder_active=False,
            wifi_up=False, host="a-very-long-hostname-that-will-not-fit-the-header"),
])
def test_draw_screen_is_lcd_sized(st):
    img = ls.draw_screen(st, now=0)
    assert img.size == (480, 320)
    assert img.mode == "RGB"


def test_problems_panel_is_red_and_ok_panel_green():
    ok = ls.draw_screen(healthy(), now=0).getpixel((240, 300))
    bad = ls.draw_screen(healthy(sdr_present=False), now=0).getpixel((240, 300))
    assert ok[1] > ok[0]
    assert bad[0] > bad[1]


def test_rgb565_little_endian():
    from PIL import Image
    px = [ls.to_rgb565(Image.new("RGB", (1, 1), c)).hex()
          for c in ((255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255))]
    assert px == ["00f8", "e007", "1f00", "ffff"]


def _fake_fb(tmp_path, monkeypatch, size="480,320", bpp="16", stride="960"):
    info = tmp_path / "sys/class/graphics/fb0"
    info.mkdir(parents=True)
    (info / "virtual_size").write_text(size)
    (info / "bits_per_pixel").write_text(bpp)
    (info / "stride").write_text(stride)
    dev = tmp_path / "fb0"
    dev.write_bytes(b"")
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    return dev


def test_framebuffer_writes_whole_frame_once(tmp_path, monkeypatch):
    dev = _fake_fb(tmp_path, monkeypatch)
    fb = ls.Framebuffer(str(dev))
    img = ls.draw_screen(healthy(), now=0)
    fb.show(img)
    assert dev.stat().st_size == 480 * 320 * 2
    dev.write_bytes(b"")
    fb.show(img)  # unchanged frame: nothing written
    assert dev.stat().st_size == 0


def test_framebuffer_scales_and_pads_32bpp(tmp_path, monkeypatch):
    dev = _fake_fb(tmp_path, monkeypatch, size="800,480", bpp="32", stride="3328")
    ls.Framebuffer(str(dev)).show(ls.draw_screen(healthy(), now=0))
    assert dev.stat().st_size == 3328 * 480


def test_text_mode_forced(monkeypatch):
    monkeypatch.setenv("STATUS_MODE", "text")
    assert ls.open_framebuffer() is None


def _fbs(tmp_path, monkeypatch, **names):
    for dev, name in names.items():
        info = tmp_path / "sys/class/graphics" / dev
        info.mkdir(parents=True)
        (info / "name").write_text(name)
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    monkeypatch.setattr(ls, "FB_DEV", "")


def test_find_framebuffer_prefers_spi_lcd(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch, fb0="vc4drmfb", fb1="fb_ili9486")
    assert ls.find_framebuffer() == "/dev/fb1"


def test_find_framebuffer_hdmi_only(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch, fb0="vc4drmfb")
    assert ls.find_framebuffer() == "/dev/fb0"


def test_find_framebuffer_none(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch)
    assert ls.find_framebuffer() is None


def test_find_framebuffer_waits_for_lcd(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch, fb0="vc4drmfb")
    slept = []

    def appear(_):
        slept.append(1)
        info = tmp_path / "sys/class/graphics/fb1"
        info.mkdir(parents=True, exist_ok=True)
        (info / "name").write_text("fb_ili9486")

    assert ls.find_framebuffer(wait_s=30, sleep=appear) == "/dev/fb1"
    assert slept == [1]


def test_find_framebuffer_env_override(monkeypatch):
    monkeypatch.setattr(ls, "FB_DEV", "/dev/fb7")
    assert ls.find_framebuffer() == "/dev/fb7"


# ── Both screens: LCD dashboard + HDMI race view ────────────────────────────

def test_find_screens_lcd_and_hdmi(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch, fb0="vc4drmfb", fb1="fb_ili9486")
    assert ls.find_screens() == [("/dev/fb0", "hdmi"), ("/dev/fb1", "lcd")]


def test_find_screens_waits_for_lcd(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch, fb0="vc4drmfb")

    def appear(_):
        info = tmp_path / "sys/class/graphics/fb1"
        info.mkdir(parents=True, exist_ok=True)
        (info / "name").write_text("fb_ili9486")

    assert [k for _, k in ls.find_screens(wait_s=30, sleep=appear)] == ["hdmi", "lcd"]


def test_find_screens_env_override(tmp_path, monkeypatch):
    _fbs(tmp_path, monkeypatch, fb0="vc4drmfb", fb1="fb_ili9486")
    monkeypatch.setattr(ls, "FB_DEV", "/dev/fb1")
    assert ls.find_screens() == [("/dev/fb1", "lcd")]


TWELVE = {"phase": "running", "title": "2WD Buggy A-Main", "nowMs": 0, "timeUpAtMs": 300000,
          "standings": [{"racerName": f"Racer {i}", "place": i, "laps": 20 - i,
                         "totalMs": 300000 + i * 900, "lastLapMs": 15000 + i * 10,
                         "bestLapMs": 14500 + i * 10} for i in range(1, 14)]}


@pytest.mark.parametrize("size", [(1280, 720), (1920, 1080), (1024, 768)])
@pytest.mark.parametrize("st", [
    healthy(),
    healthy(race=TWELVE),
    healthy(race={"phase": "countdown", "title": "Q1", "nowMs": 0, "goAtMs": 15000,
                  "standings": [{"racerName": "A", "grid": 1}]}),
    healthy(sdr_present=False, wired_ip=None, decoder={"online": False}),
])
def test_draw_hdmi_any_size(st, size):
    assert ls.draw_hdmi(st, *size, now=0).size == size


def test_status_strip_flags_problems():
    ok = ls.status_strip(healthy())
    assert ok[-1] == ("All OK", ls.OKC)
    bad = ls.status_strip(healthy(sdr_present=False))
    assert bad[-1][1] == ls.BAD and "SDR not plugged in" in bad[-1][0]


def test_laptime_formats():
    assert ls._laptime(14523) == "14.523"
    assert ls._laptime(75250) == "1:15.250"
    assert ls._laptime(None) == "–"
    assert ls._total(305400) == "5:05.4"


# ── QR code on HDMI ─────────────────────────────────────────────────────────

def _has_qr(st):
    ls.QR_CACHE.clear()
    img = ls.draw_hdmi(st, 1280, 720, now=0)
    return dict((c, n) for n, c in img.getcolors(1 << 24)).get((255, 255, 255), 0) > 10000


@pytest.mark.parametrize("phase,shown", [
    (None, True), ("finished", True), ("countdown", False), ("running", False),
    ("finishing", False),
])
def test_qr_shows_between_races(phase, shown):
    pytest.importorskip("qrcode")
    race = {**TWELVE, "phase": phase} if phase else None
    assert _has_qr(healthy(race=race, wifi_on=True, wifi_up=True)) is shown


def test_no_qr_without_event_wifi():
    assert not _has_qr(healthy(race=None, wifi_on=False, wifi_up=False))


def test_hdmi_draws_without_qrcode_package(monkeypatch):
    monkeypatch.setitem(sys.modules, "qrcode", None)
    assert not _has_qr(healthy(race=None, wifi_on=True, wifi_up=True))


EVENT = {"eventId": "ev1", "title": "Fall Series #3", "eventUrl": "https://nctracing.com/events/ev1"}


def test_qr_opens_the_event_page_once_an_event_is_checked_out():
    assert ls.qr_target(healthy()) == ls.RACE_URL
    assert ls.qr_target(healthy(event=EVENT)) == EVENT["eventUrl"]


def test_event_qr_shows_without_event_wifi():
    pytest.importorskip("qrcode")
    assert _has_qr(healthy(race=None, wifi_on=False, wifi_up=False, event=EVENT))
    assert not _has_qr(healthy(race={**TWELVE, "phase": "running"}, event=EVENT))


def test_qr_block_no_longer_spells_out_the_pi_address(monkeypatch):
    pytest.importorskip("qrcode")
    said = []
    from PIL import ImageDraw
    orig = ImageDraw.ImageDraw.text
    monkeypatch.setattr(ImageDraw.ImageDraw, "text", lambda self, xy, txt, *a, **kw: (said.append(txt), orig(self, xy, txt, *a, **kw))[1])
    for st in (healthy(race=None), healthy(race=None, event=EVENT)):
        said.clear()
        ls.QR_CACHE.clear()
        ls.draw_hdmi(st, 1280, 720, now=0)
        assert not any(ls.RACE_NAME in str(x) for x in said)
    assert "Scan to view event" in said and "Fall Series #3" in said


def test_collect_keeps_only_http_event_links(monkeypatch):
    answers = {"/healthz": {"ok": True}, "/api/live": {}, "/api/race/current": {"phase": None}}
    for ev, kept in ((EVENT, True), ({**EVENT, "eventUrl": "javascript:x"}, False), (None, False)):
        monkeypatch.setattr(ls, "get_json", lambda path, ev=ev: {"event": ev} if path == "/api/event/current" else answers.get(path))
        assert (ls.collect().event is not None) is kept


# ── Touch controls (#115) ───────────────────────────────────────────────────

import os  # noqa: E402
import struct as _struct  # noqa: E402

BITS = _struct.calcsize("@L") * 8


def _bitmap(*bits):
    value = 0
    for b in bits:
        value |= 1 << b
    words = []
    v = value
    while True:
        words.append(v & ((1 << BITS) - 1))
        v >>= BITS
        if not v:
            break
    width = BITS // 4
    return " ".join(f"{w:0{width}x}" for w in reversed(words))


def _input_dev(tmp_path, n, abs_bits=(), key_bits=(), props=None, present=True):
    dev = tmp_path / "sys/class/input" / f"event{n}" / "device"
    (dev / "capabilities").mkdir(parents=True)
    (dev / "capabilities/abs").write_text(_bitmap(*abs_bits))
    (dev / "capabilities/key").write_text(_bitmap(*key_bits))
    if props is not None:
        (dev / "properties").write_text(_bitmap(*props))
    inp = tmp_path / "input"
    inp.mkdir(exist_ok=True)
    if present:
        (inp / f"event{n}").write_bytes(b"")


def _events(*records):
    return b"".join(ls.EVENT_STRUCT.pack(0, 0, t, c, v) for t, c, v in records)


def test_parse_bitmap_words():
    assert ls.parse_bitmap(_bitmap(0, 1, 53, 54)) == (1 | 2 | 1 << 53 | 1 << 54)
    assert ls.parse_bitmap("") == 0
    assert ls.parse_bitmap("zz") == 0


def test_classify_multitouch_single_touch_and_others():
    mt = ls.parse_bitmap(_bitmap(ls.ABS_MT_POSITION_X, ls.ABS_MT_POSITION_Y))
    st_abs = ls.parse_bitmap(_bitmap(ls.ABS_X, ls.ABS_Y))
    touch = ls.parse_bitmap(_bitmap(ls.BTN_TOUCH))
    assert ls.classify_input(mt, 0) == "mt"
    assert ls.classify_input(st_abs, touch) == "st"
    assert ls.classify_input(st_abs, 0) is None  # joystick axes, no BTN_TOUCH
    assert ls.classify_input(0, ls.parse_bitmap(_bitmap(30))) is None  # keyboard
    # Touchpad: MT axes but a pointer, not direct.
    assert ls.classify_input(mt, touch, ls.parse_bitmap(_bitmap(0))) is None
    assert ls.classify_input(mt, touch, ls.parse_bitmap(_bitmap(1))) == "mt"


def test_find_touch_devices(tmp_path, monkeypatch):
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    _input_dev(tmp_path, 0, key_bits=(30, 31))  # keyboard
    _input_dev(tmp_path, 1, abs_bits=(0, 1), key_bits=(ls.BTN_TOUCH,))  # resistive
    _input_dev(tmp_path, 2, abs_bits=(ls.ABS_MT_POSITION_X, ls.ABS_MT_POSITION_Y), props=(1,))
    _input_dev(tmp_path, 3, abs_bits=(ls.ABS_MT_POSITION_X, ls.ABS_MT_POSITION_Y), present=False)
    got = ls.find_touch_devices(tmp_path / "input", tmp_path / "sys", override="")
    names = [(pathlib.Path(p).name, k) for p, k in got]
    assert names == [("event1", "st"), ("event2", "mt")]


def test_find_touch_devices_none_and_override(tmp_path, monkeypatch):
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    assert ls.find_touch_devices(tmp_path / "input", tmp_path / "sys", override="") == []
    dev = tmp_path / "event9"
    assert ls.find_touch_devices(override=str(dev)) == []
    dev.write_bytes(b"")
    assert ls.find_touch_devices(override=str(dev)) == [(str(dev), "mt")]


def test_input_event_layout_matches_kernel():
    assert ls.EVENT_STRUCT.size == 2 * _struct.calcsize("@l") + 8
    assert ls.eviocgabs(ls.ABS_X) == (2 << 30) | (24 << 16) | (ord("E") << 8) | 0x40


def test_scale_axis():
    assert ls.scale_axis(0, 0, 4095, 480) == 0
    assert ls.scale_axis(4095, 0, 4095, 480) == 479
    assert ls.scale_axis(2048, 0, 4095, 481) == 240
    assert ls.scale_axis(9999, 0, 4095, 480) == 479
    assert ls.scale_axis(5, 10, 10, 480) == 0


def test_multitouch_protocol_b_tap_on_release_scaled():
    p = ls.TouchParser("mt", 480, 320, (0, 4095), (0, 4095))
    data = _events((ls.EV_ABS, ls.ABS_MT_SLOT, 0),
                   (ls.EV_ABS, ls.ABS_MT_TRACKING_ID, 7),
                   (ls.EV_ABS, ls.ABS_MT_POSITION_X, 4095),
                   (ls.EV_ABS, ls.ABS_MT_POSITION_Y, 0),
                   (ls.EV_KEY, ls.BTN_TOUCH, 1),
                   (ls.EV_SYN, ls.SYN_REPORT, 0))
    assert p.feed_bytes(data, 1.0) == []  # nothing until release
    up = _events((ls.EV_ABS, ls.ABS_MT_TRACKING_ID, -1),
                 (ls.EV_KEY, ls.BTN_TOUCH, 0),
                 (ls.EV_SYN, ls.SYN_REPORT, 0))
    assert p.feed_bytes(up, 1.1) == [(479, 0)]
    # Debounce: a second tap right away is dropped.
    assert p.feed_bytes(data, 1.15) == []
    assert p.feed_bytes(up, 1.2) == []
    assert p.feed_bytes(data, 2.0) == []
    assert p.feed_bytes(up, 2.1) == [(479, 0)]


def test_multitouch_protocol_a_release_on_empty_frame():
    p = ls.TouchParser("mt", 800, 480, (0, 799), (0, 479))
    down = _events((ls.EV_ABS, ls.ABS_MT_POSITION_X, 100),
                   (ls.EV_ABS, ls.ABS_MT_POSITION_Y, 200),
                   (ls.EV_SYN, ls.SYN_MT_REPORT, 0),
                   (ls.EV_ABS, ls.ABS_MT_POSITION_X, 700),  # second finger ignored
                   (ls.EV_ABS, ls.ABS_MT_POSITION_Y, 400),
                   (ls.EV_SYN, ls.SYN_MT_REPORT, 0),
                   (ls.EV_SYN, ls.SYN_REPORT, 0))
    assert p.feed_bytes(down, 1.0) == []
    up = _events((ls.EV_SYN, ls.SYN_REPORT, 0))
    assert p.feed_bytes(up, 1.2) == [(100, 200)]


def test_single_touch_tap():
    p = ls.TouchParser("st", 1024, 600, (0, 1023), (0, 599))
    data = _events((ls.EV_KEY, ls.BTN_TOUCH, 1), (ls.EV_ABS, ls.ABS_X, 512),
                   (ls.EV_ABS, ls.ABS_Y, 599), (ls.EV_SYN, ls.SYN_REPORT, 0))
    assert p.feed_bytes(data, 0.0) == []
    assert p.feed_bytes(_events((ls.EV_KEY, ls.BTN_TOUCH, 0), (ls.EV_SYN, ls.SYN_REPORT, 0)), 0.5) == [(512, 599)]


def test_partial_event_bytes_ignored():
    p = ls.TouchParser("st", 100, 100, (0, 99), (0, 99))
    assert p.feed_bytes(b"\0\0\0", 0.0) == []


def test_touch_input_survives_missing_and_removed_devices(tmp_path, monkeypatch):
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    monkeypatch.setattr(ls, "INPUT_DIR", tmp_path / "input")
    monkeypatch.setattr(ls, "TOUCH_DEV", "")
    t = ls.TouchInput(480, 320)
    t.scan(0.0)
    assert t.devices == {} and t.fds() == []
    assert t.read_taps() == []
    _input_dev(tmp_path, 0, abs_bits=(ls.ABS_MT_POSITION_X, ls.ABS_MT_POSITION_Y))
    t.scan(1.0)  # throttled: no rescan yet
    assert t.devices == {}
    t.scan(10.0)
    assert len(t.devices) == 1
    # The node isn't a real evdev device here: reading it must not raise.
    t.read_taps()
    # Unplugged: dropped on the next scan, and reads stay safe.
    (tmp_path / "input/event0").unlink()
    t.scan(20.0)
    assert t.devices == {}
    assert t.read_taps() == []
    t.close()


def test_touch_input_skips_unopenable_device(tmp_path, monkeypatch):
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    monkeypatch.setattr(ls, "INPUT_DIR", tmp_path / "input")
    monkeypatch.setattr(ls, "TOUCH_DEV", "")
    _input_dev(tmp_path, 0, abs_bits=(ls.ABS_MT_POSITION_X, ls.ABS_MT_POSITION_Y))
    real_open = os.open

    def deny(path, flags, *a):
        if str(path).endswith("event0"):
            raise PermissionError(path)
        return real_open(path, flags, *a)
    monkeypatch.setattr(ls.os, "open", deny)
    t = ls.TouchInput(480, 320)
    t.scan(0.0)
    assert t.devices == {}


def test_touch_forced_modes(monkeypatch):
    monkeypatch.setattr(ls, "TOUCH_MODE", "off")
    assert ls.touch_forced() is False
    monkeypatch.setattr(ls, "TOUCH_MODE", "on")
    assert ls.touch_forced() is True
    monkeypatch.setattr(ls, "TOUCH_MODE", "auto")
    assert ls.touch_forced() is None


def test_touch_screens_placement():
    assert ls.touch_screens(["hdmi"], False) == [False]
    assert ls.touch_screens(["hdmi"], True) == [True]  # DSI/HDMI touch panel
    assert ls.touch_screens(["lcd"], True) == [True]
    assert ls.touch_screens(["hdmi", "lcd"], True) == [True, False]
    assert ls.touch_screens(["hdmi", "lcd"], False) == [False, False]


def test_no_touch_output_unchanged(monkeypatch):
    st = healthy()
    fb = type("FB", (), {"width": 1280, "height": 720})()
    assert ls.touch_screens(["hdmi"], False) == [False]
    assert ls.draw_for(st, fb, "hdmi").tobytes() == ls.draw_hdmi(st, 1280, 720).tobytes()
    assert ls.draw_for(st, fb, "lcd").tobytes() == ls.draw_screen(st).tobytes()


@pytest.mark.parametrize("size", [(480, 320), (800, 480), (1024, 600), (1280, 800)])
def test_tab_hit_testing(size):
    w, h = size
    rects = ls.tab_rects(w, h)
    assert list(rects) == ["status", "passes", "rdqr", "system"]
    bar = ls.tab_bar_height(h)
    assert bar >= 48 or h < 320
    if size == (480, 320):
        assert bar >= 48
    for i, tab in enumerate(ls.TABS):
        x = int((i + 0.5) * w / 4)
        assert ls.tab_at(x, h - 1, w, h) == tab
        assert ls.tab_at(x, h - bar, w, h) == tab
    assert ls.tab_at(10, h - bar - 1, w, h) is None
    assert rects["system"][2] == w


def test_tab_navigation():
    ui = ls.TouchUI(clock=lambda: 0.0)
    w, h = 480, 320
    for i, tab in enumerate(ls.TABS):
        ui.tap(int((i + 0.5) * w / 4), h - 5, w, h)
        assert ui.tab == tab
    ui.tap(10, 10, w, h)
    assert ui.tab == "system"


# Wi-Fi auto-hide

def test_wifi_hidden_without_wlan(tmp_path, monkeypatch):
    monkeypatch.undo()
    net = tmp_path / "sys/class/net"
    net.mkdir(parents=True)
    (net / "eth0").mkdir()
    (net / "lo").mkdir()
    monkeypatch.setattr(ls, "SYS", tmp_path / "sys")
    assert ls.wifi_hardware_present() is False
    st = healthy(wifi_on=False)
    assert "Wi-Fi" not in text(st)
    assert "Wired  192.168.1.20" in text(st)
    assert not any("Wi-Fi" in t for t, _ in ls.status_strip(healthy()))
    assert "Event Wi-Fi is down" not in ls.problems(healthy(wifi_up=False))
    (net / "wlan0").mkdir()
    assert ls.wifi_hardware_present() is True
    assert "Wi-Fi" not in text(st)
    assert "RC Race Event" in text(healthy())
    assert any("RC Race Event" in t for t, _ in ls.status_strip(healthy()))
    assert "Event Wi-Fi is down" in ls.problems(healthy(wifi_up=False))


def test_wifi_hidden_dashboard_differs_only_in_network_card(monkeypatch):
    shown = ls.draw_screen(healthy(wifi_on=True), now=0)
    monkeypatch.setattr(ls, "wifi_hardware_present", lambda: False)
    hidden = ls.draw_screen(healthy(wifi_on=False), now=0)
    assert shown.tobytes() != hidden.tobytes()
    # Outside the Wi-Fi rows of the network card the image is identical.
    from PIL import ImageChops
    diff = ImageChops.difference(shown, hidden).getbbox()
    assert diff is not None and diff[0] >= 8 and diff[2] <= 236 and diff[1] >= 110 and diff[3] <= 182


def test_no_ap_status_hides_event_wifi(tmp_path, monkeypatch):
    pytest.importorskip("PIL")
    conf = tmp_path / "lapcounter-install.conf"
    conf.write_text("EVENT_WIFI=off" + chr(10) + "SSID=RC Race Event" + chr(10))
    real = ls.install_state
    monkeypatch.setattr(ls, "install_state", lambda: real(str(conf)))
    collected = ls.collect()
    assert collected.wifi_on is False
    off = healthy(wifi_on=collected.wifi_on, wifi_up=False)
    assert "Wi-Fi" not in text(off)
    assert "RC Race Event" not in text(off)
    assert not any("Wi-Fi" in t for t, _ in ls.status_strip(off))
    assert "Event Wi-Fi is down" not in ls.problems(off)
    # Same picture as a Pi without Wi-Fi hardware, including the touchscreen tabs.
    touch = ls.TouchUI()
    dashboard = ls.draw_screen(off, now=0).tobytes()
    touchscreen = ls.draw_touch(off, touch, 480, 320, now=0).tobytes()
    monkeypatch.setattr(ls, "wifi_hardware_present", lambda: False)
    assert dashboard == ls.draw_screen(off, now=0).tobytes()
    assert touchscreen == ls.draw_touch(off, touch, 480, 320, now=0).tobytes()


# Passes

LIVE = {"decoder": {}, "passings": [
    {"id": 1, "transponder": "111", "kind": "lap", "rssi": -50, "hits": 3, "received_at_ms": 1_000_000},
    {"id": 2, "transponder": "222", "kind": "lap", "rssi": -60, "hits": None, "received_at_ms": 1_002_000},
    {"id": 3, "transponder": "333", "kind": "lap", "rssi": -55, "hits": 2, "received_at_ms": 1_004_000},
]}
RACE_NAMES = {"phase": "running", "standings": [{"transponder": "222", "racerName": "Riley"}]}


def test_pass_rows_newest_first_with_names():
    rows = ls.pass_rows(LIVE, RACE_NAMES)
    assert [r["transponder"] for r in rows] == ["333", "222", "111"]
    assert rows[1]["name"] == "Riley"
    assert rows[0]["name"] == ""
    assert rows[2]["hits"] == 3 and rows[1]["hits"] is None
    assert len(ls.pass_rows({"passings": [dict(LIVE["passings"][0], id=i) for i in range(30)]}, None)) == 10


def test_pass_rows_missing_app():
    assert ls.pass_rows(None, None) is None
    assert ls.pass_rows({"passings": []}, None) == []


def test_age_text():
    assert ls.age_text(1000, 4000) == "3 s ago"
    assert ls.age_text(0, 125_000) == "2 min ago"
    assert ls.age_text(None, 0) == ""


def _said(monkeypatch):
    said = []
    from PIL import ImageDraw
    orig = ImageDraw.ImageDraw.text
    monkeypatch.setattr(ImageDraw.ImageDraw, "text",
                        lambda self, xy, txt, *a, **kw: (said.append(str(txt)), orig(self, xy, txt, *a, **kw))[1])
    return said


@pytest.mark.parametrize("size", [(480, 320), (1024, 600)])
def test_passes_tab_rendering(monkeypatch, size):
    said = _said(monkeypatch)
    ui = ls.TouchUI()
    ui.tab = "passes"
    ui.passes = ls.pass_rows(LIVE, RACE_NAMES)
    img = ls.draw_touch(healthy(), ui, *size, now=0, now_ms=1_007_000)
    assert img.size == size
    assert "Riley" in said and "222" in said and any("3 s ago" in s for s in said)
    for label in ("Status", "Passes", "RD QR", "System"):
        assert label in said
    said.clear()
    ui.passes = []
    ls.draw_touch(healthy(), ui, *size, now=0)
    assert "No passes yet. Hold a car over the loop." in said
    said.clear()
    ui.passes = None
    ls.draw_touch(healthy(), ui, *size, now=0)
    assert "App not answering" in said


def test_fetch_passes_unreachable(monkeypatch):
    monkeypatch.setattr(ls, "get_json", lambda path: None)
    assert ls.fetch_passes() is None
    monkeypatch.setattr(ls, "get_json", lambda path: LIVE if path == "/api/live" else RACE_NAMES)
    assert ls.fetch_passes()[1]["name"] == "Riley"


def test_passes_refresh_about_once_a_second(monkeypatch):
    calls = []
    monkeypatch.setattr(ls, "fetch_passes", lambda: calls.append(1) or [])
    now = [0.0]
    ui = ls.TouchUI(clock=lambda: now[0])
    ui.tab = "passes"
    ui.refresh_passes()
    ui.refresh_passes()
    now[0] = 1.0
    ui.refresh_passes()
    assert len(calls) == 2
    assert ui.next_wake(2.0) == 1.0


# RD QR

def test_rd_url_and_fallback():
    assert ls.rd_url(healthy(), fallback=lambda: "10.0.0.9") == "http://192.168.1.20/"
    assert ls.rd_url(healthy(wired_ip=None), fallback=lambda: "10.0.0.9") == "http://10.0.0.9/"
    assert ls.rd_url(healthy(wired_ip=None), fallback=lambda: None) is None


@pytest.mark.parametrize("size", [(480, 320), (1024, 600)])
def test_rdqr_rendering(monkeypatch, size):
    pytest.importorskip("qrcode")
    said = _said(monkeypatch)
    ui = ls.TouchUI()
    ui.tab = "rdqr"
    ls.QR_CACHE.clear()
    img = ls.draw_touch(healthy(), ui, *size, now=0)
    assert img.size == size
    assert "http://192.168.1.20/" in said
    assert "Event QR" not in said  # no event checked out
    assert dict((c, n) for n, c in img.getcolors(1 << 24)).get((255, 255, 255), 0) > 500
    said.clear()
    ls.draw_touch(healthy(event=EVENT), ui, *size, now=0)
    assert "Event QR" in said and "http://192.168.1.20/" in said
    # Toggle to the event QR.
    x0, y0, x1, y1 = ls.rdqr_toggle_rect(*size)
    ui.tap((x0 + x1) // 2, (y0 + y1) // 2, *size, has_event=True)
    assert ui.rd_event
    said.clear()
    ls.draw_touch(healthy(event=EVENT), ui, *size, now=0)
    assert EVENT["eventUrl"] in said
    # Without an event the toggle does nothing.
    ui2 = ls.TouchUI()
    ui2.tab = "rdqr"
    ui2.tap((x0 + x1) // 2, (y0 + y1) // 2, *size, has_event=False)
    assert not ui2.rd_event


def test_rdqr_no_wired_address(monkeypatch):
    said = _said(monkeypatch)
    monkeypatch.setattr(ls, "other_ipv4", lambda: None)
    ui = ls.TouchUI()
    ui.tab = "rdqr"
    ls.draw_touch(healthy(wired_ip=None), ui, 480, 320, now=0)
    assert "No wired address" in said


# System

class _Res:
    def __init__(self, rc=0, err=""):
        self.returncode, self.stderr = rc, err


def _system_ui(calls, clock=None):
    def runner(cmd, cwd):
        calls.append((cmd, cwd))
        return _Res()
    return ls.TouchUI(clock=clock or (lambda: 0.0), runner=runner, spawn=lambda fn: fn())


def _centre(rect):
    return (rect[0] + rect[2]) // 2, (rect[1] + rect[3]) // 2


@pytest.mark.parametrize("size", [(480, 320), (1024, 600)])
def test_system_two_tap_confirm_runs_exact_commands(size):
    calls = []
    ui = _system_ui(calls)
    ui.tab = "system"
    rects = ls.system_button_rects(*size)
    confirm = ls.confirm_rects(*size)
    expected = {
        "reboot": (["systemctl", "reboot"], None),
        "poweroff": (["systemctl", "poweroff"], None),
        "decoder": (["systemctl", "restart", "openstint.service"], None),
        "app": (["docker", "compose", "restart"], ls.COMPOSE_DIR),
    }
    for action, want in expected.items():
        ui.tap(*_centre(rects[action]), *size)
        assert ui.pending == action
        assert calls == []  # first tap never runs anything
        ui.tap(*_centre(confirm["confirm"]), *size)
        assert ui.pending is None
        assert calls.pop() == want
    assert ls.COMPOSE_DIR == "/opt/lapcounter"


def test_system_cancel_and_timeout():
    calls = []
    now = [0.0]
    ui = _system_ui(calls, clock=lambda: now[0])
    ui.tab = "system"
    size = (480, 320)
    rects = ls.system_button_rects(*size)
    confirm = ls.confirm_rects(*size)
    ui.tap(*_centre(rects["reboot"]), *size)
    ui.tap(*_centre(confirm["cancel"]), *size)
    assert ui.pending is None and calls == []
    ui.tap(*_centre(rects["poweroff"]), *size)
    now[0] = 10.5
    ui.expire()
    assert ui.pending is None and calls == []  # expired: nothing ran
    # A late Confirm lands on the buttons again and only arms, never runs.
    ui.tap(*_centre(confirm["confirm"]), *size)
    assert calls == []
    ui.pending = None
    ui.tap(*_centre(rects["poweroff"]), *size)
    ui.tap(int(3.5 * size[0] / 4), size[1] - 2, *size)  # switching tabs cancels
    assert ui.pending is None and calls == []


def test_system_reports_failure():
    ui = ls.TouchUI(runner=lambda cmd, cwd: _Res(1, "Failed to restart\n"), spawn=lambda fn: fn())
    ui.execute("decoder")
    assert ui.message.startswith("Restart Decoder failed (1)")

    def boom(cmd, cwd):
        raise FileNotFoundError("docker")
    ui.runner = boom
    ui.execute("app")
    assert "failed" in ui.message


@pytest.mark.parametrize("size", [(480, 320), (1024, 600)])
def test_touch_tabs_render_at_screen_size(monkeypatch, size):
    said = _said(monkeypatch)
    ui = ls.TouchUI(clock=lambda: 0.0)
    for tab in ls.TABS:
        ui.tab = tab
        img = ls.draw_touch(healthy(), ui, *size, now=0)
        assert img.size == size and img.mode == "RGB"
    ui.tab = "system"
    ui.pending = "reboot"
    ls.draw_touch(healthy(), ui, *size, now=0)
    assert "Reboot?" in said and "Confirm" in said and "Cancel" in said
    said.clear()
    ui.pending = "poweroff"
    ls.draw_touch(healthy(), ui, *size, now=0)
    assert "Shut down?" in said


# Race tab (Stream Deck, --rd-station)

DECK_STATE = {"heat": {"name": "Heat 3"}, "phase": "running", "muted": False, "has_next": True,
              "clips": [{"slot": "clip1", "label": "Air horn"}, {"slot": "clip2", "label": "Cheer"}]}


@pytest.fixture
def deck(monkeypatch):
    """Deck on, token present, app answering; returns the list of POSTed bodies."""
    monkeypatch.setattr(ls, "DECK_ON", True)
    monkeypatch.setattr(ls, "deck_token", lambda: "secret")
    posts = []

    def fake_call(method, path, body=None):
        if method == "GET":
            return 200, dict(DECK_STATE)
        posts.append((path, body))
        return 200, {"ok": True}
    monkeypatch.setattr(ls, "deck_call", fake_call)
    return posts


def _race_ui():
    ui = ls.TouchUI(clock=lambda: 0.0, spawn=lambda fn: fn())
    ui.tab = "race"
    ui.refresh_deck(force=True)
    return ui


def test_race_tab_only_with_deck(monkeypatch):
    assert "race" not in ls.tabs()
    monkeypatch.setattr(ls, "DECK_ON", True)
    assert ls.tabs() == ("status", "race", "passes", "rdqr", "system")
    w, h = 800, 480
    assert list(ls.tab_rects(w, h)) == list(ls.tabs())
    assert ls.tab_at(int(1.5 * w / 5), h - 2, w, h) == "race"


@pytest.mark.parametrize("size", [(480, 320), (800, 480), (1024, 600)])
def test_race_tiles_tap_to_actions(deck, size):
    w, h = size
    ui = _race_ui()
    rects = dict(zip(ls.DECK_KEYS, ls.deck_grid(w, h, len(ls.DECK_KEYS))))
    for key, action in [("start", "start"), ("call", "call"), ("mute", "mute"), ("next", "next")]:
        ui.tap(*_centre(rects[key]), w, h)
        assert deck[-1] == ("/api/deck/action", {"action": action})
    assert len(deck) == 4


def test_race_stop_needs_confirm(deck):
    w, h = 800, 480
    ui = _race_ui()
    rects = dict(zip(ls.DECK_KEYS, ls.deck_grid(w, h, len(ls.DECK_KEYS))))
    ui.tap(*_centre(rects["stop"]), w, h)
    assert deck == [] and ui.pending == "stop"
    ui.tap(*_centre(ls.confirm_rects(w, h)["cancel"]), w, h)
    assert deck == [] and ui.pending is None
    ui.tap(*_centre(rects["stop"]), w, h)
    ui.tap(*_centre(ls.confirm_rects(w, h)["confirm"]), w, h)
    assert deck == [("/api/deck/action", {"action": "stop"})]
    ui.tap(*_centre(rects["stop"]), w, h)
    ui.clock = lambda: ls.CONFIRM_TIMEOUT_S + 1
    ui.expire()
    assert ui.pending is None


def test_race_clips(deck):
    w, h = 800, 480
    ui = _race_ui()
    rects = dict(zip(ls.DECK_KEYS, ls.deck_grid(w, h, len(ls.DECK_KEYS))))
    ui.tap(*_centre(rects["clips"]), w, h)
    assert ui.deck_clips_view and deck == []
    grid = ls.deck_grid(w, h, 6)
    ui.tap(*_centre(grid[1]), w, h)
    assert deck == [("/api/deck/action", {"action": "clip", "slot": "clip2"})]
    ui.tap(*_centre(grid[4]), w, h)  # empty slot: nothing
    assert len(deck) == 1
    ui.tap(*_centre(grid[5]), w, h)  # Back
    assert not ui.deck_clips_view


def test_race_refused_shows_reason(monkeypatch, deck):
    monkeypatch.setattr(ls, "deck_call", lambda m, p, b=None: (200, dict(DECK_STATE)) if m == "GET"
                        else (409, {"error": "heat on track"}))
    ui = _race_ui()
    ui.deck_act("Next heat", "next")
    assert ui.message == "" and "refused (409): heat on track" in ui.deck_msg


@pytest.mark.parametrize("size", [(480, 320), (1024, 600)])
def test_race_tab_renders(monkeypatch, deck, size):
    said = _said(monkeypatch)
    ui = _race_ui()
    img = ls.draw_touch(healthy(), ui, *size, now=0)
    assert img.size == size
    for label in ("Start countdown", "Stop / Abort", "Call heat", "Club clips", "Audio / Mute", "Next heat"):
        assert label in said
    assert "Heat 3 · RACING" in said
    said.clear()
    ui.deck_clips_view = True
    ls.draw_touch(healthy(), ui, *size, now=0)
    assert "Air horn" in said and "Back" in said
    said.clear()
    ui.deck_clips_view = False
    ui.pending = "stop"
    ls.draw_touch(healthy(), ui, *size, now=0)
    assert "Confirm" in said and "Cancel" in said


def test_race_tab_when_app_down(monkeypatch):
    """No token / app down: the tab explains itself, taps do nothing, other tabs still draw."""
    monkeypatch.setattr(ls, "DECK_ON", True)
    monkeypatch.setattr(ls, "deck_call", lambda *a, **k: (0, None))
    monkeypatch.setattr(ls, "deck_token", lambda: None)
    said = _said(monkeypatch)
    ui = ls.TouchUI(clock=lambda: 0.0, spawn=lambda fn: fn())
    ui.tab = "race"
    ui.refresh_deck(force=True)
    assert not ui.deck_ok
    ls.draw_touch(healthy(app_ok=False), ui, 800, 480, now=0)
    assert "No deck token on this Pi" in said
    ui.tap(*_centre(ls.deck_grid(800, 480, 6)[0]), 800, 480)
    for tab in ls.tabs():
        ui.tab = tab
        assert ls.draw_touch(healthy(app_ok=False), ui, 800, 480, now=0).size == (800, 480)


def test_touch_device_names(monkeypatch):
    monkeypatch.setattr(ls, "find_touch_devices",
                        lambda *a, **k: [("/dev/input/event4", "mt"), ("/dev/input/event5", "st")])
    names = {"event4": "BTT HDMI7 Touch", "event5": "BTT HDMI7 Touch"}
    monkeypatch.setattr(ls, "_read", lambda p: names.get(pathlib.Path(p).parent.parent.name, ""))
    assert ls.touch_device_names() == ["BTT HDMI7 Touch"]


def test_deck_call_sends_token_and_handles_errors(monkeypatch, tmp_path):
    tok = tmp_path / "deck.token"
    tok.write_text("abc123\n")
    monkeypatch.setattr(ls, "DECK_TOKEN_FILE", str(tok))
    seen = {}

    class _Resp:
        status = 200

        def __init__(self, body):
            self._b = body

        def read(self):
            return self._b

        def __enter__(self):
            return self

        def __exit__(self, *a):
            return False

    def urlopen(req, timeout=0):
        seen["token"] = req.get_header("X-local-deck-token")
        seen["url"], seen["data"], seen["method"] = req.full_url, req.data, req.get_method()
        return _Resp(b'{"ok": true}')
    monkeypatch.setattr(ls.urllib.request, "urlopen", urlopen)
    code, data = ls.deck_call("POST", "/api/deck/action", {"action": "start"})
    assert (code, data) == (200, {"ok": True})
    assert seen["token"] == "abc123" and seen["method"] == "POST"
    assert seen["url"].endswith("/api/deck/action") and b'"start"' in seen["data"]

    def boom(req, timeout=0):
        raise OSError("down")
    monkeypatch.setattr(ls.urllib.request, "urlopen", boom)
    assert ls.deck_call("GET", "/api/deck/state") == (0, None)
    tok.unlink()
    assert ls.deck_call("GET", "/api/deck/state") == (0, None)
