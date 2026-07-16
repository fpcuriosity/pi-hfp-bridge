# Step 1 — Flash Raspberry Pi OS Bookworm (64-bit), headless

Do this on the **Mac**. Goal: boot the Pi straight onto the LAN with SSH on, no
monitor/keyboard needed.

## Use Raspberry Pi Imager (easiest, bakes in the headless config)

1. Install: `brew install --cask raspberry-pi-imager` (or download from
   raspberrypi.com).
2. **Choose OS:** Raspberry Pi OS (other) → **Raspberry Pi OS Lite (64-bit)**.
   Lite is deliberate — no desktop, no PulseAudio grabbing the BT audio profile,
   less to fight in Phase 0.
3. **Choose Storage:** the microSD card.
4. Click the **gear / "Edit Settings"** before writing and set:
   - **Hostname:** `pi-hfp` (→ reachable as `pi-hfp.local` via mDNS).
   - **Enable SSH** → *Use password authentication* (or paste your public key —
     recommended: `cat ~/.ssh/id_ed25519.pub`).
   - **Username / password:** pick and record them.
   - **Wireless LAN:** SSID + password + your **country code** (Wi-Fi stays off
     until country is set). Skip if you'll use Ethernet.
   - **Locale / timezone:** set to avoid warnings later.
5. **Write**, then eject.

## First boot + reach it

1. Insert card, power the Pi, wait ~60–90 s.
2. From the Mac:
   ```bash
   ping -c3 pi-hfp.local
   ssh <user>@pi-hfp.local
   ```
   If `.local` doesn't resolve, find the IP from your router's DHCP leases, or:
   ```bash
   # macOS: scan the local subnet for the Pi's OUI (Raspberry Pi Foundation)
   arp -a | grep -i "b8:27:eb\|dc:a6:32\|e4:5f:01\|d8:3a:dd\|2c:cf:67"
   ```
3. Update the box:
   ```bash
   sudo apt update && sudo apt full-upgrade -y && sudo reboot
   ```

## Bluetooth controller — onboard is fine to start

The Pi 3B+ has onboard BT 4.2 (`hci0`). **No USB dongle needed to begin** — we try
onboard first and only fall back to a dongle if SCO audio won't cooperate (see
`README.md` risk #1). Confirm the controller is present:

```bash
hciconfig -a            # expect hci0 UP RUNNING (onboard Broadcom/Cypress)
```

If you *do* later add a CSR8510 dongle, it shows as another `hciX`:
```bash
lsusb | grep -i blue    # e.g. "Cambridge Silicon Radio"
```

**VERIFY:** you can SSH in, `apt` works, and `hci0` shows UP in `hciconfig`.
Then copy `pi/` over (see `README.md`) and run `02-install-bluealsa.sh`.
