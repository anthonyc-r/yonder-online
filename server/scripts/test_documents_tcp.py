"""Two real protocol-43 clients: note writing/replay, cross-region trade and reconnect."""
import asyncio
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import time
import unittest
import uuid
from isolated_pg import IsolatedPostgres
from tcp_load import PROTOCOL, frame, read_frame, string
SCRIPTS = Path(__file__).resolve().parent

class Client:
    async def connect(self, port, user):
        self.reader, self.writer = await asyncio.open_connection('127.0.0.1', port)
        self.revision = 0
        self.events = asyncio.Queue()
        await self.send(1, struct.pack('<H', PROTOCOL))
        assert (await read_frame(self.reader))[0] == 100
        await self.send(2, string(user) + string('fixture'))
        self.task = asyncio.create_task(self.pump())
        self.id = struct.unpack_from('<Q', await self.wait(101))[0]
        await self.wait(126)
        assert self.revision > 0
        return self

    async def pump(self):
        try:
            while True:
                kind, data = await read_frame(self.reader)
                if kind == 133: self.revision = struct.unpack('<Q', data)[0]
                if kind == 134: self.revision = max(self.revision, struct.unpack_from('<Q', data, 17)[0])
                await self.events.put((kind, data))
        except (asyncio.IncompleteReadError, ConnectionError):
            pass

    async def wait(self, kind, predicate=lambda _: True):
        async def find():
            while True:
                k, data = await self.events.get()
                if k == 114 and kind != 114: raise AssertionError(data)
                if k == kind and predicate(data): return data
        return await asyncio.wait_for(find(), 20)

    async def send(self, kind, data=b''):
        self.writer.write(frame(kind, data)); await self.writer.drain()

    async def mutation(self, kind, data, wire=None):
        wire = wire or uuid.uuid4().bytes + struct.pack('<QH', self.revision, kind) + data
        await self.send(14, wire)
        return wire

    async def document(self, op, item, aux=1, text=''):
        data = struct.pack('<BQQ', op, item, aux) + string(text)
        if op: return await self.mutation(19, data)
        await self.send(19, data)

    async def trade(self, op, trade, rev=0, item=0, count=0):
        data = struct.pack('<BQI QI'.replace(' ', ''), op, trade, rev, item, count)
        if op == 4: return await self.mutation(20, data)
        await self.send(20, data)

    async def close(self):
        self.writer.close(); await self.writer.wait_closed()
        self.task.cancel()
        await asyncio.gather(self.task, return_exceptions=True)

def text(data):
    n = struct.unpack_from('<H', data, 19)[0]
    return data[21:21+n].decode()

async def walkthrough(r):
    a = await Client().connect(r['port'], 'scribe')
    b = await Client().connect(r['port'], 'reader')
    try:
        pour = await a.mutation(21, struct.pack('<QQH', r['pen'], r['bottle'], 308))
        await a.wait(134, lambda d: d[:16] == pour[:16] and d[16] == 1)
        # A reconnect/replay must return the committed result, not try to pour an empty pen again.
        await a.close()
        a = await Client().connect(r['port'], 'scribe')
        await a.mutation(21, b'', pour)
        await a.wait(134, lambda d: d[:16] == pour[:16] and d[16] == 1)
        restore = await a.mutation(21, struct.pack('<QQH', r['bottle'], r['pen'], 308))
        await a.wait(134, lambda d: d[:16] == restore[:16] and d[16] == 1)
        saved = await a.document(1, r['paper'], r['pen'], 'Hello, holder.')
        await a.wait(153)
        await a.wait(134, lambda d: d[:16] == saved[:16] and d[16] == 1)
        # Retrying the same reconnect-safe operation cannot append twice.
        await a.mutation(19, b'', saved)
        await a.wait(134, lambda d: d[:16] == saved[:16] and d[16] == 1)
        await a.document(0, r['paper'])
        assert text(await a.wait(152)) == 'Hello, holder.'
        await a.trade(0, b.id)
        first = await a.wait(154); await b.wait(154)
        tid, rev = struct.unpack_from('<QI', first)
        await a.trade(1, tid, rev, r['paper'])
        rev = struct.unpack_from('<I', await a.wait(154), 8)[0]
        await b.wait(154, lambda d: struct.unpack_from('<I', d, 8)[0] == rev)
        await b.trade(1, tid, rev, r['coins'], 3)
        rev = struct.unpack_from('<I', await b.wait(154), 8)[0]
        await a.wait(154, lambda d: struct.unpack_from('<I', d, 8)[0] == rev)
        # Borrowed document access is restricted to this trade.
        await b.document(0, r['paper']); assert text(await b.wait(152)) == 'Hello, holder.'
        await a.trade(3, tid, rev); await a.wait(154); await b.wait(154)
        await b.trade(3, tid, rev); await a.wait(154); await b.wait(154)
        accept_a = await a.trade(4, tid, rev)
        await a.wait(134, lambda d: d[:16] == accept_a[:16])
        await b.trade(4, tid, rev)
        assert b'Trade completed' in await a.wait(155)
        assert b'Trade completed' in await b.wait(155)
        await b.document(0, r['paper']); assert text(await b.wait(152)) == 'Hello, holder.'
        await a.document(0, r['paper']); await a.wait(114)
        # Gifts are allowed, but disconnect before acceptance releases reservations.
        await a.trade(0, b.id)
        first = await a.wait(154); await b.wait(154)
        tid, rev = struct.unpack_from('<QI', first)
        await b.trade(1, tid, rev, r['paper']); await a.wait(154); await b.wait(154)
        await b.close(); await a.wait(155)
        b = await Client().connect(r['port'], 'reader')
        await b.document(0, r['paper']); assert text(await b.wait(152)) == 'Hello, holder.'
    finally:
        await a.close(); await b.close()

class DocumentsTCP(unittest.TestCase):
    def test_two_client_walkthrough(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-doc-tcp-') as folder:
            log = Path(folder)/'server.log'
            with log.open('w') as output:
                fixture = subprocess.Popen(['escript', str(SCRIPTS/'documents_tcp_fixture.escript'), folder], env=db.env,
                    stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT, text=True)
            try:
                ready = None; deadline = time.monotonic()+30
                while fixture.poll() is None and time.monotonic()<deadline:
                    lines = [line[6:] for line in log.read_text().splitlines() if line.startswith('READY ')]
                    if lines: ready = json.loads(lines[-1]); break
                    time.sleep(.05)
                self.assertIsNotNone(ready, log.read_text())
                asyncio.run(walkthrough(ready))
            except BaseException:
                Path('/tmp/yonder-documents-tcp-failure.log').write_text(log.read_text())
                raise
            finally:
                if fixture.poll() is None:
                    fixture.stdin.write('stop\n'); fixture.stdin.flush(); fixture.wait(timeout=15)
                fixture.stdin.close()
                self.assertEqual(fixture.returncode, 0, log.read_text())
if __name__ == '__main__': unittest.main()
