"""BLE link to the gadget through BlueZ (system D-Bus): connects to the bonded "notif-gadget", writes protocol
lines to its RX characteristic and turns TX notifications into media commands.

All calls run on the GLib main loop. Pairing is a separate, interactive step (pair()).
"""
import time
from collections import deque

from gi.repository import Gio, GLib

NAME = "notif-gadget"
SVC = "6e400001-b5a3-f393-e0a9-e50e24dcca9e"
RX = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
TX = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"
BLUEZ = "org.bluez"
AGENT_PATH = "/notifgadget/agent"

_bus = None


def bus():
    global _bus
    if _bus is None:
        _bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    return _bus


def call(path, iface, method, args=None, reply=None, timeout=10000):
    return bus().call_sync(BLUEZ, path, iface, method, args, reply, Gio.DBusCallFlags.NONE, timeout, None)


def objects():
    return call("/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects").unpack()[0]


def find_device(objs, paired_only):
    for path, ifaces in objs.items():
        d = ifaces.get("org.bluez.Device1")
        if not d:
            continue
        if d.get("Name") == NAME or SVC in [u.lower() for u in d.get("UUIDs", [])]:
            if d.get("Paired") or not paired_only:
                return path, d
    return None, None


def adapter_path(objs):
    return next(p for p, i in objs.items() if "org.bluez.Adapter1" in i)


class Link:
    """Keeps a connection to the bonded gadget. tick() every few seconds; write() when it is ready."""

    def __init__(self, log, on_line):
        self.log, self.on_line = log, on_line
        self.dev = self.rx = self.tx = None
        self.mtu = 23
        self.busy = False
        self.ready = False
        self.sub = 0
        self.rxbuf = b""
        self.warned = False
        self.adapter_off = False
        self.queue = deque()
        self.writing = False

    def _drop(self, why):
        if self.ready:
            self.log("bluetooth desconectado:", why)
        self.ready = False
        if self.sub:
            bus().signal_unsubscribe(self.sub)
            self.sub = 0
        self.rxbuf = b""
        self.queue.clear()

    def tick(self):
        if self.busy:
            return
        try:
            objs = objects()
        except GLib.Error as e:
            self._drop(e.message)
            return
        powered = any(i.get("org.bluez.Adapter1", {}).get("Powered") for i in objs.values())
        if not powered:
            if not self.adapter_off:
                self.log("bluetooth do notebook desligado ou bloqueado (rfkill / applet / modo avião): sem link sem fio")
                self.adapter_off = True
            self._drop("adaptador desligado")
            return
        if self.adapter_off:
            self.log("bluetooth do notebook ligado de novo")
            self.adapter_off = False
        dev, props = find_device(objs, paired_only=True)
        if not dev:
            if not self.warned:
                self.log("bluetooth: gadget não pareado (rode notif_gadget.py --pair)")
                self.warned = True
            self._drop("sem pareamento")
            return
        self.warned = False
        self.dev = dev
        if not props.get("Connected"):
            self._drop("fora de alcance")
            self.busy = True
            bus().call(BLUEZ, dev, "org.bluez.Device1", "Connect", None, None, Gio.DBusCallFlags.NONE, 15000,
                       None, self._connected)
            return
        if self.ready or not props.get("ServicesResolved"):
            return
        for path, ifaces in objs.items():
            c = ifaces.get("org.bluez.GattCharacteristic1")
            if c and path.startswith(dev + "/"):
                if c["UUID"] == RX:
                    self.rx, self.mtu = path, int(c.get("MTU", 23))
                elif c["UUID"] == TX:
                    self.tx = path
        if not (self.rx and self.tx):
            return
        self.sub = bus().signal_subscribe(BLUEZ, "org.freedesktop.DBus.Properties", "PropertiesChanged", self.tx,
                                          None, Gio.DBusSignalFlags.NONE, self._tx_changed)
        bus().call(BLUEZ, self.tx, "org.bluez.GattCharacteristic1", "StartNotify", None, None,
                   Gio.DBusCallFlags.NONE, 10000, None, None)
        self.ready = True
        self.log(f"bluetooth conectado (MTU {self.mtu})")

    def _connected(self, conn, res):
        self.busy = False
        try:
            conn.call_finish(res)
        except GLib.Error:
            pass  # out of range: retried on the next tick

    def _tx_changed(self, conn, sender, path, iface, signal, params):
        changed = params.unpack()[1]
        if "Value" not in changed:
            return
        *lines, self.rxbuf = (self.rxbuf + bytes(changed["Value"])).split(b"\n")
        for raw in lines:
            line = raw.strip().decode("utf-8", "replace")
            if line:
                self.on_line(line)

    def write(self, data: bytes):
        """Queues the line; BlueZ takes one write-with-response at a time per characteristic (InProgress)."""
        if not self.ready:
            return
        step = max(20, self.mtu - 3)
        for i in range(0, len(data), step):
            self.queue.append(data[i:i + step])
        while len(self.queue) > 1500:  # a cover is ~400 pieces;  # out of range for a while: keep only the newest
            self.queue.popleft()
        self._pump()

    def _pump(self):
        """With response: an unencrypted write fails loudly and BlueZ re-encrypts with the bond."""
        if self.writing or not self.queue or not self.ready:
            return
        self.writing = True
        args = GLib.Variant("(aya{sv})", (self.queue[0], {"type": GLib.Variant("s", "request")}))
        bus().call(BLUEZ, self.rx, "org.bluez.GattCharacteristic1", "WriteValue", args, None,
                   Gio.DBusCallFlags.NONE, 5000, None, self._written)

    def _written(self, conn, res):
        self.writing = False
        try:
            conn.call_finish(res)
        except GLib.Error as e:
            if "InProgress" in e.message:
                GLib.timeout_add(50, lambda: self._pump() and False)
                return
            self._drop(e.message)
            return
        if self.queue:
            self.queue.popleft()
        self._pump()


