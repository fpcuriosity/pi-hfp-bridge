# CLAUDE.md — Pi HFP Bridge (Android call audio → Mac)

Context for AI-assisted contributors. Human-facing docs are in `README.md`.

## What this project is

A Raspberry Pi acts as a Bluetooth **Hands-Free (HFP) unit** for an Android phone,
receives the phone's **call audio** over Bluetooth **SCO**, and relays it to a Mac
over the LAN — so you can **hear and speak phone calls on the Mac**. The Mac app
shows caller ID, lets you dial/answer/hang up, and does the audio (with echo
cancellation) natively.

The Pi exists **only because macOS itself cannot do Bluetooth call audio** — see Why.

## Why a Pi (hard-won findings — do NOT re-explore these dead ends)

Goal: Android calls on the Mac with two-way audio, no VoIP. Two transports were
exhaustively tested; **both cannot deliver call VOICE to an Apple-Silicon Mac:**

1. **Android Auto projection** — AA never carries phone-call voice over the
   USB/projection link; call audio is **always Bluetooth HFP/SCO by design**
   (confirmed via the AA Head Unit Integration Guide + live testing). A working
   macOS AA head unit was built separately (projection succeeds once the
   `AUDIO_STREAM_TELEPHONY` sink is removed — advertising it makes the phone reject
   the head unit), but it's irrelevant to call audio.
2. **Bluetooth HFP directly on the Mac** — the only macOS API for the Mac to be an
   HFP hands-free *audio* endpoint is legacy `IOBluetooth`
   (`IOBluetoothHandsFreeDevice`). Tested on **Apple Silicon / macOS 15**: the HFP
   **control channel works** (connect, caller ID, answer/reject, call state) but
   **SCO audio returns `kIOReturnUnsupported` (0xE00002C7)**. Apple Silicon dropped
   legacy SCO; there is no modern replacement (CoreBluetooth is BLE-only).

**Net:** call *control* works natively on the Mac; call *audio* needs a device that
can do Bluetooth SCO. Linux/BlueZ can. Hence the Pi.

## Architecture

```
  Android phone            Raspberry Pi                 Mac (mac-hfp app)
  (HFP Audio Gateway)      (BlueZ + oFono + hfpd)       (SwiftUI + CoreAudio)
        │                        │                          │
        │◄──── BT HFP/SCO ──────►│◄──── LAN (JSON + PCM) ──►│
        │  call ctrl + 16 kHz    │  events/commands (TCP)   │
        │  mono call audio       │  + audio both ways (UDP) │
```

- **Pi** is the single HFP hands-free endpoint (a phone's AG accepts one HF at a
  time). oFono owns HFP control; bluez-alsa (`-p hfp-ofono`) exposes the SCO audio.
  `pi/hfpd.py` ties it together: watches call state, serves a JSON/TCP control
  channel, and starts a raw-PCM UDP audio bridge (`pi/audiobridge.py`) during a call.
- **Mac** (`mac/mac-hfp/`, SwiftPM) is a thin LAN client: discovers the Pi via
  mDNS/DNS-SD, shows the call UI, sends answer/reject/hangup/dial, and does the audio
  natively in `AVAudioEngine` (voice-processing unit = echo cancellation).
- The Mac holds **no** Bluetooth link to the phone; the Pi owns the single HF slot.

## Status

**Working end to end.** Hear/speak calls on the Mac with echo cancellation (no
headphones), 16 kHz wideband, mute, a dialpad, caller-ID with names, and the phone's
address book — all auto-discovered and turnkey on the Pi. Validated on real calls.

## Key facts / decisions / gotchas

- **Call audio is mono, 16 kHz mSBC (wideband)** when the phone negotiates mSBC (most
  do). Treat the native format as **16 kHz mono S16_LE**; don't downsample. **Latency
  is the constraint**, not bandwidth — target < ~150 ms one-way.
- **Onboard Pi Bluetooth is the reliability risk.** A Pi 3 B+ did SCO fine in testing,
  but under sustained real calls the onboard radio threw a hardware error and the
  adapter went down. For reliable use, **prefer a USB Bluetooth dongle (CSR8510-class)
  with SCO-over-HCI**. `pi/02-install-bluealsa.sh --disable-onboard` forces the dongle.
- **Stack:** oFono (control) + bluez-alsa `-p hfp-ofono` (audio agent). oFono owns
  the HFP profile; bluez-alsa registers as its audio agent — start ordering matters
  (bluez-alsa `After=ofono`), else they clash on the HFP D-Bus registration.
- **Phone is adopted dynamically** — hfpd finds any *paired* device offering
  Handsfree-AG (UUID `0x111f`) and derives its address from the oFono modem path. No
  hardcoded MAC. Pairing is still a one-time manual `bluetoothctl` step.
- **PBAP contacts** come via BlueZ obexd, which lives on the D-Bus **session** bus
  (unlike oFono/BlueZ on the system bus) — needs `loginctl enable-linger`. OBEX
  shares the BT link with SCO, so **never pull contacts during a call** (it stalls
  the audio).
- **Mac echo cancellation** uses `AVAudioEngine` voice processing. Three non-obvious
  requirements to make it actually run: reconnect `mainMixer→output` at the hardware
  rate (else `-10875`), wire the input node into the live graph (route mic → a
  volume-0 mixer), and restart the engine on `AVAudioEngineConfigurationChange`
  (voice processing fires one that stops the engine) — deferred off the engine thread.
- **Presence-based connection:** the Pi holds the phone link only while a Mac client
  is connected (releases it after a grace period, never mid-call).

## Hardware

- Raspberry Pi with Bluetooth (Pi 4/5 easiest; Zero 2 W is enough — the relay is
  light). **A USB Bluetooth dongle is recommended** for reliable SCO under load.
- A Mac (Apple Silicon, macOS 13+).
- Pi and Mac on the same LAN.
