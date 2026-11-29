"""Real clients and disposable PostgreSQL: permanent markings, repairs and recovery."""
import asyncio
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import time
import unittest
from isolated_pg import IsolatedPostgres
from test_documents_tcp import Client, SCRIPTS
from tcp_load import read_frame, string


class Observer(Client):
    async def connect(self, port, user):
        self.items = {}
        self.seen = []
        return await super().connect(port, user)

    async def pump(self):
        try:
            while True:
                kind, data = await read_frame(self.reader)
                self.seen.append((kind, data))
                if kind == 133: self.revision = struct.unpack('<Q', data)[0]
                if kind == 134: self.revision = max(self.revision, struct.unpack_from('<Q', data, 17)[0])
                if kind == 111:
                    count = struct.unpack_from('<H', data, 1)[0]
                    self.items = {}
                    for n in range(count):
                        iid, typ, material, q, damage, weight = struct.unpack_from('<QHBHBI', data, 3 + n * 18)
                        self.items[iid] = dict(type=typ, quality=q/100, damage=damage, weight=weight)
                await self.events.put((kind, data))
        except (asyncio.IncompleteReadError, ConnectionError):
            pass

    async def until(self, predicate, timeout=35):
        async def poll():
            while not predicate():
                await asyncio.sleep(.025)
        await asyncio.wait_for(poll(), timeout)

    async def context(self, action, target):
        # Inventory kind 6; ground kind 4.
        body = struct.pack('<HBHHBQ', action, 6, 0, 0, 0, target)
        if action > 1: return await self.mutation(12, body)
        await self.send(12, body)

    async def mark(self, op, target, tool, text):
        return await self.mutation(23, struct.pack('<BQQ', op, target, tool) + string(text))

    async def menu(self, target):
        await self.send(11, struct.pack('<IBHHBQ', 1, 6, 0, 0, 0, target))
        data = await self.wait(116)
        ids, pos = [], 5
        for _ in range(data[4]):
            action, group, length = struct.unpack_from('<HBH', data, pos)
            ids.append(action); pos += 5 + length
        return ids

    async def committed(self, wire):
        return await self.wait(134, lambda d: d[:16] == wire[:16] and d[16] in (1, 2))


