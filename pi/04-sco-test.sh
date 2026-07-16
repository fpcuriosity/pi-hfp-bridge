#!/usr/bin/env bash
# Step 4 — the Phase 0 crux: prove TWO-WAY SCO call audio locally on the Pi.
#
#   bash 04-sco-test.sh AA:BB:CC:DD:EE:FF
#
# Plug HEADPHONES into the Pi (avoid the speaker->mic echo loop), and have a USB
# mic or the dongle-agnostic ALSA capture ready. Then place/receive a real call:
# SCO only exists while a call is active.

set -euo pipefail
MAC="${1:-}"
[[ -n "$MAC" ]] || { echo "usage: $0 <PHONE_MAC>"; exit 1; }

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32mVERIFY: %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }

# bluez-alsa addresses the HFP link as an ALSA PCM: PROFILE=sco.
SCO="bluealsa:DEV=${MAC},PROFILE=sco"

say "Listing bluez-alsa PCMs (the hands-free SCO PCM only appears during a call)"
BA_APLAY="$(command -v bluealsa-aplay || true)"
if [[ -n "$BA_APLAY" ]]; then "$BA_APLAY" -L || true; fi
echo
warn "If nothing 'sco' shows yet, that's expected until a call is up."

say "Pick the Pi's local audio devices"
echo "-- Playback (headphones) --"; aplay  -l || true
echo "-- Capture  (Pi mic)     --"; arecord -l || true
read -rp "Pi headphone OUT device [plughw:0,0]: " OUT; OUT="${OUT:-plughw:0,0}"
read -rp "Pi mic IN device        [plughw:1,0]: " IN;  IN="${IN:-plughw:1,0}"

cat <<STEPS

==> PLACE A CALL NOW (call the phone, or dial out from it) and ANSWER it.
    SCO comes up only while the call is connected. Keep it connected.

We'll run two one-way bridges. HFP is narrowband: mono, 8000 Hz, S16_LE.

  RX  phone/caller  -> Pi headphones   (do you HEAR the caller?)
  TX  Pi mic        -> phone/caller    (does the CALLER hear you?)

STEPS
read -rp "Call connected? Press Enter to start the RX bridge..."

say "RX: caller -> Pi headphones (Ctrl-C to stop)"
echo "    arecord -D $SCO -c1 -r8000 -f S16_LE | aplay -D $OUT -c1 -r8000 -f S16_LE"
( arecord -D "$SCO" -c1 -r8000 -f S16_LE 2>/tmp/rx.err | aplay -D "$OUT" -c1 -r8000 -f S16_LE ) &
RXPID=$!
ok "You should HEAR the caller in the Pi headphones."
ok "If it errors instead, see /tmp/rx.err — 'Device or resource busy' = another"
echo "        client grabbed SCO; 'No such device' = wrong PROFILE/MAC or call not up."
read -rp "Press Enter to ALSO start the TX bridge (mic -> caller)..."

say "TX: Pi mic -> caller (Ctrl-C both to stop)"
echo "    arecord -D $IN -c1 -r8000 -f S16_LE | aplay -D $SCO -c1 -r8000 -f S16_LE"
( arecord -D "$IN" -c1 -r8000 -f S16_LE 2>/tmp/tx.err | aplay -D "$SCO" -c1 -r8000 -f S16_LE ) &
TXPID=$!
ok "Speak into the Pi mic — the CALLER should hear you."
echo
warn "When done, stop both bridges:"
echo "        kill $RXPID $TXPID 2>/dev/null"
echo
ok "PHASE 0 PASS = caller audible on Pi headphones AND Pi mic audible to caller,"
echo "        both directions clean, no dropouts. That's the exit criterion."
echo "        If only the onboard BT fails here, re-run 02 with --disable-onboard"
echo "        and retest on the USB dongle before concluding anything."

wait "$RXPID" "$TXPID" 2>/dev/null || true
