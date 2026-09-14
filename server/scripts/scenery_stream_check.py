#!/usr/bin/env python3
"""No-movement login must stream all nearby chunks despite deferred corpse decay.

Uses a disposable PostgreSQL instance, never the user's running world.
"""
import collections
import json
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time
from isolated_pg import IsolatedPostgres

scripts = Path(__file__).resolve().parent


def page_trees(payload):
    """Skip protocol-33 walls/items and decode the fixed-width tree records."""
    cursor = 17
    walls = struct.unpack_from('<H', payload, cursor)[0]
    cursor += 2 + walls * 8
    items = struct.unpack_from('<H', payload, cursor)[0]
    cursor += 2
    for _ in range(items):
        cursor += 29 + 16  # Item identity/pose, then mine cell/floor/light.
        mine = payload[cursor]
        cursor += 1 + (17 if mine else 0)
        parts = struct.unpack_from('<H', payload, cursor)[0]
        cursor += 2 + parts * 47
    count = struct.unpack_from('<H', payload, cursor)[0]
    cursor += 2
    assert walls + items + count <= 64 and cursor + count * 24 == len(payload)
    return [struct.unpack_from('<Q', payload, cursor + i * 24)[0] for i in range(count)]


with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-scenery-stream-") as folder:
    root = Path(folder)
    trees = []
    for cy in range(2):
        for cx in range(3):
            for i in range(300):
                trees.append(struct.pack('<IBBHHHHBB', len(trees) + 1, 0, 3,
                                         cx * 32 + i % 20, cy * 32 + i // 20, 32768, 32768, i % 256, 128))
    terrain = struct.pack('<hBh', 80, 0, 20) * (161 * 97)
    forest = struct.pack('<I', len(trees)) + b''.join(trees)
    (root / 'fixture.ymap').write_bytes(struct.pack('<4sHHHfffI', b'YMAP', 2, 160, 96, 42.5, 30.5, 0, 2)
                                      + struct.pack('<II', 1, len(terrain)) + terrain
                                      + struct.pack('<II', 2, len(forest)) + forest)
    log = root / 'server.log'
    with log.open('w') as stream:
        fixture = subprocess.Popen(['escript', str(scripts / 'scenery_stream_fixture.escript'), folder],
                                   env=db.env, stdin=subprocess.PIPE, stdout=stream, stderr=subprocess.STDOUT, text=True)
    try:
        deadline = time.monotonic() + 60
        ready = None
        while time.monotonic() < deadline and fixture.poll() is None:
            ready = next((json.loads(line[6:]) for line in log.read_text().splitlines() if line.startswith('READY ')), None)
            if ready:
                break
            time.sleep(.1)
        if not ready:
            raise RuntimeError(log.read_text()[-6000:])
        with socket.create_connection(('127.0.0.1', ready['port'])) as connection:
            connection.settimeout(.2)
            def send(kind, payload):
                connection.sendall(struct.pack('<IH', len(payload) + 2, kind) + payload)
            send(1, struct.pack('<H', 33))
            buffer = b''
            started = time.monotonic()
            begins, pages = collections.Counter(), collections.Counter()
            completed, offsets = set(), {}
            tree_ids = collections.defaultdict(list)
            while time.monotonic() - started < 10 and len(completed) < 15:
                try:
                    data = connection.recv(1048576)
                except socket.timeout:
                    continue
                if not data:
                    break
                buffer += data
                while len(buffer) >= 4 and len(buffer) >= 4 + struct.unpack_from('<I', buffer)[0]:
                    length = struct.unpack_from('<I', buffer)[0]
                    kind = struct.unpack_from('<H', buffer, 4)[0]
                    payload = buffer[6:4 + length]
                    buffer = buffer[4 + length:]
                    if kind == 100:
                        send(2, struct.pack('<H', 7) + b'scenery' + struct.pack('<H', 7) + b'fixture')
                    elif kind == 102:
                        raise RuntimeError('Login failed: ' + repr(payload))
                    elif kind == 137:
                        key = struct.unpack_from('<HH', payload, 8)
                        begins[key] += 1
                        offsets[key] = []
                    elif kind == 138:
                        key = struct.unpack_from('<HH', payload, 13)
                        offset = struct.unpack_from('<I', payload, 8)[0]
                        offsets[key].append(offset)
                        pages[key] += 1
                        tree_ids[key].extend(page_trees(payload))
                        if payload[12]:
                            completed.add(key)
            result = {'completed_chunks': len(completed), 'chunk_begins': sum(begins.values()),
                      'object_pages': sum(pages.values()), 'seconds': round(time.monotonic() - started, 3),
                      'trees': sum(len(ids) for ids in tree_ids.values()),
                      'movement_packets_sent': 0}
            print(json.dumps(result), flush=True)
            assert len(completed) == 15, 'Stationary login stalled before all neighbouring chunks completed'
            assert all(begins[k] == 1 for k in completed), 'Chunk stream restarted during deferred cleanup'
            for cy in range(2):
                for cx in range(3):
                    assert offsets[(cx, cy)] == [0, 64, 128, 192, 256], 'Tree pages were missing or out of order'
                    ids = tree_ids[(cx, cy)]
                    assert len(ids) == len(set(ids)) == 300, 'Missing or duplicate tree objects'
            print('PASS 1,800 trees across six chunks and all 15 chunks streamed without moving', flush=True)
    finally:
        if fixture.poll() is None:
            fixture.stdin.write('stop\n')
            fixture.stdin.flush()
            try:
                fixture.communicate(timeout=10)
            except subprocess.TimeoutExpired:
                fixture.kill()
                fixture.wait()
