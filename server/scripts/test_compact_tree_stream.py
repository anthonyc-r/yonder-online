"""A fresh compact world must stream trees before the player reaches a boundary.

Uses real TCP and a disposable PostgreSQL instance. Every cold chunk contains
96 trees, so snapshots also exercise multiple object pages. No editor needed.
"""
import collections
import json
import math
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time
import unittest
import zlib

from isolated_pg import IsolatedPostgres

SCRIPTS = Path(__file__).resolve().parent
SIZE = 512
TREES = 96


def write_compact_map(path):
    def section(kind, data):
        return struct.pack('<IQ', kind, len(data)) + data

    corner = struct.pack('<iBi', 80, 0, 20)
    tile = bytes([0, 0, 128, 128, 0, 0, 1, 128, 0])
    preview = struct.pack('<HH', 1, 1) + corner * 4 + tile + bytes(1)
    overview = struct.pack('<HHH', 16, 33, 33) + b''.join(
        corner + bytes([int(x < 32 and y < 32)])
        for y in range(33) for x in range(33))
    cells = list(range(0, TREES * 8, 8))
    tree_planes = (bytes(c & 255 for c in cells)
                   + bytes(c >> 8 for c in cells) + bytes(TREES) + bytes([3]) * TREES)
    chunks = [struct.pack('<I', 256)]
    for y in range(16):
        for x in range(16):
            cw, ch = 32 + int(x == 15), 32 + int(y == 15)
            heights = (bytes([160, 1]) + bytes(cw - 1)) * ch
            depths = (bytes([120]) + bytes(cw - 1)) * ch
            planes = b''.join(bytes([v]) * 1024 for v in tile)
            raw = (struct.pack('<BBHHII', 1, 1, 128, TREES, (y * 16 + x) * TREES + 1, 7)
                   + heights + depths + bytes(cw * ch) + planes + bytes(256) + tree_planes)
            compressed = zlib.compress(raw)
            chunks.append(struct.pack('<HHII', x, y, len(raw), len(compressed)) + compressed)
    path.write_bytes(
        struct.pack('<4sHHHfffI', b'YMAP', 6, SIZE, SIZE, 255.5, 255.5, 0, 4)
        + section(4, struct.pack('<HHI32sI', 1, 9, 6, bytes(32), 0))
        + section(6, struct.pack('<I', len(preview)) + zlib.compress(preview))
        + section(7, overview) + section(5, b''.join(chunks)))


