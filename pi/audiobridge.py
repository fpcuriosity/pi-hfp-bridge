#!/usr/bin/env python3
"""audiobridge — raw-PCM UDP bridge between the HFP SCO PCM and the Mac.

Replaces the GStreamer relay. The Mac side is now a native CoreAudio engine that
does echo cancellation, so the wire format is dead-simple: S16LE, 16 kHz, mono,
raw over UDP (no RTP). bluez-alsa resamples the SCO codec (mSBC 16k / CVSD 8k) to
16 kHz for us, so this always runs at 16 k — true wideband when mSBC is negotiated.

  audiobridge.py <MAC_IP> [PHONE_MAC]

Ports:  Pi -> Mac :5002   (caller audio)    Mac -> Pi :5004   (Mac mic)
"""
import socket
import subprocess
import sys
import threading

if len(sys.argv) < 3:
    sys.exit("usage: audiobridge.py <MAC_IP> <PHONE_MAC>")
MAC_IP = sys.argv[1]
PHONE = sys.argv[2]
RATE = 16000
SCO = f"bluealsa:DEV={PHONE},PROFILE=sco"
TX_PORT = 5002   # Pi -> Mac
RX_PORT = 5004   # Mac -> Pi
CHUNK = 640      # 20 ms of S16 mono @ 16 kHz

ALSA_LAT = ["--buffer-time=80000", "--period-time=20000"]


def pi_to_mac():
    rec = subprocess.Popen(
        ["arecord", "-D", SCO, "-q", "-t", "raw", "-f", "S16_LE",
         "-c", "1", "-r", str(RATE), *ALSA_LAT],
        stdout=subprocess.PIPE)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        while True:
            data = rec.stdout.read(CHUNK)
            if not data:
                break
            sock.sendto(data, (MAC_IP, TX_PORT))
    finally:
        rec.terminate()


def mac_to_pi():
    play = subprocess.Popen(
        ["aplay", "-D", SCO, "-q", "-t", "raw", "-f", "S16_LE",
         "-c", "1", "-r", str(RATE), *ALSA_LAT],
        stdin=subprocess.PIPE)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", RX_PORT))
    try:
        while True:
            data, _ = sock.recvfrom(4096)
            play.stdin.write(data)
            play.stdin.flush()
    finally:
        play.terminate()


def main():
    threading.Thread(target=mac_to_pi, daemon=True).start()
    pi_to_mac()


if __name__ == "__main__":
    main()
