# Pi HFP Bridge — Android calls on your Mac

Hear and speak your Android phone's calls **on your Mac**, using a Raspberry Pi as a
Bluetooth bridge. Caller ID with contact names, a dialpad, mute, echo cancellation,
and your phone's address book — all on the Mac.

> **Why a Pi?** Because **macOS itself can't do Bluetooth call audio.** The only Mac
> API to be a Bluetooth hands-free *audio* endpoint is legacy `IOBluetooth`, and on
> Apple Silicon its SCO audio returns `kIOReturnUnsupported` — Apple dropped legacy
> SCO and never replaced it (CoreBluetooth is BLE-only). The Mac can do call
> *control*, but not call *voice*. Linux/BlueZ can, so a little Pi carries the audio.
> (See [`CLAUDE.md`](CLAUDE.md) for the full dead-ends writeup.)

## What it does

- 📞 **Answer / dial / hang up** Android calls from a small Mac app
- 🔊 **Two-way call audio on the Mac** — 16 kHz wideband (mSBC)
- 🎧 **Echo cancellation** (Apple's voice-processing unit) — no headphones needed
- 🔇 **Mute** button
- 👤 **Caller ID with contact names** + a searchable **address book** (via Bluetooth PBAP)
- 🔎 **Zero network config** — the Mac finds the Pi automatically over mDNS
- ⚡ **Turnkey Pi** — power it on and it self-assembles; connects your phone only while the Mac app is running

## How it works

```
  Android phone            Raspberry Pi                 Mac (mac-hfp app)
  (HFP Audio Gateway)      (BlueZ + oFono + hfpd)       (SwiftUI + CoreAudio)
        │                        │                          │
        │◄──── BT HFP/SCO ──────►│◄──── LAN (JSON + PCM) ──►│
        │  call ctrl + 16 kHz    │  events/commands (TCP)   │
        │  mono call audio       │  + audio both ways (UDP) │
```

The Pi is the phone's Bluetooth hands-free unit (oFono for call control, bluez-alsa
for SCO audio). A small daemon, `hfpd`, relays call events over TCP and the audio
over UDP. The Mac app discovers the Pi via mDNS, shows the call UI, and runs the
audio natively in `AVAudioEngine` with echo cancellation.

## Hardware

- A **Raspberry Pi** with Bluetooth (Pi 4/5 easiest; a Zero 2 W is plenty).
- **Recommended: a USB Bluetooth dongle** (CSR8510-class). The Pi's *onboard*
  Bluetooth works for testing but can throw hardware errors under sustained call
  load; a dongle is more reliable for SCO. See the note in Status.
- A **Mac** (Apple Silicon, macOS 13+).
- Pi and Mac on the **same LAN**.

## Setup

### Pi

Scripts and a step-by-step runbook live in [`pi/`](pi/) — see [`pi/README.md`](pi/README.md).
In short:

1. Flash Raspberry Pi OS (64-bit), enable SSH, set hostname `pi-hfp`.
2. `bash pi/02-install-bluealsa.sh` — installs BlueZ + bluez-alsa + oFono, wires up
   the systemd services. (Add `--disable-onboard` to use a USB dongle.)
3. `bash pi/03-pair.sh` — pair + trust your phone (one-time).
4. Copy `hfpd.py`, `audiobridge.py`, `pbap_pull.py` to the Pi and enable the
   `hfpd` service. It **adopts whatever phone you paired** — no config.

### Mac

```sh
cd mac/mac-hfp
bash build-app.sh        # builds mac-hfp.app
open mac-hfp.app
```

Grant the microphone permission when asked. The app finds your Pi automatically and
remembers it. Dial from the keypad or your contacts; the incoming-call panel appears
on its own.

## Status & honest caveats

This works and has been used for real calls — but it's a personal project, not a
polished product. Known rough edges:

- **Onboard Pi Bluetooth can be flaky under load.** A USB dongle is the reliable path.
- **Incoming Answer/Decline** is wired the same as the working Hang-Up path but was
  only lightly exercised (the test phone couldn't receive calls).
- **Pairing is manual** (a one-time `bluetoothctl` step on the Pi). No in-app pairing yet.
- **macOS + Android only.** Apple Silicon Mac; most Android phones (needs HFP + PBAP).
- The Mac app is a locally-built, ad-hoc-signed bundle — for now you build it yourself.

Contributions welcome — this is very much "works for me, here be dragons."

## Roadmap ideas

Media (A2DP) audio routing, SMS over Bluetooth (MAP), recents, in-call DTMF keypad,
in-app pairing, and packaged/notarized distribution.

## License

MIT — see [`LICENSE`](LICENSE).

Built with a Raspberry Pi, some Bluetooth stubbornness, and BlueZ / oFono / bluez-alsa.
