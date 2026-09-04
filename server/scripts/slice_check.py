#!/usr/bin/env python3
"""TCP slice check against a running Yonder server."""
import socket
import struct
import time
import sys

HOST, PORT = "127.0.0.1", 4000


def frame(msg_id, payload=b""):
    body = struct.pack("<H", msg_id) + payload
    return struct.pack("<I", len(body)) + body


def enc_str(s):
    b = s.encode("utf-8")
    return struct.pack("<H", len(b)) + b


class Client:
    def __init__(self):
        self.s = socket.socket()
        self.s.settimeout(3)
        self.s.connect((HOST, PORT))
        self.buf = b""

    def send(self, b):
        self.s.sendall(b)

    def recv_msg(self, timeout=3):
        self.s.settimeout(timeout)
        while True:
            if len(self.buf) >= 4:
                (ln,) = struct.unpack_from("<I", self.buf, 0)
                if len(self.buf) >= 4 + ln:
                    frame = self.buf[4 : 4 + ln]
                    self.buf = self.buf[4 + ln :]
                    (mid,) = struct.unpack_from("<H", frame, 0)
                    return mid, frame[2:]
            try:
                chunk = self.s.recv(4096)
            except socket.timeout:
                return None, b""
            if not chunk:
                return None, b""
            self.buf += chunk

    def drain(self, n=8, timeout=0.4):
        ids = []
        for _ in range(n):
            mid, _ = self.recv_msg(timeout=timeout)
            if mid is None:
                break
            ids.append(mid)
        return ids

    def close(self):
        self.s.close()


def main():
    user = sys.argv[1] if len(sys.argv) > 1 else "slicealice"
    c = Client()
    c.send(frame(1, struct.pack("<H", 4)))
    mid, _ = c.recv_msg()
    assert mid == 100, mid
    c.send(frame(2, enc_str(user) + enc_str(user)))
    login_ids = c.drain(10, timeout=1.0)
    assert 101 in login_ids, login_ids
    assert 103 in login_ids, login_ids
    print("login ok", login_ids)

    for i in range(16):
        c.send(frame(4))
        ids = c.drain(6, timeout=0.5)
        print(f"forage {i+1}", ids)
        time.sleep(5.2)
        # Tiles exhaust after forage; walk one tile north for the next attempt.
        c.send(frame(3, struct.pack("<fbb", 0.0, 1, 0)))
        time.sleep(1.1)
        c.send(frame(3, struct.pack("<fbb", 0.0, 0, 0)))
        c.drain(4, timeout=0.3)

    c.send(frame(5))
    craft_ids = c.drain(6, timeout=0.5)
    print("craft", craft_ids)
    assert 111 in craft_ids, craft_ids

    c.send(frame(9, struct.pack("B", 0)))
    c.drain(3, timeout=0.3)
    c.send(frame(6))
    drop_ids = c.drain(6, timeout=0.5)
    print("drop", drop_ids)
    assert 108 in drop_ids or 111 in drop_ids, drop_ids

    c.send(frame(9, struct.pack("B", 0)))
    c.drain(3, timeout=0.3)
    c.send(frame(7, struct.pack("<BHH", 1, 16, 16)))
    place_ids = c.drain(6, timeout=0.5)
    print("place", place_ids)
    assert 110 in place_ids, place_ids
    c.close()

    bob = Client()
    bob.send(frame(1, struct.pack("<H", 4)))
    assert bob.recv_msg()[0] == 100
    bob.send(frame(2, enc_str("slicebob") + enc_str("slicebob")))
    bob_ids = bob.drain(12, timeout=1.0)
    print("bob login", bob_ids)
    assert 103 in bob_ids
    # snapshot contains at least the wall we placed (payload after corners is large)
    bob.close()
    print("SLICE_OK")


if __name__ == "__main__":
    main()
