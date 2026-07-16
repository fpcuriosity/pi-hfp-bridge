#!/usr/bin/env bash
# Step 3 — pair + trust the Android phone as an HFP Audio Gateway.
# Guided walk-through of bluetoothctl (pairing is interactive by nature).
#
#   bash 03-pair.sh
#
# On the phone: Settings → Bluetooth → make it discoverable, and when the Pi
# appears, accept the pairing + allow "Phone audio / calls".

set -euo pipefail
say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32mVERIFY: %s\033[0m\n' "$*"; }

say "Which controller?"
hciconfig -a | grep -E "^hci|BD Address" || true
echo "If you disabled onboard BT, the dongle is hci0. Otherwise the dongle is usually hci1."
read -rp "Use controller [hci0]: " HCI; HCI="${HCI:-hci0}"
sudo hciconfig "$HCI" up || true

cat <<'STEPS'

Now driving bluetoothctl. Type these one per line at the [bluetooth]# prompt:

    power on
    agent on
    default-agent
    pairable on
    scan on
        # wait for your phone to appear, note its MAC (AA:BB:CC:DD:EE:FF)
    scan off
    pair AA:BB:CC:DD:EE:FF
        # accept the prompt on the PHONE; allow "phone audio" / calls
    trust AA:BB:CC:DD:EE:FF
    connect AA:BB:CC:DD:EE:FF
    info AA:BB:CC:DD:EE:FF
        # VERIFY: UUIDs should include "Handsfree Audio Gateway" and "Handsfree"
    quit

STEPS

read -rp "Press Enter to launch bluetoothctl..."
bluetoothctl

echo
ok "Phone shows Paired: yes, Trusted: yes, Connected: yes."
ok "'info <MAC>' listed a Handsfree / Handsfree Audio Gateway UUID."
echo "Record the phone MAC — you pass it to 04-sco-test.sh."
