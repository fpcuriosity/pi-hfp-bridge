#!/usr/bin/env python3
"""hfp-client — tiny debug client for hfpd (the Pi control daemon).

Not the real app; a scriptable way to exercise the JSON/TCP protocol.

  hfp-client.py listen [host]     # print events until Ctrl-C
  hfp-client.py answer [host]     # send {"cmd":"answer"}
  hfp-client.py hangup [host]     # send {"cmd":"hangup"}
  hfp-client.py dial <num> [host] # send {"cmd":"dial","number":<num>}

Default host: pi-hfp.local  (the Pi, via mDNS)
"""
import json
import socket
import sys
import time

PORT = 8765
DEFAULT_HOST = "pi-hfp.local"


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        raise SystemExit(2)
    mode = sys.argv[1]
    number = None
    args = sys.argv[2:]
    if mode == "dial":
        number = args.pop(0) if args else None
    host = args[0] if args else DEFAULT_HOST

    s = socket.create_connection((host, PORT))
    if mode == "listen":
        buf = b""
        while True:
            d = s.recv(4096)
            if not d:
                break
            buf += d
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                print(line.decode(), flush=True)
    else:
        cmd = {"cmd": mode}
        if number:
            cmd["number"] = number
        s.sendall((json.dumps(cmd) + "\n").encode())
        time.sleep(0.3)
        s.close()


if __name__ == "__main__":
    main()
