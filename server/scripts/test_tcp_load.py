import asyncio
import struct
import unittest
from tcp_load import Histogram, frame, read_frame, PROTOCOL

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

    def test_histogram(self):
        h = Histogram()
        for ms in range(1,101):
            h.add(ms/1000)
        self.assertEqual(95,h.result()["p95_ms"])
        self.assertEqual(99,h.result()["p99_ms"])

if __name__ == "__main__":
    unittest.main()