async def walkthrough(r):
    a = await Observer().connect(r['port'], 'crafter')
    b = await Observer().connect(r['port'], 'collector')
    banner, needle = r['banner'], r['needle']
    try:
        await a.until(lambda: banner in a.items)
        # Only possession grants marking access, irrespective of creator.
        await b.mark(0, banner, needle, 'Intruder')
        await b.wait(114)
        # Naming is immediate with empty hands, no action bar and no tool wear.
        select = await a.mutation(9, bytes([255])); await a.committed(select)
        before = dict(a.items[needle]); seen = len(a.seen)
        wire = await a.mark(0, banner, 0, 'Dawn Standard')
        await a.committed(wire)
        assert any(k == 111 and b'banner [Dawn Standard]' in d for k, d in a.seen[seen:])
        assert not any(k == 119 for k, _ in a.seen[seen:])
        assert a.items[needle] == before
        await a.mutation(23, b'', wire)
        await a.committed(wire)
        renamed = await a.mark(0, banner, 0, 'Recovered Standard')
        await a.committed(renamed)
        # Replaying the original naming command cannot restore the older name.
        await a.mutation(23, b'', wire); await a.committed(wire)
        await a.context(1, banner)
        history = await a.wait(113)
        assert b'Recovered Standard' in history and b'Dawn Standard' not in history
        select = await a.mutation(9, bytes([0])); await a.committed(select)
        menu = await a.menu(banner)
        assert menu[:2] == [1, 1400] and 1401 in menu
        for _ in range(8):
            saved = await a.mark(1, banner, needle, 'Recovered from the wreck')
            await a.committed(saved)
            await a.context(1, banner)
            if b'Recovered from the wreck' in await a.wait(113): break
        else: raise AssertionError('No successful inscription attempt')
        # A replay cannot append a second copy.
        await a.mutation(23, b'', saved); await a.committed(saved)
        await a.context(1, banner)
        history = await a.wait(113)
        assert history.count(b'Recovered from the wreck') == 1
        assert b'Inscription: ' in history and b'(player-authored)' not in history
        menu = await a.menu(banner)
        assert menu[:2] == [1, 1400] and 1401 not in menu
        repair = await a.context(1402, banner)
        await a.until(lambda: a.items[banner]['damage'] < 4)
        await a.context(0, banner)
        await a.wait(120, lambda d: d[-1] == 1)
        damage = a.items[banner]['damage']; quality = a.items[banner]['quality']
        assert 0 < damage < 4 and quality < 100
        await asyncio.sleep(6)
        assert a.items[banner]['damage'] == damage
        await a.close()
        a = await Observer().connect(r['port'], 'crafter')
        await a.until(lambda: banner in a.items)
        assert a.items[banner]['damage'] == damage
        assert a.items[banner]['quality'] == quality
        await a.mutation(12, b'', repair)
        await a.wait(134, lambda d: d[:16] == repair[:16] and d[16] == 3)
        await asyncio.sleep(6)
        assert a.items[banner]['damage'] == damage
        # Recover the same physical object through ordinary ground transfers.
        dropped = await a.context(2, banner); await a.committed(dropped)
        take = await b.mutation(12, struct.pack('<HBHHBQ', 5, 4, 0, 0, 0, banner)); await b.committed(take)
        await b.until(lambda: banner in b.items)
        await b.context(1, banner)
        history = await b.wait(113)
        assert b'Recovered Standard' in history and b'Recovered from the wreck' in history
        dropped = await b.context(2, banner); await b.committed(dropped)
        take = await a.mutation(12, struct.pack('<HBHHBQ', 5, 4, 0, 0, 0, banner)); await a.committed(take)
        await a.until(lambda: banner in a.items)
        await a.context(1402, banner)
        await a.until(lambda: a.items[banner]['damage'] == 0)
        await asyncio.sleep(.2)
        assert a.items[banner]['quality'] < quality
        return a.items[banner]['quality']
    finally:
        await a.close(); await b.close()


async def after_restart(port, banner, quality):
    a = await Observer().connect(port, 'crafter')
    try:
        await a.until(lambda: banner in a.items)
        assert a.items[banner]['damage'] == 0 and a.items[banner]['quality'] == quality
        await a.context(1, banner)
        history = await a.wait(113)
        assert b'Recovered Standard' in history and history.count(b'Recovered from the wreck') == 1
    finally:
        await a.close()


class IdentityTCP(unittest.TestCase):
    def test_identity_repair_and_recovery(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-identity-tcp-') as folder:
            log = Path(folder)/'server.log'
            with log.open('w') as output:
                fixture = subprocess.Popen(['escript', str(SCRIPTS/'identity_tcp_fixture.escript'), folder],
                    env=db.env, stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT, text=True)
            try:
                def await_line(prefix):
                    deadline = time.monotonic()+35
                    while fixture.poll() is None and time.monotonic()<deadline:
                        lines = [line[len(prefix):] for line in log.read_text().splitlines() if line.startswith(prefix)]
                        if lines: return lines[-1]
                        time.sleep(.05)
                    self.fail(log.read_text())
                ready = json.loads(await_line('READY '))
                quality = asyncio.run(walkthrough(ready))
                fixture.stdin.write('restart\n'); fixture.stdin.flush()
                port = int(await_line('RESTARTED '))
                asyncio.run(after_restart(port, ready['banner'], quality))
            except BaseException:
                Path('/tmp/yonder-identity-tcp-failure.log').write_text(log.read_text())
                raise
            finally:
                if fixture.poll() is None:
                    fixture.stdin.write('stop\n'); fixture.stdin.flush(); fixture.wait(timeout=15)
                fixture.stdin.close()
                self.assertEqual(fixture.returncode, 0, log.read_text())

if __name__ == '__main__': unittest.main()
