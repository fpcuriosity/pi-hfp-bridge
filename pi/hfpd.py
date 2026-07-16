#!/usr/bin/env python3
"""hfpd — Pi HFP Bridge control daemon.

Grows hfpctl.py into a service: watches oFono call state and relays it to the Mac
app (mac-hfp) over a simple newline-delimited JSON TCP channel, accepts
answer/reject/hangup commands, and auto-manages the audio relay (relay-pi.sh) so
audio follows the call automatically.

Protocol (one JSON object per line, both directions):
  Pi -> Mac events:   {"event":"ringing","number":"+39...","name":"..."}
                      {"event":"active"}   {"event":"idle"}
                      {"event":"hello","state":"idle"}         (on connect)
  Mac -> Pi commands: {"cmd":"answer"}  {"cmd":"hangup"}  {"cmd":"reject"}
                      {"cmd":"dial","number":"+39..."}

The relay target IP is learned from the TCP peer that answers/dials — no config.

Usage:  hfpd.py [--port 8765] [--phone AA:BB:CC:DD:EE:FF] [--relay ~/pi/relay-pi.sh]
(--phone is optional; by default hfpd adopts whichever paired phone offers HFP-AG.)
"""
import argparse
import json
import os
import re
import signal
import socket
import subprocess
import time
import dbus
import dbus.mainloop.glib
from gi.repository import GLib

import pbap_pull   # phone address book over PBAP/obexd (session bus)

OFONO = "org.ofono"

# Handsfree Audio Gateway — the profile a phone offers to a hands-free unit. We
# adopt whichever paired device advertises it (no hardcoded phone).
HFP_AG_UUID = "0000111f-0000-1000-8000-00805f9b34fb"

# Hold the Bluetooth link to the phone only while a Mac client is connected. When
# the last client leaves, wait this long (avoiding flap on app restart / blips)
# before releasing the phone — but never mid-call.
PHONE_GRACE_SECONDS = 45

STATE_LABEL = {
    "incoming": "ringing",
    "waiting": "ringing",
    "dialing": "outgoing",
    "alerting": "outgoing",
    "active": "active",
    "held": "held",
    "disconnected": "idle",
}