class TreeStream:
    def __init__(self, connection):
        self.connection = connection
        self.buffer = b''
        self.pose = (255.5, 255.5)
        self.sequence = 0
        self.trees = {}
        self.epochs = {}
        self.complete = set()
        self.begins = collections.Counter()
        self.offsets = {}
        self.movement_packets = 0

    def send(self, kind, payload):
        self.connection.sendall(struct.pack('<IH', len(payload) + 2, kind) + payload)

    def move(self, forward):
        self.sequence += 1
        self.movement_packets += 1
        self.send(3, struct.pack('<Ifbbb', self.sequence, 0.0, forward, 0,0))

    def interest(self):
        cx, cy = (math.floor(v) // 32 for v in self.pose)
        return {(x, y) for y in range(cy - 4, cy + 5) for x in range(cx - 4, cx + 5)}

    def receive(self):
        try:
            data = self.connection.recv(1048576)
        except socket.timeout:
            return
        if not data:
            raise AssertionError('Server closed the TCP connection')
        self.buffer += data
        while len(self.buffer) >= 4:
            size = struct.unpack_from('<I', self.buffer)[0]
            if len(self.buffer) < size + 4:
                break
            kind = struct.unpack_from('<H', self.buffer, 4)[0]
            payload = self.buffer[6:size + 4]
            self.buffer = self.buffer[size + 4:]
            self.accept(kind, payload)

    def accept(self, kind, payload):
        if kind == 100:
            self.send(2, struct.pack('<H', 11) + b'tree_stream' + struct.pack('<H', 7) + b'fixture')
        elif kind == 102:
            raise AssertionError('Login failed: ' + repr(payload))
        elif kind == 101:
            self.pose = struct.unpack_from('<ff', payload, 8)
        elif kind == 130:
            self.pose = struct.unpack_from('<ff', payload, 4)
        elif kind == 118:
            key = struct.unpack('<HH', payload)
            self.complete.discard(key)
            self.trees.pop(key, None)
            self.epochs.pop(key, None)
        elif kind == 137:
            epoch, x, y = struct.unpack_from('<QHH', payload)
            key = (x, y)
            self.complete.discard(key)
            self.epochs[key] = epoch
            self.trees[key] = []
            self.offsets[key] = []
            self.begins[key] += 1
        elif kind == 138:
            epoch, offset, last, x, y, walls, items, count = struct.unpack_from('<QIBHHHHH', payload)
            key = (x, y)
            # Animals and starter refuge are disabled; only authored trees exist.
            assert walls == items == 0, (key, walls, items)
            assert len(payload) == 23 + count * 24 and count <= 64
            assert self.epochs[key] == epoch and offset == len(self.trees[key])
            assert key not in self.complete
            self.offsets[key].append(offset)
            self.trees[key].extend(struct.unpack_from('<Q', payload, 23 + i * 24)[0] for i in range(count))
            if last:
                self.complete.add(key)

    def await_interest(self, seconds=30):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline and not self.interest() <= self.complete:
            self.receive()
        missing = sorted(self.interest() - self.complete)
        assert not missing, f'Tree stream stalled; only {81 - len(missing)}/81 chunks complete; missing {missing}'
        for key in self.interest():
            assert len(self.trees[key]) == len(set(self.trees[key])) == TREES, key
            assert self.offsets[key] == [0, 64], (key, self.offsets[key])


class CompactTreeStream(unittest.TestCase):
    def test_stationary_login_and_boundary_crossing(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-compact-tree-stream-') as directory:
            root = Path(directory)
            write_compact_map(root / 'fixture.ymap')
            log = root / 'server.log'
            with log.open('w') as stream:
                fixture = subprocess.Popen(
                    ['escript', str(SCRIPTS / 'compact_tree_stream_fixture.escript'), directory],
                    env=db.env, stdin=subprocess.PIPE, stdout=stream, stderr=subprocess.STDOUT, text=True)
            try:
                ready = None
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline and fixture.poll() is None:
                    ready = next((json.loads(line[6:]) for line in log.read_text().splitlines()
                                  if line.startswith('READY ')), None)
                    if ready:
                        break
                    time.sleep(.05)
                self.assertIsNotNone(ready, log.read_text()[-6000:])
                with socket.create_connection(('127.0.0.1', ready['port'])) as connection:
                    connection.settimeout(.02)
                    client = TreeStream(connection)
                    client.send(1, struct.pack('<H', ready['protocol']))
                    client.await_interest()
                    self.assertEqual(client.movement_packets, 0)
                    self.assertTrue(all(client.begins[k] == 1 for k in client.interest()))
                    first_interest = client.interest()
                    first_trees = {key: set(client.trees[key]) for key in first_interest}
                    # Crossing 256 also hands the player to the adjacent region.
                    deadline = time.monotonic() + 5
                    next_move = 0
                    while time.monotonic() < deadline and client.pose[1] < 256.2:
                        now = time.monotonic()
                        if now >= next_move:
                            client.move(1)
                            next_move = now + .05
                        client.receive()
                    client.move(0)
                    self.assertGreaterEqual(client.pose[1], 256.2, 'Movement failed to cross the boundary')
                    self.assertNotEqual(client.interest(), first_interest)
                    client.await_interest()
                    for key in first_interest & client.interest():
                        self.assertEqual(set(client.trees[key]), first_trees[key])
            finally:
                if fixture.poll() is None:
                    fixture.stdin.write('stop\n')
                    fixture.stdin.flush()
                    try:
                        fixture.communicate(timeout=10)
                    except subprocess.TimeoutExpired:
                        fixture.kill()
                        fixture.communicate()


if __name__ == '__main__':
    unittest.main()
