# Pi HFP Bridge — Build Plan

Goal: hear + speak Android phone calls **on the Mac**. A Raspberry Pi is the
Bluetooth HFP hands-free unit (does the SCO call audio macOS can't), relaying audio
+ call events to the Mac over the LAN. See `CLAUDE.md` for context and why.

Milestones are ordered so the **biggest risk is proven first**. Each has an explicit
exit criterion — don't move on until it's met.

---

## Phase 0 — Prove SCO call audio on the Pi (DE-RISK) ✅ DONE 2026-07-11

**PASSED on a Pi 3 B+ using onboard Bluetooth (no dongle).** Two-way call audio
confirmed locally: caller heard on the Pi's 3.5mm out, and a tone injected into the
SCO PCM heard by the far end. Link negotiated **mSBC 16 kHz wideband** (not 8 kHz
CVSD). Runbook + scripts: `pi/`. Details in the memory file / CLAUDE.md Key facts.

The entire project hinges on getting Bluetooth SCO audio onto the Pi. If this can't
be done, stop here; nothing else matters.

1. Flash **Raspberry Pi OS Bookworm (64-bit)**; update; enable SSH.
2. Pair the Android phone: `bluetoothctl` → `scan on` → `pair` → `trust` → `connect`.
3. Install **bluez-alsa** with HFP support; run `bluealsa -p hfp-hf` (Hands-Free
   role, so the Pi is the headset and the phone is the gateway).
4. Place/receive a call on the phone. Confirm an HFP SCO PCM appears:
   `bluealsa-aplay -L` (or `bluealsad`/`bluealsactl` on newer versions) lists an
   `hfp-hf` PCM for the phone's address.
5. **Two-way local test:** `arecord` the phone→HF (RX) PCM to headphones on the Pi,
   and `aplay` a tone/`arecord` the Pi mic into the HF→phone (TX) PCM. You should
   hear the call on the Pi and the caller should hear the Pi mic.
6. If onboard BT fails at SCO: attach a **USB BT dongle** (CSR8510-class), disable
   onboard BT (`dtoverlay=disable-bt` or just use `hci1`), retest. SCO routing over
   the Pi's UART HCI is the known failure mode — the dongle is the safe path.

**Exit criterion:** clean two-way call audio working *locally on the Pi*. If no
dongle achieves it, the project is not feasible — report and stop.

---

## Phase 1 — Call control + events on the Pi

1. Get call state + caller ID: via bluez-alsa's D-Bus / RFCOMM, or add **oFono**
   (the reference HFP stack) which exposes calls + `VoiceCallManager` over D-Bus.
2. Detect: ringing (incoming + number via CLIP), outgoing, active, ended.
3. Send commands: answer, reject, hang up.

**Exit criterion:** a Pi CLI that logs `ringing "+39..."` / `active` / `idle` and can
answer + hang up a call from the terminal.

---

## Phase 2 — Audio relay Pi ↔ Mac over the LAN ✅ DONE 2026-07-11

**PASSED.** Live call, two-way audio Mac↔Pi, usable latency, no dropouts. Transport =
GStreamer RTP/L16, 8 kHz mono, two UDP streams (Pi→Mac :5002 caller, Mac→Pi :5004
mic), each with a 40 ms `rtpjitterbuffer`. Scripts: `pi/relay-pi.sh` (Mac IP arg) +
`mac/relay-mac.sh` (Pi IP arg). Mac uses `osxaudiosrc`/`osxaudiosink` (grant the mic
permission prompt; use Mac headphones to avoid echo).

1. **Pi → Mac (earpiece):** capture the phone→HF PCM (**16 kHz mono mSBC**, per
   Phase 0) and stream to the Mac (UDP/RTP; add a small jitter buffer).
2. **Mac → Pi (mic):** capture the Mac mic, resample to **16 kHz mono**, stream to
   the Pi, inject into the HF→phone TX PCM.
3. Start crude (`arecord ... | nc` ↔ `nc | aplay`) to prove the path, then replace
   with a low-latency tool (GStreamer `rtpL16`/Opus, or a small custom UDP program).
4. Mac side: a CoreAudio client (Swift/`AVAudioEngine`) that plays RX + captures TX.

**Exit criterion:** during a live call, audio flows both ways Mac↔Pi with usable
latency (< ~150 ms one-way) and no dropouts on a quiet LAN.

---

## Phase 3 — Call events over LAN + Mac UI ✅ DONE 2026-07-11 (condruity dropped)

**PASSED.** Condruity abandoned (over-complex); built fresh minimal stack instead:
`pi/hfpd.py` (oFono watcher + newline-JSON TCP server on :8765, auto-manages the
relay tied to call state) + `mac/mac-hfp/` (SwiftPM menu-bar app: floating call
panel with caller ID + Answer/Decline/Hang Up, `NWConnection` to hfpd, drives
`relay-mac.sh`). Live-tested: outgoing call → panel appeared, audio both ways, Hang
Up from the Mac ended the call. Debug client: `mac/hfp-client.py`.
NOTE: the incoming-call **Answer/Decline** path is wired identically to the proven
Hang-Up path but was not exercised end-to-end (test phone couldn't receive calls).

1. Pi sends call events to the Mac. **Reuse condruity's protocol** (Bonjour discovery
   `_callnotifier._tcp` + AES-GCM over HTTP): `{event, number, contact}` + inbound
   commands `{answer|reject|hangup}`.
2. Mac: extend **`CallNotifierMac`** to show an incoming-call notification + caller ID
   + **Answer / Decline**. Answer → tell Pi to answer + start the Phase-2 audio
   relay. Decline/Hangup → tell Pi.

**Exit criterion:** phone rings → Mac shows caller + Answer/Decline → tap Answer →
talk on the Mac → tap Hang up. End to end.

---

## Phase 4 — Integration & polish

**Turnkey-on-boot DONE 2026-07-11.** hfpd extended to auto-connect the phone (BlueZ
`Device1.Connect` on a 15 s keepalive timer) and auto-power/online the oFono modem
when it appears (async D-Bus, non-blocking). Permanent `hfpd.service` (runs as
`pi`, After=ofono+bluealsa); whole chain `bluetooth→ofono→bluealsa-hfphf→hfpd`
enabled. Reboot-tested: phone reconnected + modem onlined with zero manual steps.
Mac app got TCP keepalive so a silent Pi drop (reboot) is detected and reconnected.
dbus policies: `pi` allowed on org.ofono + org.bluez.

Remaining polish:
- **Echo cancellation** (Mac speaker→mic) so headphones aren't required.
- **mac-hfp at login** (.app bundle + LaunchAgent) + stable mic-permission identity.
- Verify incoming **Answer/Decline** when a call can be received.
- Optional: **mSBC wideband** via oFono (currently CVSD 8 kHz).
- ~~systemd units + auto-reconnect BT~~ ✅ done above.
- **Echo cancellation** (Mac speaker→mic loop): software AEC on the Mac, or lean on
  HFP EC/NR / the far end. Headphones sidestep it during dev.
- Discovery + pairing UX; one-tap answer; reconnect on network change.
- Optional: outgoing calls (dial from the Mac → Pi `dialNumber`).

---

## Recommended Pi software stack

- **OS:** Raspberry Pi OS Bookworm 64-bit.
- **BT:** system BlueZ + a **USB BT dongle** for SCO reliability.
- **HFP-HF audio:** `bluez-alsa` (`hfp-hf`) for the first prototype (ALSA PCMs are
  easy to pipe). Upgrade path: **oFono** (control) + **PipeWire/WirePlumber**
  (`bluez5.roles = [ hfp_hf ]`) for a cleaner audio graph.
- **Relay:** GStreamer or a small UDP tool. 8 kHz mono = negligible bandwidth.

## Protocol (Pi ↔ Mac)

- **Control:** JSON over condruity's Bonjour + AES-GCM channel —
  events `{event: ringing|active|idle, number, contact}`, commands `{answer|reject|hangup}`.
- **Audio:** two one-way low-latency PCM/RTP streams (phone→Mac, Mac→phone), **16 kHz
  mono** (mSBC, confirmed Phase 0), UDP. Home LAN: plaintext acceptable initially;
  encrypt if it leaves the LAN.

## Known gotchas (read before building)

- **SCO on the Pi is risk #1** → RETIRED in Phase 0 (onboard Pi 3 B+ worked, no
  dongle). Keep a CSR8510 dongle as fallback only if a board/phone regresses.
- **Echo** from Mac speaker↔mic → AEC or headphones.
- **Latency**, not bandwidth, is the constraint (SCO is 16 kHz mono — still tiny).
- **One HFP-HF per phone** — Pi owns it; Mac is a LAN client.
- **Mic path** must be resampled to the SCO **16 kHz** format before injection.

## Reuse

- `~/Code/condruity/mac-app/CallNotifierMac` — Mac notifications + Bonjour + crypto.
- `~/Code/condruity/experiments/hfp-test/hf_test.swift` — Mac HFP control reference.
