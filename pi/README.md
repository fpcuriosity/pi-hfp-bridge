# Phase 0 runbook — prove SCO call audio on the Pi

This folder gets the Pi from *bare board* to the Phase 0 exit criterion:

> **clean two-way call audio working locally on the Pi.**

Everything here runs **on the Pi**, not the Mac. Flash the card, get the Pi on the
LAN + SSH-able (step 1), then copy this whole `pi/` folder over and run the scripts
in order.

```
scp -r pi/ <user>@<pi-host>:~/pi-hfp-bridge/
ssh <user>@<pi-host>
cd ~/pi-hfp-bridge
```

## Order of operations

| Step | File | What it does |
|------|------|--------------|
| 1 | `01-image-headless.md` | Flash Bookworm 64-bit headless (SSH + Wi-Fi + hostname) — done from the Mac. |
| 2 | `02-install-bluealsa.sh` | Install BlueZ + bluez-alsa, enable HFP-HF (onboard `hci0` by default). |
| 2b | `route-sco-over-hci.sh` | Only if `04` connects but is silent: reroute onboard SCO over HCI. |
| 3 | `03-pair.sh` | Pair + trust the Android phone (guided `bluetoothctl`). |
| 4 | `04-sco-test.sh` | Place a call and validate **two-way** SCO audio locally. |
| 5 | `05-install-hfpd.sh` | Install the control daemon + oFono/obexd/avahi/hfpd — the turnkey bridge. |

## ⚠️ Read before you start — the honest caveats

These scripts were written **without hardware to test against**. Two things will
differ per version/board and the Pi gets the final say:

1. **Binary names drifted.** Newer bluez-alsa ships `bluealsad` / `bluealsactl`;
   older ships `bluealsa` / `bluealsa-cli`. The scripts auto-detect, but if
   something's "command not found", that's the first thing to check.
2. **SCO routing is risk #1** (see `CLAUDE.md`). The Pi 3B+ onboard BT works, but
   its Broadcom chip routes SCO audio to hardware PCM pins by default — bluez-alsa
   then reads **silence**. Order of attack (no dongle needed to start):
   **(a)** try onboard as-is → **(b)** if `04` connects a call but has no audio, run
   `route-sco-over-hci.sh` and retest → **(c)** only if that fails, a ~£5 CSR8510
   USB dongle is the reliable fallback (then `02 --disable-onboard`).

Each script prints **VERIFY:** lines at decision points. Don't push past a failed
verify — that's the whole point of Phase 0.

## Fast path if you just want to eyeball it

```bash
bash 02-install-bluealsa.sh          # onboard hci0 by default; no dongle needed
bash 03-pair.sh                      # follow prompts, note the phone's MAC
bash 04-sco-test.sh <PHONE_MAC>      # place a call when it tells you to
# if the call connects but audio is silent:
bash route-sco-over-hci.sh           # then re-run 04
```

## Exit criterion (from PLAN.md Phase 0)

You hear the caller on the Pi's headphone out **and** the caller hears the Pi's mic,
both directions clean, during a live call. If no dongle achieves this, the project
is not feasible — stop and report. If it works: Phase 1 (call control) is next.
