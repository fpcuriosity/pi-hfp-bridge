#!/usr/bin/env bash
# Step 2 — install BlueZ + bluez-alsa, run the daemon in HFP-HF mode.
# Idempotent-ish; safe to re-run. Prints VERIFY: lines at decision points.
#
#   bash 02-install-bluealsa.sh                 # normal install (uses whatever hciX)
#   bash 02-install-bluealsa.sh --disable-onboard  # force the USB dongle, reboot needed
#
# Why HFP-HF: the Pi must be the *hands-free unit* (headset); the phone is the
# audio gateway. See CLAUDE.md.

set -euo pipefail

DISABLE_ONBOARD=0
[[ "${1:-}" == "--disable-onboard" ]] && DISABLE_ONBOARD=1

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32mVERIFY: %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }

# ---------------------------------------------------------------------------
say "Installing BlueZ + ALSA tooling"
sudo apt update
sudo apt install -y bluez bluez-tools alsa-utils

# ---------------------------------------------------------------------------
say "Getting bluez-alsa (try distro package, fall back to source build)"
# Debian/RPiOS Bookworm may ship 'bluez-alsa-utils'. If not, build arkq/bluez-alsa.
if sudo apt install -y bluez-alsa-utils 2>/dev/null; then
  ok "installed distro 'bluez-alsa-utils'"
else
  warn "no distro package — building arkq/bluez-alsa from source"
  sudo apt install -y build-essential autoconf automake libtool pkg-config \
      libasound2-dev libbluetooth-dev libdbus-1-dev libglib2.0-dev libsbc-dev git
  tmp="$(mktemp -d)"
  git clone --depth 1 https://github.com/arkq/bluez-alsa.git "$tmp/bluez-alsa"
  cd "$tmp/bluez-alsa"
  autoreconf --install
  mkdir -p build && cd build
  # Native HFP (CVSD/narrowband) is on by default — enough for Phase 0.
  # --enable-msbc adds wideband later; --enable-ofono swaps in oFono backend.
  ../configure --enable-hfp-hf --enable-msbc
  make -j"$(nproc)"
  sudo make install
  sudo ldconfig
  cd /
fi

# ---------------------------------------------------------------------------
say "Detecting bluez-alsa binary names (they differ across versions)"
BLUEALSAD="$(command -v bluealsad || command -v bluealsa || true)"
BA_APLAY="$(command -v bluealsa-aplay || true)"
BA_CLI="$(command -v bluealsactl || command -v bluealsa-cli || true)"
[[ -n "$BLUEALSAD" ]] || { warn "no bluealsa daemon found on PATH — install failed"; exit 1; }
ok "daemon=$BLUEALSAD  aplay=${BA_APLAY:-none}  cli=${BA_CLI:-none}"

# ---------------------------------------------------------------------------
say "Configuring the daemon to register the HFP Hands-Free profile (-p hfp-hf)"
# A distro bluez-alsa package ships its own bluealsa[d].service that claims the
# org.bluealsa D-Bus name. Two daemons can't both own it, and two units both
# declaring BusName=org.bluealsa collide on the dbus-org.bluealsa alias symlink
# ("File exists"). So: stop the stock unit and run ours as a plain (Type=simple)
# service -- bluealsad registers the bus name itself on startup, no BusName= alias.
sudo systemctl disable --now bluealsa.service bluealsad.service 2>/dev/null || true
sudo rm -f /etc/systemd/system/dbus-org.bluealsa.service   # clear any stale alias
sudo systemctl reset-failed bluealsa-hfphf.service 2>/dev/null || true

sudo tee /etc/systemd/system/bluealsa-hfphf.service >/dev/null <<UNIT
[Unit]
Description=bluez-alsa daemon (HFP Hands-Free)
Requires=bluetooth.service dbus.service
After=bluetooth.service dbus.service

[Service]
# -p hfp-hf: Pi acts as the headset/hands-free unit.
ExecStart=${BLUEALSAD} -p hfp-hf
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT

sudo systemctl daemon-reload
sudo systemctl enable --now bluetooth.service
sudo systemctl enable --now bluealsa-hfphf.service
sleep 1
systemctl --no-pager --full status bluealsa-hfphf.service | head -n 12 || true
ok "bluealsa-hfphf.service should be 'active (running)'. If it's dead, check that"
echo "        no other service already claimed HFP (PipeWire/PulseAudio on Lite: unlikely)."

# ---------------------------------------------------------------------------
if [[ "$DISABLE_ONBOARD" == "1" ]]; then
  say "Disabling onboard BT so the USB dongle becomes the controller"
  CFG=/boot/firmware/config.txt
  [[ -f "$CFG" ]] || CFG=/boot/config.txt
  if ! grep -q "^dtoverlay=disable-bt" "$CFG"; then
    echo "dtoverlay=disable-bt" | sudo tee -a "$CFG" >/dev/null
    sudo systemctl disable hciuart 2>/dev/null || true
    warn "onboard BT disabled in $CFG — REBOOT now, then re-run without the flag:"
    echo "        sudo reboot"
  else
    ok "onboard BT already disabled in $CFG"
  fi
fi

# ---------------------------------------------------------------------------
say "Controllers present"
hciconfig -a | grep -E "hci|BD Address|UP|DOWN" || true
ok "at least one controller must be UP RUNNING. If the dongle is 'DOWN', bring it up:"
echo "        sudo hciconfig hciX up"
echo
ok "Install done. Next: bash 03-pair.sh"
