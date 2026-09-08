import asyncio
import struct
import unittest
from types import SimpleNamespace
from unittest.mock import patch
from tcp_load import Histogram, frame, read_frame, PROTOCOL, run

class HarnessTests(unittest.IsolatedAsyncioTestCase):
    async def test_fragmented_and_batched_frames(self):
        reader = asyncio.StreamReader()
        data = frame(131,struct.pack("<Q",123))+frame(100,struct.pack("<H",PROTOCOL))
        async def feed():
            for b in data:
                reader.feed_data(bytes([b]))
                await asyncio.sleep(0)
        task = asyncio.create_task(feed())
        self.assertEqual((131,struct.pack("<Q",123)),await read_frame(reader))
        self.assertEqual((100,struct.pack("<H",PROTOCOL)),await read_frame(reader))
        await task

    async def test_defensive_frame_ceiling(self):
        for size in [0,1,1048577]:
            reader = asyncio.StreamReader()
            reader.feed_data(struct.pack("<I",size))
            with self.assertRaises(ValueError):
                await read_frame(reader)

    async def test_login_timeout_retains_failed_result(self):
        args = SimpleNamespace(players=1, player_offset=0, scenario="movement", join_interval=0)
        with patch("tcp_load.Client.join", side_effect=asyncio.TimeoutError), patch("tcp_load.hardware", return_value={}):
            result = await run(args, {})
        self.assertFalse(result["passed"])
        self.assertEqual(result["errors"], [{"client": 1, "error": "TimeoutError"}])

    def test_histogram(self):
        h = Histogram()
        for ms in range(1,101):
            h.add(ms/1000)
        self.assertEqual(95,h.result()["p95_ms"])
        self.assertEqual(99,h.result()["p99_ms"])

if __name__ == "__main__":
    unittest.main()
