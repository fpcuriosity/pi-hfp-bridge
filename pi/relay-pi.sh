#!/usr/bin/env bash
# Audio relay, Pi side. Now a thin wrapper around audiobridge.py — a raw-PCM
# (S16LE 16 kHz mono) UDP bridge to the Mac's native CoreAudio engine, which does
# echo cancellation. hfpd starts this on an active call. Args: <MAC_IP> [PHONE_MAC]
exec python3 "$(dirname "$0")/audiobridge.py" "$@"
