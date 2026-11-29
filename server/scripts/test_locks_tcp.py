"""Two real clients verify private door, container, and boat authorization."""
import asyncio
import json
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import time
import unittest
from isolated_pg import IsolatedPostgres
from test_documents_tcp import Client, SCRIPTS
from tcp_load import read_frame

class LockClient(Client):
    async def pump(self):
        self.inventory = b''
        self.skills = b''
        self.blocked_edges = set()
        self.vessels = {}
        try:
            while True:
                kind, data = await read_frame(self.reader)
                if kind == 133: self.revision = struct.unpack('<Q', data)[0]
                if kind == 134: self.revision = max(self.revision, struct.unpack_from('<Q', data, 17)[0])
                if kind == 111: self.inventory = data
                if kind == 112: self.skills = data
                if kind == 147: self.vessels[struct.unpack_from('<Q', data)[0]] = data
                if kind == 157:
                    reset, count = struct.unpack_from('<BH', data)
                    if reset: self.blocked_edges.clear()
                    self.blocked_edges.update(struct.unpack_from('<BHH', data, 3 + 5 * n) for n in range(count))
                await self.events.put((kind, data))
        except (asyncio.IncompleteReadError, ConnectionError):
            pass


async def action(c, act, item=0, *, kind=4, x=0, y=0, edge=0, success=True):
    data = struct.pack('<HBHHBQ', act, kind, x, y, edge, item)
    wire = await c.mutation(12, data)
    if success:
        await c.wait(134, lambda d: d[:16] == wire[:16] and d[16] == 1)
    else:
        await c.wait(114)
    return wire

async def move(c, first, direction):
    for n in range(first, first + 28):
        await c.send(3, struct.pack('<Ifbbb', n, math.pi / 2, direction, 0,0))
        await asyncio.sleep(.05)
    await c.send(3, struct.pack('<Ifbbb', first + 28, math.pi / 2, 0, 0,0))
    ack = await c.wait(130, lambda d: struct.unpack_from('<I', d)[0] >= first + 28)
    return struct.unpack_from('<f', ack, 4)[0]

async def walkthrough(r):
    a = await LockClient().connect(r['port'], 'owner')
    b = await LockClient().connect(r['port'], 'visitor')
    try:
        await asyncio.sleep(.4)
        assert (1, 11, 10) in b.blocked_edges
        assert (1, 11, 10) not in a.blocked_edges
        # Both can see the open door, but only the key holder may cross.
        bx = await move(b, 1, 1)
        ax = await move(a, 1, 1)
        assert bx < 11 < ax, (bx, ax)
        await move(a, 40, -1)
        # A newly fitted lock revokes an existing viewer before future updates.
        await b.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        assert struct.unpack_from('<Q', await b.wait(128))[0] == r['chest']
        await action(a, 1250, r['chest'])
        assert struct.unpack_from('<Q', await b.wait(129))[0] == r['chest']
        await b.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        await b.wait(114)
        await a.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        await a.wait(128)
        # Cancelling a timed pick must not wear the tool or remove the lock.
        picks_before = b.inventory[3:21]
        skill_before = struct.unpack_from('<H', b.skills, 56)[0]
        await b.mutation(12, struct.pack('<HBHHBQ', 1252, 4, 0, 0, 0, r['chest']))
        await b.wait(119)
        await b.send(12, struct.pack('<HBHHBQ', 0, 4, 0, 0, 0, r['chest']))
        await b.wait(120)
        await b.close()
        b = await LockClient().connect(r['port'], 'visitor')
        await asyncio.sleep(.3)  # Allow reconnect lifecycle persistence to settle.
        assert b.inventory[3:21] == picks_before, 'Cancelled picking changed the tool'
        assert struct.unpack_from('<H', b.skills, 56)[0] == skill_before
        assert (1, 11, 10) in b.blocked_edges
        await b.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        await b.wait(114)
        # Keyless passengers board; they neither auto-claim nor take the helm.
        await action(b, 810, r['boat'])
        await action(b, 812, r['boat'], success=False)
        await action(b, 820, r['boat'], success=False)
        await action(a, 810, r['boat'])
        await action(a, 820, r['boat'])
        await action(b, 819, r['boat'])  # A keyless passenger may row.
        # Store the helmsman's only boat key in the unlocked chest. Helm and
        # cargo access must be revoked; possession elsewhere does not count.
        await a.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        await a.wait(128)
        wire = await a.mutation(22, struct.pack('<BQQ', 1, r['chest'], r['boat_key']))
        await a.wait(134, lambda d: d[:16] == wire[:16] and d[16] == 1)
        await asyncio.sleep(.2)
        boat = a.vessels[r['boat']]
        assert struct.unpack_from('<Q', boat, 32)[0] == 0, 'Key loss must release the helm'
        assert boat[30] & 1 and struct.unpack_from('<f', boat, 22)[0] == 0, 'Key loss must anchor and stop'
        await action(a, 812, r['boat'], success=False)
        await action(a, 820, r['boat'], success=False)
        # Remove lock returns the original identity, and access becomes public.
        await action(a, 1251, r['chest'])
        await b.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        await b.wait(128)
    finally:
        await a.close()
        await b.close()

class LocksTCP(unittest.TestCase):
    def test_two_client_walkthrough(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-locks-tcp-') as folder:
            log = Path(folder) / 'server.log'
            with log.open('w') as output:
                fixture = subprocess.Popen(['escript', str(SCRIPTS / 'locks_tcp_fixture.escript'), folder], env=db.env,
                                           stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT, text=True)
            try:
                ready = None
                deadline = time.monotonic() + 30
                while fixture.poll() is None and time.monotonic() < deadline:
                    lines = [line[6:] for line in log.read_text().splitlines() if line.startswith('READY ')]
                    if lines:
                        ready = json.loads(lines[-1]); break
                    time.sleep(.05)
                self.assertIsNotNone(ready, log.read_text())
                asyncio.run(walkthrough(ready))
            except BaseException:
                Path('/tmp/yonder-locks-tcp-failure.log').write_text(log.read_text())
                raise
            finally:
                if fixture.poll() is None:
                    fixture.stdin.write('stop\n'); fixture.stdin.flush(); fixture.wait(timeout=15)
                fixture.stdin.close()
                self.assertEqual(fixture.returncode, 0, log.read_text())

if __name__ == '__main__': unittest.main()
