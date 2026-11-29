"""Real TCP combat and region-crossing regression; never a hosting qualification."""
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
from tcp_load import PROTOCOL, frame, read_frame, string

SCRIPTS = Path(__file__).resolve().parent

async def encounter(port, target, cross=False):
    reader, writer = await asyncio.open_connection('127.0.0.1', port)
    async def send(kind, data=b''):
        writer.write(frame(kind, data)); await writer.drain()
    await send(1, struct.pack('<H', PROTOCOL))
    assert (await read_frame(reader))[0] == 100
    await send(2, string('load_1') + string('load-test-only'))
    actor = None
    while True:
        kind, data = await asyncio.wait_for(read_frame(reader), 10)
        if kind == 101: actor = struct.unpack_from('<Q', data)[0]
        if kind == 126: break
    await send(16, struct.pack('<BIQ', 1, 1, target))
    found_hit = False
    combat_chat = False
    incoming_chat = False
    trained = False
    crossed = False
    max_x = 0
    states = set()
    deadline = time.monotonic() + 9
    async def movement():
        if not cross: return
        for seq in range(1, 21):
            await send(3, struct.pack('<Ifbbb', seq, math.pi/2, 1, 0,0))
            await asyncio.sleep(.05)
        await send(3, struct.pack('<Ifbbb', 21, math.pi/2, 0, 0,0))
    moving = asyncio.create_task(movement())
    try:
        while time.monotonic() < deadline:
            kind, data = await asyncio.wait_for(read_frame(reader), 3)
            if kind == 142:
                fields = struct.unpack('<BQQIQBBIQQ', data)
                states.add((fields[0], fields[5]))
            elif kind == 143:
                attacker, sequence, victim, damage, broken = struct.unpack('<QIQfB', data)
                if attacker == actor and victim == target and damage > 0: found_hit = True
            elif kind == 113:
                length, = struct.unpack_from('<H', data)
                message = data[2:2+length].decode('utf-8')
                combat_chat |= "load_1 strikes Bear's " in message
                incoming_chat |= "Bear bites load_1's " in message
            elif kind == 112:
                skills = struct.unpack('<32H', data)
                trained |= skills[16] > 8000 and skills[17] > 8000
            elif kind == 130:
                seq, x, y, z, yaw = struct.unpack('<Iffff', data)
                max_x = max(max_x, x)
                crossed = x > 256.05
            elif kind == 114:
                raise AssertionError(data)
            if found_hit and combat_chat and incoming_chat and trained and (not cross or crossed): break
        assert found_hit, ('no player hit', states, max_x)
        assert combat_chat and incoming_chat, ('missing named combat chat', combat_chat, incoming_chat)
        assert trained, 'both combat skills should advance after committed exchanges'
        assert not cross or crossed, ('region crossing failed', max_x)
        assert (0, 2) in states, ('no player wind-up', states)
    finally:
        await moving
        writer.close(); await writer.wait_closed()

class CombatTCP(unittest.TestCase):
    def test_encounter_and_boundary(self):
        for layout in ('spread', 'boundary'):
            with self.subTest(layout=layout), IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-combat-tcp-') as folder:
                root = Path(folder)
                count = 513 * 65
                with (root/'fixture.ymap').open('wb') as output:
                    output.write(struct.pack('<4sHHHfffI', b'YMAP', 2, 512, 64, 20.5, 20.5, 0, 1))
                    output.write(struct.pack('<II', 1, count * 5))
                    output.write(struct.pack('<hBh', 80, 0, 20) * count)
                log = root/'server.log'
                with log.open('w') as output:
                    fixture = subprocess.Popen(['escript', str(SCRIPTS/'combat_tcp_fixture.escript'), folder, layout, '1'],
                        env=db.env, stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT, text=True)
                try:
                    deadline = time.monotonic() + 30
                    ready = None
                    while time.monotonic() < deadline and fixture.poll() is None:
                        lines = [line[6:] for line in log.read_text().splitlines() if line.startswith('READY ')]
                        if lines: ready = json.loads(lines[-1]); break
                        time.sleep(.05)
                    self.assertIsNotNone(ready, log.read_text())
                    asyncio.run(encounter(ready['port'], ready['targets'][0]['target'], layout == 'boundary'))
                except BaseException:
                    Path('/tmp/yonder-combat-tcp-failure.log').write_text(log.read_text())
                    raise
                finally:
                    if fixture.poll() is None:
                        fixture.stdin.write('stop\n');fixture.stdin.flush()
                        fixture.wait(timeout=15)
                    fixture.stdin.close()
                    self.assertEqual(fixture.returncode, 0, log.read_text())

if __name__ == '__main__': unittest.main()
