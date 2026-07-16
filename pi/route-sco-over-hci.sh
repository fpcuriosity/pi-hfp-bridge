#!/usr/bin/env bash
# Troubleshooting — force the Pi's ONBOARD Broadcom BT to send SCO (call) audio
# over the HCI transport instead of the physical PCM/I2S pins.
#
# WHY: the onboard CYW43455 (Pi 3B+/4) defaults to routing SCO to hardware PCM
# pins. bluez-alsa reads audio from the HCI transport, so without this it gets
# SILENCE even though the call connects. Run this ONLY if 04-sco-test.sh gave a
# connected call but no audio. Not needed for USB CSR-class dongles.
#
#   bash route-sco-over-hci.sh [hciX]   # default hci0 (onboard)
#
# Effect is NOT persistent (resets on BT power-cycle / reboot). If it fixes audio,
# make it permanent — see the note printed at the end.

set -euo pipefail
HCI="${1:-hci0}"
say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32mVERIFY: %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }

command -v hcitool >/dev/null || { echo "hcitool missing: sudo apt install bluez"; exit 1; }
sudo hciconfig "$HCI" up || true

say "Sending Broadcom vendor cmd Write_SCO_PCM_Int_Param (0xFC1C) on $HCI"
# Params (5 bytes): sco_routing pcm_rate frame_type sync_mode clock_mode
#   sco_routing: 0x00=PCM(default)  0x01=Transport/HCI  0x02=Codec  0x03=I2S
# 0x01 -> route SCO over the HCI transport so bluez-alsa can read it.
sudo hcitool -i "$HCI" cmd 0x3f 0x1c 0x01 0x00 0x00 0x00 0x00 || {
  warn "vendor command failed — controller may not be Broadcom, or opcode differs"
  warn "on your firmware. VERIFY the opcode for your chip before trusting this."
  exit 1
}
ok "command accepted (look for 'HCI Event ... Complete' above with status 0x00)"

cat <<'NOTE'

Now re-run:  bash 04-sco-test.sh <PHONE_MAC>   (with a live call)

If audio now works:
  * This did NOT persist across reboot. Make it permanent by running it after
    Bluetooth comes up — e.g. a systemd unit ordered After=bluetooth.service, or
    append to a bootup script. Ask and I'll write the unit.
If audio STILL silent after this:
  * Onboard SCO isn't cooperating on your board. That's the documented failure
    mode -> a ~£5 CSR8510 USB dongle is the reliable path (route-sco not needed).
NOTE
