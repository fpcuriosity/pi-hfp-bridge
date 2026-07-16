#!/usr/bin/env python3
"""pbap_pull — pull the phone's address book over Bluetooth PBAP via obexd.

obexd lives on the D-Bus *session* bus (org.bluez.obex), unlike oFono/BlueZ on the
system bus. This connects to the user session bus explicitly, opens a PBAP session
to the phone, PullAll's the main phonebook as vCards, and parses name+number.

Standalone probe:  pbap_pull.py [PHONE_MAC]  -> prints contact count + a sample.
Reused by hfpd as the contacts source.
"""
import os
import sys
import re
import dbus
import dbus.mainloop.glib
from gi.repository import GLib

OBEX = "org.bluez.obex"


def session_bus():
    # A system service (hfpd runs as a non-root user, e.g. 'pi') has no
    # DBUS_SESSION_BUS_ADDRESS, so connect to the lingering user bus explicitly.
    addr = os.environ.get("DBUS_SESSION_BUS_ADDRESS")
    if addr:
        return dbus.bus.BusConnection(addr)
    return dbus.bus.BusConnection(f"unix:path=/run/user/{os.getuid()}/bus")


def parse_vcards(text):
    contacts = []
    for card in text.split("BEGIN:VCARD"):
        fn = re.search(r"\nFN[^:]*:(.*)", card)
        tels = re.findall(r"\nTEL[^:]*:(.*)", card)
        name = fn.group(1).strip() if fn else ""
        for tel in tels:
            num = tel.strip()
            if num:
                contacts.append({"name": name, "number": num})
    return contacts


def pull(mac, on_done, timeout=30):
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = session_bus()
    client = dbus.Interface(bus.get_object(OBEX, "/org/bluez/obex"),
                            "org.bluez.obex.Client1")
    session = client.CreateSession(mac, {"Target": "pbap"})
    pb = dbus.Interface(bus.get_object(OBEX, session),
                        "org.bluez.obex.PhonebookAccess1")
    pb.Select("int", "pb")
    transfer, props = pb.PullAll("", {"Format": "vcard30", "Fields": ["FN", "TEL"]})
    filename = props.get("Filename")

    def finish(ok, err=None):
        try:
            client.RemoveSession(session)
        except dbus.DBusException:
            pass
        on_done(ok, filename, err)

    def on_props(iface, changed, invalidated, path=None):
        if path != transfer:
            return
        status = changed.get("Status")
        if status == "complete":
            finish(True)
        elif status == "error":
            finish(False, "transfer error")

    bus.add_signal_receiver(
        on_props, signal_name="PropertiesChanged",
        dbus_interface="org.freedesktop.DBus.Properties",
        path_keyword="path")
    GLib.timeout_add_seconds(timeout, lambda: (finish(False, "timeout"), False)[1])


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: pbap_pull.py <PHONE_MAC>")
    mac = sys.argv[1]
    loop = GLib.MainLoop()

    def done(ok, filename, err):
        if not ok:
            print(f"FAILED: {err}")
            loop.quit()
            return
        with open(filename, "r", errors="replace") as f:
            contacts = parse_vcards(f.read())
        print(f"OK: {len(contacts)} numbers across the phonebook")
        for c in contacts[:5]:
            print(f"  {c['name'] or '(no name)'}: {c['number']}")
        loop.quit()

    pull(mac, done)
    loop.run()


if __name__ == "__main__":
    main()