class Hfpd:
    def __init__(self, port, phone, relay_script):
        self.port = port
        # phone/dev are discovered dynamically (any paired HFP phone); an explicit
        # --phone MAC is only an optional override.
        self.phone = phone                              # MAC string or None
        self.dev = self._dev_path(phone) if phone else None
        self.relay_script = os.path.expanduser(relay_script)
        self.clients = {}          # fileno -> (sock, ip)
        self.buffers = {}          # fileno -> partial recv bytes
        self.relay_proc = None
        self.relay_target = None   # Mac IP to stream audio to
        self.current_call = None   # active/ringing VoiceCall path
        self.modem = None          # HFP modem path (None until phone connects)
        self._call_paths = set()   # VoiceCall paths already subscribed
        self.contacts = []         # [{name, number}] pulled from the phone
        self._contact_by_suffix = {}   # last-8-digits -> name, for caller-ID
        self._pulling = False
        self._pbap_attempts = 0    # bounded PBAP retries (OBEX contends with SCO)

        dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
        self.bus = dbus.SystemBus()
        self.mgr = dbus.Interface(self.bus.get_object(OFONO, "/"), "org.ofono.Manager")
        self.mgr.connect_to_signal("ModemAdded", self._on_modem_added)
        self.mgr.connect_to_signal("ModemRemoved", self._on_modem_removed)
        # Watch BlueZ device connection state (all devices; filter to our phone).
        self.bus.add_signal_receiver(
            self._on_dev_prop, signal_name="PropertiesChanged",
            dbus_interface="org.freedesktop.DBus.Properties",
            arg0="org.bluez.Device1", path_keyword="path")
        # Adopt an HFP modem if one already exists.
        try:
            for path, props in self.mgr.GetModems():
                if props.get("Type") == "hfp":
                    self._adopt_modem(str(path))
        except dbus.DBusException as e:
            self.log(f"GetModems failed: {e}")

        self._start_server()
        # The phone is connected on demand (when a Mac appears), not at boot.
        self._idle_since = time.monotonic()   # no clients yet
        GLib.timeout_add_seconds(15, self._keepalive)

    # ---- oFono helpers ----------------------------------------------------
    def _vcm(self):
        return dbus.Interface(self.bus.get_object(OFONO, self.modem),
                              "org.ofono.VoiceCallManager")

    # ---- phone identity (dynamic — adopt any paired HFP phone) -------------
    @staticmethod
    def _dev_path(mac):
        return "/org/bluez/hci0/dev_" + mac.replace(":", "_")

    @staticmethod
    def _mac_from_modem(modem_path):
        # /hfp/org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF -> AA:BB:CC:DD:EE:FF
        return modem_path.rsplit("/dev_", 1)[-1].replace("_", ":")

    def _find_paired_phone(self):
        """Path+MAC of a paired device offering HFP-AG (prefer a connected one)."""
        try:
            om = dbus.Interface(self.bus.get_object("org.bluez", "/"),
                                "org.freedesktop.DBus.ObjectManager")
            objects = om.GetManagedObjects()
        except dbus.DBusException:
            return None, None
        best = None
        for path, ifaces in objects.items():
            dev = ifaces.get("org.bluez.Device1")
            if not dev or not dev.get("Paired", False):
                continue
            uuids = [str(u).lower() for u in dev.get("UUIDs", [])]
            if HFP_AG_UUID not in uuids:
                continue
            entry = (str(path), str(dev.get("Address", "")))
            if dev.get("Connected", False):
                return entry          # a connected phone wins
            best = best or entry
        return best if best else (None, None)

    # ---- turnkey: phone connect + modem power -----------------------------
    def _dev_connected(self):
        if not self.dev:
            return False
        try:
            props = dbus.Interface(self.bus.get_object("org.bluez", self.dev),
                                   "org.freedesktop.DBus.Properties")
            return bool(props.Get("org.bluez.Device1", "Connected"))
        except dbus.DBusException:
            return False

    def _ensure_phone_connected(self):
        # Discover which paired phone to use (unless pinned via --phone).
        path, mac = self._find_paired_phone()
        if path:
            self.dev, self.phone = path, mac
        if not self.dev:
            self.log("no paired HFP phone found — pair one on the Pi")
            return
        if self._dev_connected():
            return
        self.log(f"connecting phone {self.phone or self.dev}")
        dev = dbus.Interface(self.bus.get_object("org.bluez", self.dev),
                             "org.bluez.Device1")
        dev.Connect(reply_handler=lambda: self.log("phone connected"),
                    error_handler=lambda e: self.log(f"connect failed: {e}"),
                    timeout=20)

    def _keepalive(self):
        if self.clients:
            # A Mac is present: keep the phone connected and the modem powered.
            self._idle_since = None
            self._ensure_phone_connected()
            if self.modem:
                self._ensure_powered()
        else:
            # No Mac: release the phone after the grace period, but never mid-call.
            if self._idle_since is None:
                self._idle_since = time.monotonic()
            idle = time.monotonic() - self._idle_since
            if not self.current_call and idle >= PHONE_GRACE_SECONDS:
                self._disconnect_phone()
        return True  # keep the timer running

    def _disconnect_phone(self):
        if not self._dev_connected():
            return
        self.log("no Mac clients — releasing the phone")
        dev = dbus.Interface(self.bus.get_object("org.bluez", self.dev),
                             "org.bluez.Device1")
        dev.Disconnect(reply_handler=lambda: self.log("phone released"),
                       error_handler=lambda e: self.log(f"disconnect failed: {e}"),
                       timeout=20)

    def _on_dev_prop(self, iface, changed, invalidated, path=None):
        if not self.dev or str(path) != self.dev:
            return  # not our (adopted) phone
        if "Connected" in changed:
            connected = bool(changed["Connected"])
            self.log(f"phone connected={connected}")
            if connected:
                # Let the link settle, then pull the phone's address book.
                self._pbap_attempts = 0
                GLib.timeout_add_seconds(3, self._pull_contacts)
            else:
                self._end_call_if_any("phone disconnected")

    def _end_call_if_any(self, why):
        """Abrupt link loss: tell the Mac the call is over so its UI clears."""
        if self.current_call:
            self.log(f"{why} — ending call")
            self.current_call = None
            self._call_paths.clear()
            self.broadcast({"event": "idle"})
            self._stop_relay()

    # ---- phone address book (PBAP) ----------------------------------------
    def _pull_contacts(self):
        # OBEX/PBAP shares the Bluetooth link with SCO audio — NEVER pull during a
        # call (it stalls the call audio), and cap retries so a failing obexd can't
        # storm the link. Attempts reset on each fresh phone connection.
        if self._pulling or not self._dev_connected() or self.current_call:
            return False
        if self._pbap_attempts >= 4:
            return False  # gave up until the phone reconnects
        self._pulling = True
        self._pbap_attempts += 1
        self.log(f"pulling phonebook (PBAP) attempt {self._pbap_attempts}…")
        try:
            pbap_pull.pull(self.phone, self._on_contacts)
        except Exception as e:  # noqa: BLE001 - obexd may not be up yet
            self._pulling = False
            self.log(f"pbap start failed: {e}")
            GLib.timeout_add_seconds(20, self._pull_contacts)
        return False  # one-shot when scheduled via timeout

    def _on_contacts(self, ok, filename, err):
        self._pulling = False
        if not ok:
            self.log(f"pbap pull failed: {err}")
            GLib.timeout_add_seconds(20, self._pull_contacts)
            return
        try:
            with open(filename, errors="replace") as f:
                self.contacts = pbap_pull.parse_vcards(f.read())
        except OSError as e:
            self.log(f"pbap read failed: {e}")
            return
        idx = {}
        for c in self.contacts:
            digits = re.sub(r"\D", "", c["number"])
            if len(digits) >= 8:
                idx.setdefault(digits[-8:], c["name"])
        self._contact_by_suffix = idx
        self._pbap_attempts = 0
        self.log(f"phonebook: {len(self.contacts)} numbers")
        self.broadcast({"event": "contacts", "contacts": self.contacts})

    def _lookup_name(self, number):
        digits = re.sub(r"\D", "", number or "")
        if len(digits) >= 8:
            return self._contact_by_suffix.get(digits[-8:], "")
        return ""

    def _on_modem_added(self, path, props):
        if props.get("Type") == "hfp":
            self._adopt_modem(str(path))

    def _on_modem_removed(self, path):
        if str(path) == self.modem:
            self.log("HFP modem removed")
            self.modem = None
            self._end_call_if_any("modem removed")

    def _adopt_modem(self, path):
        if self.modem == path:
            self._ensure_powered()
            return
        self.modem = path
        # The modem path carries the phone's address — derive our identity from it
        # so the relay/PBAP/SCO all target the right (dynamically-adopted) phone.
        self.phone = self._mac_from_modem(path)
        self.dev = self._dev_path(self.phone)
        self.log(f"adopted HFP modem {path} (phone {self.phone})")
        m = self._vcm()
        m.connect_to_signal("CallAdded", self._on_call_added)
        m.connect_to_signal("CallRemoved", self._on_call_removed)
        self._ensure_powered()
        try:
            for cpath, cprops in m.GetCalls():
                self._track_call(str(cpath), cprops)
        except dbus.DBusException:
            pass

    def _ensure_powered(self):
        if not self.modem:
            return
        m = dbus.Interface(self.bus.get_object(OFONO, self.modem), "org.ofono.Modem")
        try:
            props = m.GetProperties()
        except dbus.DBusException:
            return
        if not props.get("Powered"):
            m.SetProperty("Powered", dbus.Boolean(True),
                          reply_handler=lambda: GLib.timeout_add_seconds(1, self._set_online),
                          error_handler=lambda e: self.log(f"power: {e}"), timeout=20)
        elif not props.get("Online"):
            self._set_online()

    def _set_online(self):
        if self.modem:
            m = dbus.Interface(self.bus.get_object(OFONO, self.modem), "org.ofono.Modem")
            m.SetProperty("Online", dbus.Boolean(True),
                          reply_handler=lambda: self.log("modem online"),
                          error_handler=lambda e: self.log(f"online: {e}"), timeout=20)
        return False  # one-shot when used as a timeout

    def _on_call_added(self, path, props):
        self._track_call(str(path), props)

    def _track_call(self, path, props):
        self.current_call = path
        label = STATE_LABEL.get(str(props.get("State")), str(props.get("State")))
        num = str(props.get("LineIdentification", "") or "")
        name = str(props.get("Name", "") or "")
        if not name:
            name = self._lookup_name(num)   # caller-ID from the phone's address book
        if path not in self._call_paths:
            self._call_paths.add(path)
            self.bus.add_signal_receiver(
                lambda n, v, p=path: self._on_call_prop(p, n, v),
                signal_name="PropertyChanged",
                dbus_interface="org.ofono.VoiceCall", path=path)
        self.broadcast({"event": label, "number": num, "name": name})
        if label == "active":
            self._start_relay()

    def _on_call_prop(self, path, name, value):
        if name != "State":
            return
        label = STATE_LABEL.get(str(value), str(value))
        self.broadcast({"event": label})
        if label == "active":
            self._start_relay()
        elif label == "idle":
            self._stop_relay()

    def _on_call_removed(self, path):
        self._call_paths.discard(str(path))
        if str(path) == self.current_call:
            self.current_call = None
        self.broadcast({"event": "idle"})
        self._stop_relay()
        # Call's over — safe to (re)try pulling contacts if we still have none.
        if not self.contacts:
            self._pbap_attempts = 0
            GLib.timeout_add_seconds(3, self._pull_contacts)

    def _incoming_call(self):
        if not self.modem:
            return None
        for path, props in self._vcm().GetCalls():
            if str(props.get("State")) in ("incoming", "waiting"):
                return str(path)
        return None

    # ---- commands ---------------------------------------------------------
    def cmd_answer(self, ip):
        path = self._incoming_call()
        if not path:
            return
        self.relay_target = ip
        dbus.Interface(self.bus.get_object(OFONO, path), "org.ofono.VoiceCall").Answer()

    def cmd_hangup(self, ip):
        if self.modem:
            self._vcm().HangupAll()

    def cmd_dial(self, ip, number):
        if not self.modem:
            return
        self.relay_target = ip
        self._vcm().Dial(number, "default")

    # ---- audio relay ------------------------------------------------------
    def _start_relay(self):
        if self.relay_proc and self.relay_proc.poll() is None:
            return
        # If no command set a target (e.g. call dialed on the phone), stream to a
        # connected Mac — most recently connected wins.
        if not self.relay_target and self.clients:
            self.relay_target = list(self.clients.values())[-1][1]
        if not self.relay_target:
            self.log("active call but no Mac connected — skipping relay")
            return
        self.log(f"starting relay -> {self.relay_target}")
        self.relay_proc = subprocess.Popen(
            ["bash", self.relay_script, self.relay_target, self.phone],
            start_new_session=True)

    def _stop_relay(self):
        if self.relay_proc and self.relay_proc.poll() is None:
            self.log("stopping relay")
            try:
                os.killpg(os.getpgid(self.relay_proc.pid), signal.SIGTERM)
            except ProcessLookupError:
                pass
        self.relay_proc = None
        self.relay_target = None

    # ---- TCP server -------------------------------------------------------
    def _start_server(self):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("0.0.0.0", self.port))
        s.listen(4)
        s.setblocking(False)
        self.server = s
        GLib.io_add_watch(s.fileno(), GLib.IO_IN, self._on_accept)
        self.log(f"listening on :{self.port}")

    def _on_accept(self, fd, cond):
        try:
            conn, addr = self.server.accept()
        except BlockingIOError:
            return True
        conn.setblocking(False)
        self.clients[conn.fileno()] = (conn, addr[0])
        self.log(f"client connected: {addr[0]}")
        self.buffers[conn.fileno()] = b""
        # A Mac is here now — connect the phone immediately (don't wait for keepalive).
        self._idle_since = None
        self._ensure_phone_connected()
        # If the phone's already up but we have no address book yet, pull it.
        if self._dev_connected() and not self.contacts and not self._pulling:
            GLib.timeout_add_seconds(2, self._pull_contacts)
        self._send(conn, {"event": "hello",
                          "state": "active" if self.current_call else "idle"})
        if self.contacts:
            self._send(conn, {"event": "contacts", "contacts": self.contacts})
        GLib.io_add_watch(conn.fileno(), GLib.IO_IN | GLib.IO_HUP,
                          lambda f, c, cn=conn: self._on_client(cn, c))
        return True

    def _on_client(self, conn, cond):
        try:
            data = conn.recv(4096)
        except (BlockingIOError, ConnectionResetError):
            data = b""
        if not data:
            self._drop(conn)
            return False
        buf = self.buffers.get(conn.fileno(), b"") + data
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            self._handle(conn, line.strip())
        self.buffers[conn.fileno()] = buf
        return True

    def _handle(self, conn, line):
        if not line:
            return
        ip = self.clients.get(conn.fileno(), (None, None))[1]
        try:
            msg = json.loads(line)
        except ValueError:
            return
        cmd = msg.get("cmd")
        self.log(f"cmd from {ip}: {cmd}")
        if cmd == "answer":
            self.cmd_answer(ip)
        elif cmd in ("hangup", "reject"):
            self.cmd_hangup(ip)
        elif cmd == "dial" and msg.get("number"):
            self.cmd_dial(ip, msg["number"])

    def _drop(self, conn):
        self.buffers.pop(conn.fileno(), None)
        ip = self.clients.pop(conn.fileno(), (None, None))[1]
        if ip:
            self.log(f"client disconnected: {ip}")
        try:
            conn.close()
        except OSError:
            pass

    def _send(self, conn, obj):
        try:
            conn.sendall((json.dumps(obj) + "\n").encode())
        except OSError:
            self._drop(conn)

    def broadcast(self, obj):
        if obj.get("event") == "contacts":
            self.log(f"event: contacts x{len(obj.get('contacts', []))}")
        else:
            self.log(f"event: {obj}")
        for conn, _ip in list(self.clients.values()):
            self._send(conn, obj)

    def log(self, msg):
        print(f"[hfpd] {msg}", flush=True)

    def run(self):
        GLib.MainLoop().run()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--phone", default=None,
                    help="optional MAC to pin; default = adopt any paired HFP phone")
    ap.add_argument("--relay", default="~/pi/relay-pi.sh")
    a = ap.parse_args()
    Hfpd(a.port, a.phone, a.relay).run()


if __name__ == "__main__":
    main()