# ---- pairing (interactive) -----------------------------------------------------------------------------------

AGENT_XML = """<node><interface name="org.bluez.Agent1">
<method name="Release"/>
<method name="RequestPinCode"><arg type="o" direction="in"/><arg type="s" direction="out"/></method>
<method name="DisplayPinCode"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
<method name="RequestPasskey"><arg type="o" direction="in"/><arg type="u" direction="out"/></method>
<method name="DisplayPasskey"><arg type="o" direction="in"/><arg type="u" direction="in"/><arg type="q" direction="in"/></method>
<method name="RequestConfirmation"><arg type="o" direction="in"/><arg type="u" direction="in"/></method>
<method name="RequestAuthorization"><arg type="o" direction="in"/></method>
<method name="AuthorizeService"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
<method name="Cancel"/>
</interface></node>"""


def _agent_call(conn, sender, path, iface, method, params, inv):
    if method == "RequestPasskey":
        pin = input("PIN mostrado na tela do gadget: ").strip().replace(" ", "")
        inv.return_value(GLib.Variant("(u)", (int(pin),)))
    elif method == "RequestPinCode":
        inv.return_value(GLib.Variant("(s)", (input("PIN: ").strip(),)))
    elif method == "Cancel":
        print("pareamento cancelado pelo gadget")
        inv.return_value(None)
    else:
        inv.return_value(None)


def pair():
    """Finds the gadget, forgets any old bond, pairs with the PIN shown on its screen and marks it trusted."""
    info = Gio.DBusNodeInfo.new_for_xml(AGENT_XML)
    reg = bus().register_object(AGENT_PATH, info.interfaces[0], _agent_call, None, None)
    call("/org/bluez", "org.bluez.AgentManager1", "RegisterAgent", GLib.Variant("(os)", (AGENT_PATH, "KeyboardOnly")))
    objs = objects()
    adapter = adapter_path(objs)
    try:
        old, _ = find_device(objs, paired_only=False)
        if old:
            print("removendo pareamento antigo:", old)
            call(adapter, "org.bluez.Adapter1", "RemoveDevice", GLib.Variant("(o)", (old,)))
        call(adapter, "org.bluez.Adapter1", "SetDiscoveryFilter",
             GLib.Variant("(a{sv})", ({"Transport": GLib.Variant("s", "le")},)))
        call(adapter, "org.bluez.Adapter1", "StartDiscovery")
        print("procurando o gadget (deixe ele ligado perto do notebook)…")
        dev, deadline = None, time.time() + 30
        ctx = GLib.MainContext.default()
        while not dev and time.time() < deadline:
            for _ in range(20):
                ctx.iteration(False)
                time.sleep(0.05)
            dev, _ = find_device(objects(), paired_only=False)
        try:
            call(adapter, "org.bluez.Adapter1", "StopDiscovery")
        except GLib.Error:
            pass
        if not dev:
            print("gadget não encontrado")
            return False
        print("encontrado:", dev, "— pareando…")
        result = {}

        def done(conn, res):
            try:
                conn.call_finish(res)
                result["ok"] = True
            except GLib.Error as e:
                result["err"] = e.message

        bus().call(BLUEZ, dev, "org.bluez.Device1", "Pair", None, None, Gio.DBusCallFlags.NONE, 90000, None, done)
        while not result:
            ctx.iteration(True)
        if "err" in result:
            print("falhou:", result["err"])
            return False
        call(dev, "org.freedesktop.DBus.Properties", "Set",
             GLib.Variant("(ssv)", ("org.bluez.Device1", "Trusted", GLib.Variant("b", True))))
        print("pareado e marcado como confiável.")
        return True
    finally:
        try:
            call("/org/bluez", "org.bluez.AgentManager1", "UnregisterAgent", GLib.Variant("(o)", (AGENT_PATH,)))
        except GLib.Error:
            pass
        bus().unregister_object(reg)
