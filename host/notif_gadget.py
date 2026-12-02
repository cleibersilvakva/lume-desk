#!/usr/bin/python3
"""Mirrors the desktop's notifications and CPU/RAM/disk usage to the ESP32-4848S040 over USB serial.

Notifications are captured by monitoring org.freedesktop.Notifications.Notify on the session bus, so every
app that shows a Cinnamon notification is included. The Spotify track comes from its MPRIS interface, and the
gadget's media buttons come back over the same link. The link is the USB cable when the gadget is plugged into
this notebook, otherwise BLE (ble_link.py; pair once with --pair). Uses only the system Python (gi) and the standard
library.
Protocol: see firmware/main/link.c.
"""
import html
import os
import re
import sys
import termios
import threading
import time

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

import ble_link  # noqa: E402

PORT = os.environ.get("NOTIF_GADGET_PORT", "/dev/serial/by-id/usb-1a86_USB_Serial-if00-port0")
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
_ble = None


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


def send(line: str):
    global _fd, _watch
    data = (line + "\n").encode("utf-8", "replace")
    with _lock:
        try:
            if _fd is None:
                _fd = open_port()
                _watch = GLib.unix_fd_add_full(GLib.PRIORITY_DEFAULT, _fd,
                                               GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
                                               on_serial)
                log("serial aberta:", PORT)
            os.write(_fd, data)
            return
        except OSError as e:
            close_port(e)  # no cable: fall through to BLE
    if _ble is not None:
        GLib.idle_add(lambda: _ble.write(data) and False)


def usb_connected():
    with _lock:
        return _fd is not None


def on_link_line(line):
    if line.startswith("C\t"):
        media_command(line[2:])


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
        *lines, _rx = (_rx + data).split(b"\n")
        _rx = _rx[-1024:]
    for raw in lines:
        line = raw.strip().decode("utf-8", "replace")
        if line.startswith("C\t"):
            media_command(line[2:])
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


def send_stats():
    send(f"S\t{cpu_pct()}\t{ram_pct()}\t{disk_pct()}")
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
    line = f"M\t{state}\t{clean(title, 100)}\t{clean(artist, 80)}"
    if line != _music:
        _music = line
        log("spotify:", state, "|", title, "-", artist)
        send(line)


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
        send("N\t{}\tnotif-gadget\tTeste\tSe você está lendo isto, a ligação funciona. Acentuação: ção, é, ü."
             .format(time.strftime("%H:%M")))
        send("M\tplaying\tMúsica de teste\tnotif-gadget")
        send(f"S\t{cpu_pct()}\t{ram_pct()}\t{disk_pct()}")
        return
    conn = start_monitor()  # noqa: F841 (kept alive by the main loop)
    Gio.bus_watch_name(Gio.BusType.SESSION, SPOTIFY, Gio.BusNameWatcherFlags.NONE, spotify_appeared,
                       spotify_vanished)
    _ble = ble_link.Link(log, on_link_line)
    log("monitorando notificações; USB", PORT, "ou Bluetooth")
    send_stats()
    GLib.timeout_add_seconds(STATS_EVERY_S, send_stats)
    GLib.MainLoop().run()


if __name__ == "__main__":
    main()
