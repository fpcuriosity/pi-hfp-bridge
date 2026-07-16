#!/usr/bin/env python3
"""hfpctl — HFP call control for the Pi HFP Bridge, via oFono over D-Bus.

The Pi is the HFP Hands-Free unit; the phone is the Audio Gateway. oFono owns the
HFP service-level connection and exposes calls as org.ofono.VoiceCall objects.
This is the Phase 1 deliverable: log ringing/active/idle + caller ID, and
answer / hang up / dial from the terminal.

Usage:
  hfpctl.py monitor          # stream call events until Ctrl-C
  hfpctl.py status           # print current calls once
  hfpctl.py answer           # answer the ringing (incoming) call
  hfpctl.py hangup           # hang up all calls
  hfpctl.py dial <number>    # place an outgoing call

Audio is handled separately (bluez-alsa SCO PCM); this program is control only.
"""
import sys
import dbus
import dbus.mainloop.glib
from gi.repository import GLib

OFONO = "org.ofono"

# oFono VoiceCall.State -> our coarse event vocabulary (see PLAN.md Phase 1).
STATE_LABEL = {
    "incoming": "ringing",
    "waiting": "ringing",
    "dialing": "outgoing",
    "alerting": "outgoing",
    "active": "active",
    "held": "held",
    "disconnected": "idle",
}


def bus():
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    return dbus.SystemBus()


def manager(b):
    return dbus.Interface(b.get_object(OFONO, "/"), "org.ofono.Manager")


def find_modem(b):
    """Return the path of the HFP modem (first hfp-type modem)."""
    for path, props in manager(b).GetModems():
        if props.get("Type") == "hfp":
            return str(path)
    raise SystemExit("no HFP modem found — is oFono running and the phone connected?")


def vcm(b, modem):
    return dbus.Interface(b.get_object(OFONO, modem), "org.ofono.VoiceCallManager")


def call_props(b, call_path):
    obj = dbus.Interface(b.get_object(OFONO, call_path), "org.ofono.VoiceCall")
    return obj.GetProperties()


def describe(props):
    state = str(props.get("State", "?"))
    num = str(props.get("LineIdentification", "") or "")
    name = str(props.get("Name", "") or "")
    label = STATE_LABEL.get(state, state)
    who = num if not name else f'{num} ("{name}")'
    return label, state, who


# ---------------------------------------------------------------------------
def cmd_status(b):
    modem = find_modem(b)
    calls = vcm(b, modem).GetCalls()
    if not calls:
        print("idle — no calls")
        return
    for path, props in calls:
        label, state, who = describe(props)
        print(f"{label:8} {who:30} [{state}] {path}")


def cmd_answer(b):
    modem = find_modem(b)
    for path, props in vcm(b, modem).GetCalls():
        if str(props.get("State")) in ("incoming", "waiting"):
            dbus.Interface(b.get_object(OFONO, path), "org.ofono.VoiceCall").Answer()
            print(f"answered {path}")
            return
    print("no incoming call to answer")


def cmd_hangup(b):
    modem = find_modem(b)
    vcm(b, modem).HangupAll()
    print("hung up all calls")


def cmd_dial(b, number):
    modem = find_modem(b)
    path = vcm(b, modem).Dial(number, "default")
    print(f"dialing {number} -> {path}")


def cmd_monitor(b):
    modem = find_modem(b)
    print(f"monitoring {modem} — Ctrl-C to stop", flush=True)

    def on_prop_changed(name, value, call_path=None):
        if name == "State":
            label = STATE_LABEL.get(str(value), str(value))
            print(f"[event] {call_path} -> {label} ({value})", flush=True)

    def watch_call(call_path):
        b.add_signal_receiver(
            lambda n, v, p=call_path: on_prop_changed(n, v, p),
            signal_name="PropertyChanged",
            dbus_interface="org.ofono.VoiceCall",
            path=call_path,
        )

    def on_call_added(path, props):
        label, state, who = describe(props)
        print(f"[added] {label}: {who}  {path}", flush=True)
        watch_call(str(path))

    def on_call_removed(path):
        print(f"[removed] idle: {path}", flush=True)

    m = vcm(b, modem)
    m.connect_to_signal("CallAdded", on_call_added)
    m.connect_to_signal("CallRemoved", on_call_removed)
    # Attach to any calls already in progress at startup.
    for path, props in m.GetCalls():
        label, state, who = describe(props)
        print(f"[current] {label}: {who}  {path}", flush=True)
        watch_call(str(path))

    GLib.MainLoop().run()


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        raise SystemExit(2)
    cmd = sys.argv[1]
    b = bus()
    if cmd == "status":
        cmd_status(b)
    elif cmd == "monitor":
        cmd_monitor(b)
    elif cmd == "answer":
        cmd_answer(b)
    elif cmd == "hangup":
        cmd_hangup(b)
    elif cmd == "dial" and len(sys.argv) == 3:
        cmd_dial(b, sys.argv[2])
    else:
        print(__doc__)
        raise SystemExit(2)


if __name__ == "__main__":
    main()
