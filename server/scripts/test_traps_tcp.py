"""Three real clients verify storage traps and concurrent region-boundary crossings."""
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

class TrapClient(Client):
    async def pump(self):
        self.damage = 0
        self.slow_ms = 0
        self.position = None
        try:
            while True:
                kind, data = await read_frame(self.reader)
                if kind == 133: self.revision = struct.unpack('<Q', data)[0]
                if kind == 134: self.revision = max(self.revision, struct.unpack_from('<Q', data, 17)[0])
                if kind == 130: self.position = struct.unpack_from('<ffff', data, 4)
                if kind == 126:
                    offset, damage = 24, 0
                    for _ in range(10):
                        count = data[offset]; offset += 1
                        for _ in range(count):
                            damage += struct.unpack_from('<f', data, offset+1)[0]; offset += 5
                    self.damage = damage
                    self.slow_ms = struct.unpack_from('<I', data, offset)[0]
                await self.events.put((kind, data))
        except (asyncio.IncompleteReadError, ConnectionError):
            pass

async def act(c, action, item, kind=4):
    wire = await c.mutation(12, struct.pack('<HBHHBQ', action, kind, 0, 0, 0, item))
    await c.wait(134, lambda d: d[:16] == wire[:16] and d[16] == 1)
    await asyncio.sleep(.05)  # Drain the current revision notification.
    return wire

async def cross(c, seq):
    for n in range(seq, seq+52):
        await c.send(3, struct.pack('<Ifbbb', n, math.pi/2, 1, 0,0))
        await asyncio.sleep(.05)
    await c.send(3, struct.pack('<Ifbbb', seq+52, math.pi/2, 0, 0,0))
    await c.wait(130, lambda d: struct.unpack_from('<I', d)[0] >= seq+52)

async def walkthrough(r):
    a = await TrapClient().connect(r['port'], 'carrier')
    b = await TrapClient().connect(r['port'], 'walker')
    c = await TrapClient().connect(r['port'], 'follower')
    try:
        # Taking the entire closed basket is safe; opening it after reconnect is not.
        await act(a, 5, r['basket'])
        assert a.damage == 0
        await a.close()
        a = await TrapClient().connect(r['port'], 'carrier')
        await asyncio.sleep(.2)
        await act(a, 6, r['basket'], kind=6)
        assert a.damage > 0 and a.slow_ms > 0, (a.damage, a.slow_ms)
        damage = a.damage
        await act(a, 6, r['basket'], kind=6)
        assert a.damage <= damage, 'Spent storage trap fired again'
        # A denied opening must not fire or consume a locked container's trap.
        await a.mutation(12, struct.pack('<HBHHBQ', 6, 4, 0, 0, 0, r['chest']))
        await a.wait(114)
        assert a.damage <= damage
        # Crossing a region boundary and the pit injures exactly one player.
        await asyncio.gather(cross(b,1),cross(c,1))
        assert b.position[0] > 256 and c.position[0] > 256, (b.position,c.position)
        assert (b.damage > 0) != (c.damage > 0), (b.damage,c.damage)
        victim = b if b.damage else c
        assert victim.slow_ms > 0
    finally:
        await a.close(); await b.close(); await c.close()

class TrapsTCP(unittest.TestCase):
    def test_two_client_walkthrough(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-traps-tcp-') as folder:
            log = Path(folder) / 'server.log'
            with log.open('w') as output:
                fixture = subprocess.Popen(['escript', str(SCRIPTS / 'traps_tcp_fixture.escript'), folder], env=db.env,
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
                Path('/tmp/yonder-traps-tcp-failure.log').write_text(log.read_text())
                raise
            finally:
                if fixture.poll() is None:
                    fixture.stdin.write('stop\n'); fixture.stdin.flush(); fixture.wait(timeout=15)
                fixture.stdin.close()
                self.assertEqual(fixture.returncode, 0, log.read_text())

if __name__ == '__main__': unittest.main()
