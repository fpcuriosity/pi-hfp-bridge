#!/usr/bin/env bash
# Step 5 — install the control daemon (hfpd) + the oFono/obexd stack around it.
# Run AFTER 02-install-bluealsa.sh and 03-pair.sh, from the pi/ folder on the Pi.
#
#   bash 05-install-hfpd.sh
#
# This consolidates the setup that turns the box into the turnkey bridge:
#   - oFono (HFP call control) + point bluez-alsa at it as the audio agent
#   - obexd (PBAP address book), with a lingering user session bus
#   - D-Bus policies so this user can drive oFono + BlueZ
#   - avahi DNS-SD advert (_pihfp._tcp) so the Mac app discovers the Pi
#   - the hfpd.service systemd unit
#
# Assembled from the working manual steps — VERIFY: on your hardware, a call should
# work end to end afterwards (pair a phone, launch the Mac app, dial).

set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
USER_NAME="$(id -un)"
UID_NUM="$(id -u)"
say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

say "Packages: oFono, obexd, python D-Bus/GLib bindings"
sudo apt-get update
sudo apt-get install -y ofono bluez-obexd python3-dbus python3-gi

BLUEALSA="$(command -v bluealsad || command -v bluealsa)"

say "Point bluez-alsa at oFono as the HFP audio agent (drop-in)"
# oFono owns the HFP profile; bluez-alsa registers as its audio agent. Order matters:
# oFono must be up first, or they clash registering HFP with BlueZ.
sudo mkdir -p /etc/systemd/system/bluealsa-hfphf.service.d
sudo tee /etc/systemd/system/bluealsa-hfphf.service.d/ofono.conf >/dev/null <<UNIT
[Unit]
Wants=ofono.service
After=ofono.service
[Service]
ExecStart=
ExecStart=${BLUEALSA} -p hfp-ofono
UNIT

say "D-Bus policies: allow user '${USER_NAME}' to drive oFono + BlueZ"
sudo tee /etc/dbus-1/system.d/ofono-hfpd.conf >/dev/null <<XML
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="${USER_NAME}">
    <allow send_destination="org.ofono"/>
    <allow receive_sender="org.ofono"/>
  </policy>
</busconfig>
XML
sudo tee /etc/dbus-1/system.d/bluez-hfpd.conf >/dev/null <<XML
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="${USER_NAME}">
    <allow send_destination="org.bluez"/>
    <allow receive_sender="org.bluez"/>
  </policy>
</busconfig>
XML
sudo systemctl reload dbus

say "Lingering user session bus (obexd/PBAP lives on the session bus)"
sudo loginctl enable-linger "${USER_NAME}"

say "avahi advert: _pihfp._tcp on :8765 with a stable id"
sudo mkdir -p /etc/pihfp
if [ ! -f /etc/pihfp/id ]; then
  cat /proc/sys/kernel/random/uuid | sudo tee /etc/pihfp/id >/dev/null
fi
ID="$(cat /etc/pihfp/id)"
sudo tee /etc/avahi/services/pihfp.service >/dev/null <<XML
<?xml version="1.0" standalone="no"?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">Pi HFP Bridge on %h</name>
  <service>
    <type>_pihfp._tcp</type>
    <port>8765</port>
    <txt-record>id=${ID}</txt-record>
    <txt-record>name=Pi HFP Bridge</txt-record>
  </service>
</service-group>
XML
sudo systemctl reload avahi-daemon 2>/dev/null || sudo systemctl restart avahi-daemon

say "hfpd.service (runs as ${USER_NAME}, adopts any paired HFP phone)"
sudo tee /etc/systemd/system/hfpd.service >/dev/null <<UNIT
[Unit]
Description=Pi HFP Bridge control daemon (hfpd)
Requires=ofono.service bluealsa-hfphf.service
After=ofono.service bluealsa-hfphf.service bluetooth.service

[Service]
User=${USER_NAME}
Group=${USER_NAME}
Environment=HOME=/home/${USER_NAME}
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${UID_NUM}/bus
ExecStart=/usr/bin/python3 ${DIR}/hfpd.py --relay ${DIR}/relay-pi.sh
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT

say "Enable + (re)start the chain"
sudo systemctl daemon-reload
sudo systemctl enable bluetooth.service ofono.service bluealsa-hfphf.service hfpd.service
# restart (not just enable) so the bluealsa hfp-ofono drop-in actually takes effect
sudo systemctl restart bluetooth.service
sudo systemctl restart ofono.service
sudo systemctl restart bluealsa-hfphf.service
sudo systemctl restart hfpd.service
sleep 2
for s in bluetooth ofono bluealsa-hfphf hfpd; do
  printf "%-16s %s\n" "$s" "$(systemctl is-active "$s")"
done

echo
echo "VERIFY: all four active. Then launch the Mac app (mac-hfp) and place a call."
echo "        hfpd adopts whatever phone you paired in 03-pair.sh — no config."
