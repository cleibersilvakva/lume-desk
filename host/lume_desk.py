#!/usr/bin/python3
"""Mirrors the desktop's notifications and CPU/RAM/disk usage to the ESP32-4848S040 over USB serial.

Notifications are captured by monitoring org.freedesktop.Notifications.Notify on the session bus, so every
app that shows a Cinnamon notification is included. The Spotify track comes from its MPRIS interface, and the
gadget's media buttons come back over the same link. The link is the USB cable when the gadget is plugged into
this notebook, otherwise BLE (ble_link.py; pair once with --pair). Uses only the system Python (gi) and the standard
library.
Protocol: see firmware/main/link.c.
"""
import base64
import hashlib
import html
import io
import os
import re
import select
import sys
import termios
import threading
import time

import urllib.request

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

import ble_link  # noqa: E402
import weather  # noqa: E402

PORT = os.environ.get("LUME_DESK_PORT", "/dev/serial/by-id/usb-1a86_USB_Serial-if00-port0")
STATS_EVERY_S = 2
DISK_PATH = "/"

SPOTIFY = "org.mpris.MediaPlayer2.spotify"
MEDIA_CMDS = {"prev": "Previous", "toggle": "PlayPause", "next": "Next"}

_fd = None
_watch = 0
_rx = b""
_lock = threading.Lock()
_player = None
_music = "M\tstopped\t\t"
_art_urls = {}  # cover id -> URL of the track playing now
_art_px = {}  # cover id -> RGB565 bytes (current track only)
_art_gen = {}  # cover id -> number of the latest send; an older sender stops when it changes
_snap = None  # screenshot being received (after its header): bytearray, or None
_snap_wait = 0.0  # time.time() limit for the header after an X
SNAP_FILE = os.path.expanduser("~/.cache/lume-desk-snap.raw")
ART_PX = 240  # firmware/main/ui.h UI_ART
ART_CHUNK = 600  # raw bytes per A line (800 base64 characters)
_ble = None
_weather = []
_tick = 0
WEATHER_EVERY_S = 30 * 60
DIAS = ["seg", "ter", "qua", "qui", "sex", "sáb", "dom"]
MESES = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"]


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def open_port():
    fd = os.open(PORT, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attrs = termios.tcgetattr(fd)
    attrs[0] = 0  # iflag
    attrs[1] = 0  # oflag
    # 8N1, no modem control; HUPCL off so closing does not toggle the auto-reset lines
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0  # lflag: raw
    attrs[4] = attrs[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd


def close_port(why):
    """Caller holds _lock."""
    global _fd, _watch, _rx
    if _fd is None:
        return
    log("serial perdida:", why)
    if _watch:
        GLib.source_remove(_watch)
    try:
        os.close(_fd)
    except OSError:
        pass
    _fd, _watch, _rx = None, 0, b""


def crc8(data: bytes) -> int:
    """CRC-8, poly 0x07: every line, both ways, ends with <TAB>~xx (firmware/main/link.c)."""
    c = 0
    for b in data:
        c ^= b
        for _ in range(8):
            c = ((c << 1) ^ 0x07) & 0xFF if c & 0x80 else (c << 1) & 0xFF
    return c


def check(line: str):
    """The line without its CRC suffix, or None when it is missing or wrong."""
    body, sep, tail = line.rpartition("\t~")
    if not sep or len(tail) != 2:
        return None
    try:
        return body if crc8(body.encode("utf-8", "replace")) == int(tail, 16) else None
    except ValueError:
        return None


def send(line: str):
    global _fd, _watch
    body = line.encode("utf-8", "replace")
    data = body + b"\t~%02x\n" % crc8(body)
    with _lock:
        try:
            if _fd is None:
                _fd = open_port()
                _watch = GLib.unix_fd_add_full(GLib.PRIORITY_DEFAULT, _fd,
                                               GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
                                               on_serial)
                log("serial aberta:", PORT)
            view = memoryview(data)
            while view:
                try:
                    view = view[os.write(_fd, view):]
                except BlockingIOError:  # the CH340's buffer is full: wait for room
                    if not select.select([], [_fd], [], 2)[1]:
                        raise OSError("timeout escrevendo na serial")
            return
        except OSError as e:
            close_port(e)  # no cable: fall through to BLE
    if _ble is not None:
        GLib.idle_add(lambda: _ble.write(data) and False)


def usb_connected():
    with _lock:
        return _fd is not None


def on_link_line(line):
    body = check(line)
    if body is not None and body.startswith("C\t"):
        media_command(body[2:])
    elif body is not None and body.startswith("R\t"):
        _, art, offset = (body.split("\t") + ["0"])[:3]
        request_art(art, int(offset) if offset.isdigit() else 0)
    elif line.startswith(("C\t", "R\t")):
        log("gadget: linha corrompida descartada:", repr(line[:80]))
    elif line.startswith(("E (", "W (")) or any(k in line for k in ("Guru", "Backtrace", "rst:0x", "abort()")):
        log("gadget:", line[:200])  # its errors, crashes and reboots


def on_serial(fd, cond):
    """Lines from the gadget: media commands (C<TAB>cmd); its log lines are ignored."""
    global _rx, _watch
    with _lock:
        if fd != _fd:
            return False
        try:
            data = os.read(fd, 4096) if cond & GLib.IOCondition.IN else b""
        except BlockingIOError:
            return True
        except OSError as e:
            _watch = 0  # returning False removes this source
            close_port(e)
            return False
        if cond & (GLib.IOCondition.HUP | GLib.IOCondition.ERR):
            _watch = 0
            close_port("HUP")
            return False
        if _snap is not None or _snap_wait:
            data = snap_feed(_rx + data)
            _rx = b""
        *lines, _rx = (_rx + data).split(b"\n")
        _rx = _rx[-1024:]
    for raw in lines:
        on_link_line(raw.strip().decode("utf-8", "replace"))
    return True


def snap_feed(buf):
    """Screenshot ("SNAP w h" + raw RGB565) to SNAP_FILE. Lines before its header go on to the parser (returned)."""
    global _snap, _snap_wait
    passthrough = b""
    if _snap is None:
        i = buf.find(b"\nSNAP ")
        if i < 0:
            if time.time() > _snap_wait:
                log("print: sem resposta do gadget")
                _snap_wait = 0.0
            return buf
        passthrough, _snap = buf[:i + 1], bytearray(buf[i + 1:])
    else:
        _snap += buf
    j = _snap.find(b"\n")
    if j < 0:
        return passthrough
    w, h = map(int, _snap[5:j].split())
    need = w * h * 2
    if len(_snap) - (j + 1) < need:
        return passthrough
    raw, rest = _snap[j + 1:j + 1 + need], bytes(_snap[j + 1 + need:])
    if need:
        with open(SNAP_FILE, "wb") as f:
            f.write(bytes([w >> 8, w & 255, h >> 8, h & 255]) + bytes(raw))
        log("print salvo:", SNAP_FILE)
    else:
        log("print: o gadget não conseguiu copiar a tela")
    _snap, _snap_wait = None, 0.0
    return passthrough + rest


def take_snapshot():
    """SIGUSR1: asks the gadget (USB only) for a screenshot without reopening the port (that resets the board)."""
    global _snap_wait
    if usb_connected() and _snap is None:
        _snap_wait = time.time() + 5
        send("X")
    return True


_page = 0


def next_page():
    """SIGUSR2: shows the gadget's next page (for screenshots of each layout without touching the screen)."""
    global _page
    _page = (_page + 1) % 3
    send(f"P\t{_page}")
    log("página", _page)
    return True


def clean(s: str, limit: int) -> str:
    s = html.unescape(re.sub(r"<[^>]+>", "", s or ""))
    s = re.sub(r"[\t\r\n]+", " ", s).strip()
    return s if len(s) <= limit else s[: limit - 1] + "…"


# ---- stats ---------------------------------------------------------------------------------------------------

_prev_cpu = None


def cpu_pct():
    global _prev_cpu
    with open("/proc/stat") as f:
        v = [int(x) for x in f.readline().split()[1:]]
    idle, total = v[3] + v[4], sum(v[:8])
    prev, _prev_cpu = _prev_cpu, (idle, total)
    if not prev or total == prev[1]:
        return 0
    return round(100 * (1 - (idle - prev[0]) / (total - prev[1])))


def ram_pct():
    m = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            m[k] = int(v.split()[0])
    return round(100 * (1 - m["MemAvailable"] / m["MemTotal"]))


def disk_pct():
    st = os.statvfs(DISK_PATH)
    used = (st.f_blocks - st.f_bfree) * st.f_frsize
    avail = st.f_bavail * st.f_frsize
    return round(100 * used / (used + avail))


def clock_line():
    """T hh:mm, "qua, 2 dez", and yesterday/today/tomorrow for the day tiles: "Ter 1|Qua 2|Qui 3"."""
    now = time.time()
    t = time.localtime(now)
    days = "|".join("{} {}".format(DIAS[d.tm_wday].capitalize(), d.tm_mday)
                    for d in (time.localtime(now + k * 86400) for k in (-1, 0, 1)))
    return "T\t{:02d}:{:02d}\t{}, {} {}\t{}".format(t.tm_hour, t.tm_min, DIAS[t.tm_wday], t.tm_mday,
                                                   MESES[t.tm_mon - 1], days)


def weather_loop():
    """Background thread: Open-Meteo every 30 min (5 min after a failure)."""
    global _weather
    while True:
        try:
            _weather = weather.fetch()
            log("tempo:", _weather[0].split("\t", 2)[2].replace("\t", " | "))
            for line in _weather:
                send(line)
            time.sleep(WEATHER_EVERY_S)
        except Exception as e:  # network down, API change: keep the last forecast
            log("tempo: falhou:", e)
            time.sleep(300)


def send_stats():
    global _tick
    _tick += 1
    send(f"S\t{cpu_pct()}\t{ram_pct()}\t{disk_pct()}")
    send(clock_line())
    if _tick % 5 == 1:  # every 10 s, so a rebooted gadget gets the forecast back
        for line in _weather:
            send(line)
    send(_music)  # resent so a rebooted gadget catches up
    refresh_music()
    if _ble is not None and not usb_connected():
        _ble.tick()
    return True  # keep the GLib timer


# ---- Spotify (MPRIS) -----------------------------------------------------------------------------------------

def update_music(*_):
    global _music
    state, title, artist = "stopped", "", ""
    if _player is not None:
        st = _player.get_cached_property("PlaybackStatus")
        md = _player.get_cached_property("Metadata")
        state = {"Playing": "playing", "Paused": "paused"}.get(st.get_string() if st else "", "stopped")
        meta = md.unpack() if md else {}
        title = meta.get("xesam:title", "")
        artist = ", ".join(meta.get("xesam:artist") or [])
        album = meta.get("xesam:album", "")
        url = meta.get("mpris:artUrl", "")
        if url.startswith("https://open.spotify.com/image/"):
            url = "https://i.scdn.co/image/" + url.rsplit("/", 1)[1]
        art = hashlib.sha1(url.encode()).hexdigest()[:10] if url.startswith("http") else ""
        if art and art not in _art_urls:  # only the current track's cover is kept
            _art_urls.clear()
            _art_urls[art] = url
    else:
        album, art = "", ""
    line = f"M\t{state}\t{clean(title, 100)}\t{clean(artist, 80).upper()}\t{clean(album, 80)}\t{art}"
    if line != _music:
        _music = line
        log("spotify:", state, "|", title, "-", artist)
        send(line)


def request_art(art, offset=0):
    """The gadget asked for a cover (from offset): download once, crop to a square, send as RGB565 in base64
    pieces from a thread. A newer request for the same cover replaces the one being sent."""
    url = _art_urls.get(art)
    if not url:
        log("gadget pediu a capa", art, "(não é a faixa atual)")
        return
    gen = _art_gen[art] = _art_gen.get(art, 0) + 1
    if offset:
        log("gadget pediu o resto da capa", art, "a partir de", offset)

    def work():
        try:
            px = _art_px.get(art)
            if px is None:
                from PIL import Image, ImageOps
                with urllib.request.urlopen(url, timeout=15) as r:
                    img = Image.open(io.BytesIO(r.read())).convert("RGB")
                img = ImageOps.fit(img, (ART_PX, ART_PX), Image.LANCZOS)
                buf = bytearray()
                for r_, g, b in img.getdata():
                    buf += (((r_ & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)).to_bytes(2, "little")
                px = bytes(buf)
                _art_px.clear()
                _art_px[art] = px
                log("capa:", art, f"{len(px)} bytes")
            start, t0 = offset - offset % ART_CHUNK, time.time()
            for off in range(start, len(px), ART_CHUNK):
                if art not in _art_urls or _art_gen.get(art) != gen:
                    return  # the track changed, or a newer request took over
                send("A\t{}\t{}\t{}".format(art, off, base64.b64encode(px[off:off + ART_CHUNK]).decode()))
                if usb_connected():
                    time.sleep(0.1)  # ~8 KB/s, below the 11.5 KB/s of 115200 baud: room for the other lines
                else:  # BLE: a few lines queued at a time, so a track change stops this cover right away
                    time.sleep(0.02)  # the line reaches the queue from the main loop (idle_add)
                    while (_ble is not None and _ble.bulk_len() >= 4 and art in _art_urls
                           and _art_gen.get(art) == gen and not usb_connected()):
                        time.sleep(0.05)
            log("capa enviada:", art, "por", "USB" if usb_connected() else "Bluetooth", f"em {time.time() - t0:.0f} s")
        except Exception as e:
            log("capa: falhou:", e)

    threading.Thread(target=work, daemon=True).start()


def refresh_music():
    """Spotify starts without PlaybackStatus in the proxy cache (read as stopped while paused), so the
    properties are fetched again on every tick instead of trusting only PropertiesChanged."""
    player = _player
    if player is None:
        return

    def done(proxy, res):
        try:
            props = proxy.call_finish(res).get_child_value(0)
        except GLib.Error:
            return
        if proxy is not _player:
            return
        for key in ("PlaybackStatus", "Metadata"):
            v = props.lookup_value(key, None)
            if v is not None:
                proxy.set_cached_property(key, v)
        update_music()

    player.call("org.freedesktop.DBus.Properties.GetAll", GLib.Variant("(s)", ("org.mpris.MediaPlayer2.Player",)),
                Gio.DBusCallFlags.NONE, 2000, None, done)


def spotify_appeared(conn, name, owner):
    global _player
    _player = Gio.DBusProxy.new_sync(conn, Gio.DBusProxyFlags.NONE, None, SPOTIFY, "/org/mpris/MediaPlayer2",
                                     "org.mpris.MediaPlayer2.Player", None)
    _player.connect("g-properties-changed", update_music)
    update_music()


def spotify_vanished(conn, name):
    global _player
    _player = None
    update_music()


def media_command(cmd):
    method = MEDIA_CMDS.get(cmd)
    log("botão:", cmd, "" if _player else "(Spotify fechado)")
    if method and _player is not None:
        _player.call(method, None, Gio.DBusCallFlags.NONE, 2000, None, None, None)


# ---- notifications -------------------------------------------------------------------------------------------

def on_message(conn, msg, incoming):
    if msg.get_member() == "Notify" and msg.get_interface() == "org.freedesktop.Notifications":
        body = msg.get_body()
        if body is not None and body.n_children() >= 5:
            app, title, text = body.get_child_value(0).get_string(), body.get_child_value(3).get_string(), \
                body.get_child_value(4).get_string()
            log("notificação:", app, "|", title)
            send("N\t{}\t{}\t{}\t{}".format(time.strftime("%H:%M"), clean(app, 40), clean(title, 120),
                                            clean(text, 220)))
        return None  # monitored copy: consumed here
    return msg  # everything else (e.g. method replies) goes on to GDBus


def start_monitor():
    addr = Gio.dbus_address_get_for_bus_sync(Gio.BusType.SESSION, None)
    conn = Gio.DBusConnection.new_for_address_sync(
        addr,
        Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
        None, None)
    rule = "type='method_call',interface='org.freedesktop.Notifications',member='Notify'"
    conn.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus.Monitoring",
                   "BecomeMonitor", GLib.Variant("(asu)", ([rule], 0)), None, Gio.DBusCallFlags.NONE, 5000, None)
    conn.add_filter(on_message)
    return conn


def main():
    global _ble
    if len(sys.argv) > 1 and sys.argv[1] == "--pair":
        sys.exit(0 if ble_link.pair() else 1)
    if len(sys.argv) > 1 and sys.argv[1] == "--test":
        send("N\t{}\tLume Desk\tTeste\tSe você está lendo isto, a ligação funciona. Acentuação: ção, é, ü."
             .format(time.strftime("%H:%M")))
        send("M\tplaying\tMúsica de teste\tLume Desk")
        send(f"S\t{cpu_pct()}\t{ram_pct()}\t{disk_pct()}")
        return
    conn = start_monitor()  # noqa: F841 (kept alive by the main loop)
    Gio.bus_watch_name(Gio.BusType.SESSION, SPOTIFY, Gio.BusNameWatcherFlags.NONE, spotify_appeared,
                       spotify_vanished)
    _ble = ble_link.Link(log, on_link_line)
    threading.Thread(target=weather_loop, daemon=True).start()
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 10, take_snapshot)  # SIGUSR1: screenshot to SNAP_FILE
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 12, next_page)  # SIGUSR2: next page
    log("monitorando notificações; USB", PORT, "ou Bluetooth")
    send_stats()
    GLib.timeout_add_seconds(STATS_EVERY_S, send_stats)
    GLib.MainLoop().run()


if __name__ == "__main__":
    main()
