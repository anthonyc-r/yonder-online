import asyncio
import struct
import math
import unittest
from types import SimpleNamespace
from unittest.mock import patch, AsyncMock
import collections
import subprocess
import sys
from pathlib import Path
from tcp_load import Client, Histogram, GeneratorMeasurements, MovementObservation, summarise_movement, frame, read_frame, PROTOCOL, run, monotonic, read_frame_before, roaming_heading

class HarnessTests(unittest.IsolatedAsyncioTestCase):
    async def test_expected_errors_cannot_hide_later_storage_failure(self):
        stats = {'counts': collections.Counter()}
        client = Client(1, SimpleNamespace(scenario='mixed'), stats)
        client.expected_close = True
        client.reader = None
        client.pose = (1., 2., 3., 0.)
        client.mutation_kind = 'gather'
        messages = ['This area is exhausted']*25 + ['Action could not be saved; please try again']*25
        frames = [(114, struct.pack('<H', len(m))+m.encode()) for m in messages]
        with patch('tcp_load.read_frame', new=AsyncMock(side_effect=frames+[asyncio.IncompleteReadError(b'', 1)])):
            await client.receive()
        self.assertEqual(20, len(stats['action_error_examples']))
        self.assertEqual(20, len(stats['unexpected_action_error_examples']))
        self.assertEqual('Action could not be saved; please try again', stats['unexpected_action_error_examples'][0]['message'])
        self.assertEqual(client.pose, stats['unexpected_action_error_examples'][0]['pose'])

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

    async def test_login_deadline_allows_server_budget_but_never_resets(self):
        timeouts = []
        async def wait(awaitable, seconds):
            timeouts.append(seconds)
            return await awaitable
        with patch("tcp_load.monotonic", side_effect=[6, 9, 10]), \
                patch("tcp_load.read_frame", new=AsyncMock(return_value=(101, b"login"))), \
                patch("tcp_load.asyncio.wait_for", side_effect=wait):
            self.assertEqual((101, b"login"), await read_frame_before(None, 10))
            await read_frame_before(None, 10)
            with self.assertRaises(asyncio.TimeoutError):
                await read_frame_before(None, 10)
        self.assertEqual([4, 1], timeouts)

    def test_roaming_reflects_world_edges_without_reversing_interior_travel(self):
        heading = .7
        self.assertEqual(heading, roaming_heading(heading, (100, 100), (512, 512)))
        self.assertLess(math.sin(roaming_heading(heading, (511, 100), (512, 512))), 0)
        self.assertLess(math.cos(roaming_heading(heading, (100, 511), (512, 512))), 0)
        self.assertGreater(math.sin(roaming_heading(-heading, (.1, 5), (1, 32))), 0)

    async def test_long_mixed_work_unloads_through_ordinary_context_action(self):
        client = Client(1, SimpleNamespace(scenario='mixed'), {'counts': collections.Counter()})
        client.inventory = {7: 5, 8: 0}
        client.inventory_weights = {7: 13000, 8: 300}
        client.mutate = AsyncMock()
        self.assertEqual(0, await client.mixed_work(100))
        client.mutate.assert_awaited_once_with(12, struct.pack('<HBHHBQ',2,6,0,0,0,7), 'unload', 7)
        self.assertEqual(0, client.dropped_item)
        self.assertEqual({7: 5, 8: 0}, client.inventory)  # Only a server update removes it.

    async def test_soak_consumes_only_real_inventory_food_when_needed(self):
        client=Client(1,SimpleNamespace(scenario='mixed',consume_forage=True),{'counts':collections.Counter()})
        client.inventory={7:12,8:0}
        client.inventory_weights={7:100,8:300}
        client.travel_until=200
        client.mutate=AsyncMock()
        client.accept_economy(126,struct.pack('<fff',80,35,10))
        self.assertEqual(0,await client.mixed_work(100))
        client.mutate.assert_awaited_once_with(12,struct.pack('<HBHHBQ',10,6,0,0,0,7),'consume',7)
        self.assertEqual({7:100,8:300},client.inventory_weights)
        self.assertEqual(35,client.hunger)  # Only authoritative condition changes it.
        client.mutate.reset_mock()
        client.accept_economy(126,struct.pack('<fff',80,0,0))
        self.assertEqual(1,await client.mixed_work(101))
        client.mutate.assert_not_awaited()
        client.accept_economy(126,struct.pack('<fff',80,0,30))
        await client.mixed_work(102)
        client.mutate.assert_awaited_once()
        client.mutate.reset_mock()
        client.inventory={8:0}
        self.assertEqual(1,await client.mixed_work(103))
        client.mutate.assert_not_awaited()  # No fixture replenishment.
        client.inventory={7:12}
        client.args.consume_forage=False
        self.assertEqual(1,await client.mixed_work(104))
        client.mutate.assert_not_awaited()

    def test_soak_rejects_invalid_condition(self):
        client=Client(1,SimpleNamespace(scenario='mixed'),{'counts':collections.Counter()})
        for hunger,thirst in [(float('nan'),0),(0,float('inf')),(101,0),(0,-1)]:
            with self.assertRaises(ValueError):
                client.accept_economy(126,struct.pack('<fff',80,hunger,thirst))

    async def test_terrain_work_activates_and_retains_its_tool(self):
        client=Client(1,SimpleNamespace(scenario='mixed',terrain_work=True),{'counts':collections.Counter()})
        client.inventory={7:11,8:0}
        client.inventory_weights={7:1500,8:300}
        client.pose=(10.,10.,4.,0.)
        client.mutate=AsyncMock()
        await client.mixed_work(100)
        client.mutate.assert_awaited_once_with(9,b'\0','activate_shovel',7)
        client.mutate.reset_mock()
        client.selected_item=7
        await client.mixed_work(100)
        client.mutate.assert_awaited_once_with(12,struct.pack('<HBHHBQ',9,1,10,10,0,0),'terrain_dig')
        self.assertEqual(130,client.next_dig)
        client.inventory[9]=1
        client.inventory_weights.update({7:25000,9:20000})
        client.mutate.reset_mock()
        await client.mixed_work(110)
        client.mutate.assert_awaited_once_with(12,struct.pack('<HBHHBQ',2,6,0,0,0,9),'unload',9)

    async def test_digging_switches_to_an_intact_finite_replacement(self):
        client=Client(1,SimpleNamespace(scenario='mixed',terrain_work=True),{'counts':collections.Counter()})
        client.inventory={7:11,8:11}
        client.inventory_damage={7:100,8:2}
        client.pose=(10.,10.,4.,0.)
        client.selected_item=7
        client.mutate=AsyncMock()
        await client.mixed_work(100)
        client.mutate.assert_awaited_once_with(9,b'\1','activate_shovel',8)
        client.inventory_damage[8]=100
        client.mutate.reset_mock()
        with self.assertRaisesRegex(ValueError,'finite shovels'):
            await client.mixed_work(101)
        client.mutate.assert_not_awaited()

    def test_terrain_rejection_does_not_exempt_storage_errors(self):
        stats={'counts':collections.Counter()}
        client=Client(1,SimpleNamespace(scenario='mixed',terrain_work=True),stats)
        client.rejected_action='terrain_dig'
        client.count_expected_rejection('You cannot dig rock')
        self.assertEqual(1,stats['counts']['mixed_expected_terrain'])
        client.rejected_error_counted=False
        client.count_expected_rejection('Action could not be saved; please try again')
        self.assertEqual(1,stats['counts']['mixed_storage_rejections'])
        client.rejected_action='gather'
        client.rejected_error_counted=False
        client.count_expected_rejection('You cannot dig rock')
        self.assertEqual(1,stats['counts']['mixed_unexpected_rejections'])
        client.rejected_error_counted=False
        client.count_expected_rejection('A building protects this ground')
        self.assertEqual(2,stats['counts']['mixed_expected_terrain'])
        self.assertFalse(Client.terrain_rejection('gather','The soil is busy; please try again'))
        self.assertFalse(Client.terrain_rejection('gather','Action could not be saved; please try again'))
        self.assertFalse(Client.terrain_rejection('craft','A building protects this ground'))

    async def test_quarry_uses_nearest_exposed_corner_and_finite_tools(self):
        client=Client(1,SimpleNamespace(scenario='mixed',quarry_work=True),{'counts':collections.Counter()})
        client.pose=(4.75,10.2,4.,0.)
        client.inventory={7:64,8:64}
        client.inventory_damage={7:100,8:0}
        client.mutate=AsyncMock()
        await client.mixed_work(100)
        client.mutate.assert_awaited_once_with(9,b'\1','activate_pickaxe',8)
        client.selected_item=8
        client.mutate.reset_mock()
        await client.mixed_work(100)
        client.mutate.assert_awaited_once_with(12,struct.pack('<HBHHBQ',717,1,4,10,0,0),'quarry')
        self.assertEqual(160,client.next_quarry)
        client.inventory[9]=1
        client.inventory_weights={7:2500,8:2500,9:20000}
        client.mutate.reset_mock()
        await client.mixed_work(110)
        client.mutate.assert_awaited_once_with(12,struct.pack('<HBHHBQ',2,6,0,0,0,9),'unload',9)
        client.inventory={7:64};client.inventory_weights={7:2500}
        client.pose=(5.75,10.2,4.,0.)
        with self.assertRaisesRegex(ValueError,'finite pickaxes'):
            await client.mixed_work(200)

    def test_quarry_tool_damage_comes_from_inventory_packets(self):
        client=Client(1,SimpleNamespace(scenario='mixed'),{'counts':collections.Counter()})
        packet=struct.pack('<BH',0,2)+struct.pack('<QHBHBI',17,64,0,5000,99,2500)+struct.pack('<QHBHBI',18,64,0,5000,100,2500)
        client.accept_economy(111,packet)
        self.assertEqual({17:99,18:100},client.inventory_damage)
        self.assertEqual(17,client.selected_item)

    def test_quarry_expected_ground_errors_do_not_exempt_storage_failures(self):
        self.assertTrue(Client.terrain_rejection('quarry','Remove the soil above the rock first'))
        self.assertTrue(Client.terrain_rejection('quarry','The selected quarry corner changed'))
        self.assertTrue(Client.terrain_rejection('quarry','You have reached water level'))
        for action in ('quarry','terrain_dig','gather'):
            self.assertFalse(Client.terrain_rejection(action,'Action could not be saved; please try again'))
        self.assertFalse(Client.terrain_rejection('gather','Remove the soil above the rock first'))

    async def test_pickup_retry_stays_by_the_dropped_item(self):
        client = Client(1, SimpleNamespace(scenario='mixed'), {'counts': collections.Counter()})
        client.dropped_item, client.retry_after, client.travel_until = 77, 101, 105
        client.mutate = AsyncMock()
        self.assertEqual(0, await client.mixed_work(100))
        client.mutate.assert_not_awaited()
        self.assertEqual(0, await client.mixed_work(102))
        client.mutate.assert_awaited_once_with(12, struct.pack('<HBHHBQ',5,4,0,0,0,77), 'pickup', 77)

    def test_mixed_activity_counts_successes_in_the_measured_completion_minute(self):
        stats = {'counts': collections.Counter(), 'action_accept_latency': Histogram(),
                 'measured_action_accept_latency': Histogram()}
        client = Client(1, SimpleNamespace(scenario='mixed', measure_start=100, measure_end=300), stats)
        client.mutation, client.mutation_kind = b'x'*16, 'craft'
        client.mutation_started, client.mutation_accepted = 101, False
        with patch('tcp_load.monotonic', return_value=165):
            client.accept_economy(134, struct.pack('<16sBQ', b'x'*16, 1, 10))
        self.assertEqual({1: {'craft': 1}}, stats['mixed_minute_counts'])
        self.assertEqual(1,stats['measured_action_by_kind']['craft'].count)
        client.accept_economy(134,struct.pack('<16sBQ',b'x'*16,1,10))
        self.assertEqual(1,stats['measured_action_by_kind']['craft'].count)

    async def test_login_timeout_retains_failed_result(self):
        args = SimpleNamespace(players=1, player_offset=0, scenario="movement", join_interval=0)
        with patch("tcp_load.Client.join", side_effect=asyncio.TimeoutError), patch("tcp_load.hardware", return_value={}):
            result = await run(args, {})
        self.assertFalse(result["passed"])
        self.assertEqual(result["errors"], [{"client": 1, "error": "TimeoutError", "phase": "scheduled",
                                           "join_frames": [], "login_received": False}])
        self.assertIn("generator_resources", result)

    def test_generator_cpu_excludes_partial_measurement_intervals(self):
        with patch("tcp_load.monotonic", return_value=8), patch("tcp_load.time.process_time", return_value=1):
            m = GeneratorMeasurements(SimpleNamespace(measure_start=10, measure_end=13))
        m.record(10.1, 2, 10)  # Straddles warm-up: not measured.
        m.record(11.1, 2.4, 11.05)
        m.record(12.1, 2.9, 12.1)
        m.record(13.1, 3.7, 13.1)  # Straddles the end: not measured.
        result = m.result()
        self.assertEqual(2, result["samples"])
        self.assertAlmostEqual(2, result["measured_seconds"])
        self.assertAlmostEqual(.9, result["measured_cpu_seconds"])
        self.assertAlmostEqual(45, result["measured_cpu_percent_of_core"])
        self.assertAlmostEqual(50, result["sample_cpu_percent_of_core_max"])
        self.assertAlmostEqual(50, result["event_loop_lag"]["max_ms"])
        self.assertAlmostEqual(2.7, result["total_cpu_seconds"])

    def test_generator_cpu_missing_window_is_not_zero_utilisation(self):
        m = GeneratorMeasurements(SimpleNamespace(measure_start=monotonic()+60))
        self.assertIsNone(m.result()["measured_cpu_percent_of_core"])
        self.assertEqual(0, m.result()["event_loop_lag"]["count"])

    async def test_current_distant_page_width(self):
        stats={"counts":collections.Counter(),"initial_stream":Histogram()}
        client=Client(1,SimpleNamespace(scenario="movement"),stats)
        client.reader=asyncio.StreamReader()
        client.expected_close=True; client.distant_seen=False; client.first_chunk_seen=False
        client.join_started=monotonic()
        page=struct.pack("<QHHHIH",1,16,1,1,0,1)+struct.pack("<iBB",800,0,0)
        client.reader.feed_data(frame(136,page));client.reader.feed_eof()
        await client.receive()
        self.assertTrue(client.distant_seen)
        self.assertEqual(stats["counts"]["decode_errors"],0)

    def test_measurement_window_uses_send_time_and_retains_all_samples(self):
        stats={"counts":collections.Counter(),"ack_latency":Histogram(),"measured_ack_latency":Histogram()}
        c=Client(1,SimpleNamespace(scenario="movement",measure_start=10,measure_end=20),stats)
        for seq,sent,received in [(1,9,11),(2,10,10.02),(3,19,21),(4,21,22)]:
            c.pending[seq]=sent
            with patch("tcp_load.monotonic",return_value=received):
                c.accept_ack(seq,(0,0,0,0))
        self.assertEqual(4,stats["ack_latency"].count)
        self.assertEqual(2,stats["measured_ack_latency"].count)
        self.assertEqual(2000,stats["measured_ack_latency"].maximum)

    def test_crossings_require_correlated_authoritative_poses_inside_measurement(self):
        stats={'counts':collections.Counter(),'ack_latency':Histogram(),'measured_ack_latency':Histogram()}
        client=Client(1,SimpleNamespace(scenario='travel',measure_start=10,measure_end=20),stats)
        # The transition into the first measured pose and the late final ACK
        # must not supply measured crossing evidence.
        for seq,received,x in [(1,9,31.),(2,10,32.),(3,11,64.),(4,12,256.),(5,21,512.)]:
            client.pending[seq]=received-.01
            with patch('tcp_load.monotonic',return_value=received):
                client.accept_ack(seq,(x,2.,0.,0.))
        # An unrelated update and an uncorrelated ACK cannot invent motion.
        client.pose=(1024.,2.,0.,0.)
        with patch('tcp_load.monotonic',return_value=13):
            client.accept_ack(100,(2048.,2.,0.,0.))
        measured=summarise_movement([client.measured_movement_observation])
        self.assertEqual(3,measured['ack_pose_samples'])
        self.assertEqual(2,measured['chunk_transitions'])
        self.assertEqual(1,measured['region_transitions'])
        self.assertEqual(224.,measured['observed_distance_tiles'])
        self.assertEqual([32.,2.,256.,2.],measured['position_bounds_tiles'])
        self.assertEqual(4,client.movement_observation.chunk_transitions)
        self.assertEqual(1,stats['counts']['unexpected_ack'])

    def test_movement_summary_retains_stationary_players_and_bounded_state(self):
        moving,stationary,absent=MovementObservation(),MovementObservation(),MovementObservation()
        for pose in [(31.,31.),(32.,32.),(31.,31.)]:
            moving.add(pose)
        stationary.add((100.,100.))
        result=summarise_movement([moving,stationary,absent])
        self.assertEqual(2,result['players_observed'])
        self.assertEqual(1,result['players_crossed_chunks'])
        self.assertEqual(2,result['chunk_transitions'])
        self.assertEqual(0,result['player_distance_min_tiles'])
        self.assertEqual([31.,31.,100.,100.],result['position_bounds_tiles'])
        for pose in [(float('nan'),0),(0,float('inf')),(-1,0)]:
            with self.assertRaises(ValueError):
                moving.add(pose)
        self.assertEqual(3,moving.samples)
        self.assertIsNone(summarise_movement([])['position_bounds_tiles'])

    def test_measurement_clock_is_shared_across_processes(self):
        before=monotonic()
        child=float(subprocess.check_output([sys.executable,"-c",
            "import sys;sys.path.insert(0,sys.argv[1]);from tcp_load import monotonic;print(monotonic())",
            str(Path(__file__).parent)],text=True))
        self.assertLessEqual(before,child)
        self.assertLessEqual(child,monotonic())

    async def test_shutdown_retains_delayed_ack_and_enforces_input_deadline(self):
        stats={"counts":collections.Counter(),"ack_latency":Histogram(),"measured_ack_latency":Histogram()}
        c=Client(1,SimpleNamespace(scenario="movement"),stats)
        c.pending[1]=monotonic()-.6
        async def deliver():
            await asyncio.sleep(.02)
            c.accept_ack(1,(0,0,0,0))
        await asyncio.gather(c.finish_inputs(),deliver())
        self.assertEqual(0,stats['counts']['unacknowledged_at_end'])
        self.assertGreater(stats['ack_latency'].maximum,600)
        c.pending[2]=monotonic()-5.1
        await c.finish_inputs()
        self.assertEqual(1,stats['counts']['unacknowledged_at_end'])

    def test_only_correlated_exhausted_gather_is_expected(self):
        for error_first, exhaustion in [(first, text) for first in (True, False)
                                        for text in ("This area is exhausted", "This habitat is recovering")]:
            stats = {'counts': collections.Counter(), 'action_accept_latency': Histogram(),
                     'measured_action_accept_latency': Histogram()}
            c = Client(1, SimpleNamespace(scenario='mixed'), stats)
            c.mutation = b'x'*16
            c.mutation_kind = 'gather'
            c.mutation_started = monotonic()
            c.mutation_accepted = False
            if error_first: c.note_action_error(exhaustion)
            c.accept_economy(134, struct.pack('<16sBQ', b'x'*16, 2, 10))
            if not error_first: c.note_action_error(exhaustion)
            c.note_action_error(exhaustion)
            self.assertEqual(1, stats['counts']['mixed_mutations_failed'])
            self.assertEqual(1, stats['counts']['mixed_expected_exhaustion'])
            c.rejected_error_counted = False
            for message in ['Command storage unavailable', 'Action could not be saved; please try again', None]:
                c.note_action_error(message)
            c.note_action_error(exhaustion)
            self.assertEqual(1, stats['counts']['mixed_expected_exhaustion'])
            c.rejected_action = 'craft'
            c.note_action_error(exhaustion)
            self.assertEqual(1, stats['counts']['mixed_expected_exhaustion'])

    def test_rejected_drop_does_not_attempt_pickup_of_uncommitted_item(self):
        stats = {'counts': collections.Counter(), 'action_accept_latency': Histogram(),
                 'measured_action_accept_latency': Histogram()}
        c = Client(1, SimpleNamespace(scenario='mixed'), stats)
        c.mutation = b'x'*16
        c.mutation_kind, c.mutation_target = 'drop', 99
        c.mutation_started, c.mutation_accepted = monotonic(), False
        c.dropped_item, c.inventory_cycled = 99, {99}
        c.note_action_error('Inventory changed; retry with current revision')
        c.accept_economy(134, struct.pack('<16sBQ', b'x'*16, 2, 10))
        self.assertEqual(1, stats['counts']['mixed_expected_revision'])
        self.assertEqual(0, c.dropped_item)
        self.assertNotIn(99, c.inventory_cycled)
        self.assertGreater(c.retry_after, monotonic())

    def test_storage_rejections_remain_failures_and_interruptions_are_distinct(self):
        for status, message in [(2, 'Item storage busy; please try again'), (3, None)]:
            stats = {'counts': collections.Counter(), 'action_accept_latency': Histogram(),
                     'measured_action_accept_latency': Histogram()}
            c = Client(1, SimpleNamespace(scenario='mixed'), stats)
            c.mutation, c.mutation_kind, c.mutation_target = b'x'*16, 'pickup', 7
            c.mutation_started, c.mutation_accepted = monotonic(), False
            c.note_action_error(message)
            c.accept_economy(134, struct.pack('<16sBQ', b'x'*16, status, 10))
            self.assertEqual(1, stats['counts']['mixed_mutations_failed'])
            self.assertEqual(int(status == 2), stats['counts']['mixed_storage_rejections'])
            self.assertEqual(int(status == 3), stats['counts']['mixed_interruptions'])
            self.assertEqual(0, stats['counts']['mixed_expected_exhaustion'])
            self.assertEqual(0, stats['counts']['mixed_expected_revision'])

    def test_unexpected_pickup_rejection_is_counted_for_fail_fast_in_either_packet_order(self):
        for error_first in (True, False):
            stats = {'counts': collections.Counter(), 'action_accept_latency': Histogram(),
                     'measured_action_accept_latency': Histogram()}
            c = Client(1, SimpleNamespace(scenario='mixed'), stats)
            c.mutation, c.mutation_kind, c.mutation_target = b'x'*16, 'pickup', 7
            c.mutation_started, c.mutation_accepted = monotonic(), False
            error = 'Too far away or on another floor'
            if error_first: c.note_action_error(error)
            c.accept_economy(134, struct.pack('<16sBQ', b'x'*16, 2, 10))
            if not error_first: c.note_action_error(error)
            c.note_action_error(error)
            self.assertEqual(1, stats['counts']['mixed_unexpected_rejections'])
            self.assertEqual(1, stats['counts']['mixed_mutations_failed'])
            self.assertEqual(0, stats['counts']['mixed_storage_rejections'])

    def test_histogram(self):
        h = Histogram()
        for ms in range(1,101):
            h.add(ms/1000)
        self.assertEqual(95,h.result()["p95_ms"])
        self.assertEqual(99,h.result()["p99_ms"])

if __name__ == "__main__":
    unittest.main()
