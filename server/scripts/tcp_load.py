#!/usr/bin/env python3
"""Deterministic real-TCP workload generator. No third-party Python packages.

Use --local-fixture for an isolated temporary world, or explicitly identify a
test server with --host. Acceptance uses an explicit local or target-host profile.
"""
import argparse
import asyncio
import collections
import contextlib
import json
import math
import os
from pathlib import Path
import platform
import random
import socket
import struct
import subprocess
import tempfile
import time
import uuid

from isolated_pg import IsolatedPostgres

PROTOCOL = 70
MAX_FRAME = 1048576

# Python 3.9 on macOS offsets time.monotonic() independently per process.
# CLOCK_MONOTONIC has a shared host origin, so all generator workers can use
# the same measurement window without wall-clock adjustments changing RTTs.
monotonic = (lambda: time.clock_gettime(time.CLOCK_MONOTONIC)) if hasattr(time,"CLOCK_MONOTONIC") else time.monotonic

def combat_role(index, share, hotspot=0):
    return index <= hotspot or math.floor((index-hotspot)*share) > math.floor((index-hotspot-1)*share)

def hardware():
    result = {"platform":platform.platform(),"logical_cpus":os.cpu_count(),"hostname":platform.node()}
    if platform.system() == "Linux":
        lines = Path("/proc/cpuinfo").read_text().splitlines()
        result["cpu"] = next((s.split(":",1)[1].strip() for s in lines if s.startswith("model name")),"unknown")
        result["ram_bytes"] = os.sysconf("SC_PAGE_SIZE")*os.sysconf("SC_PHYS_PAGES")
    elif platform.system() == "Darwin":
        values = subprocess.check_output(["sysctl","-n","machdep.cpu.brand_string","hw.memsize"],text=True).splitlines()
        result.update(cpu=values[0],ram_bytes=int(values[1]))
    return result

def summarise_server(path):
    first = last = None
    samples = 0
    max_queue = max_session_queue = max_memory = 0
    with Path(path).open() as stream:
        for line in stream:
            sample = json.loads(line)
            first = first or sample
            last = sample
            samples += 1
            max_queue = max(max_queue,sample["world"].get("queue",0))
            max_session_queue = max(max_session_queue,max((s.get("queue",0) for s in sample["session_sample"]),default=0))
            max_memory = max(max_memory,sample["vm_memory"]["total"])
    if not last:
        return {"samples":0,"passed":False}
    elapsed = max(1,(last["timestamp_ms"]-first["timestamp_ms"])/1000)
    return {"samples":samples,"world_queue_max":max_queue,"session_queue_sample_max":max_session_queue,
        "vm_memory_max_bytes":max_memory,"rss_last_bytes":last["rss_bytes"],
        "vm_memory_change_bytes_per_s":(last["vm_memory"]["total"]-first["vm_memory"]["total"])/elapsed,
        "world_queue_change_per_s":(last["world"].get("queue",0)-first["world"].get("queue",0))/elapsed,
        "counters":last["counters"],"scheduler_wall_time_last":last["scheduler_wall_time"],
        "passed":max_queue<1000 and max_session_queue<1000 and
            last["world"].get("queue",0)<=max(32,first["world"].get("queue",0)*1.2)}

def frame(kind, payload=b""):
    if 4 <= kind <= 9 or (kind == 12 and payload and payload[0] > 1):
        import uuid
        payload = uuid.uuid4().bytes + struct.pack("<QH", 0, kind) + payload
        kind = 14
    return struct.pack("<IH", len(payload)+2, kind)+payload

def string(value):
    data = value.encode()
    return struct.pack("<H",len(data))+data

def roaming_heading(yaw, pose, world_size):
    x, y = pose[:2]
    width, height = world_size
    margin_x, margin_y = min(4, width/4), min(4, height/4)
    if (x < margin_x and math.sin(yaw) < 0) or (x > width-margin_x and math.sin(yaw) > 0):
        yaw = -yaw
    if (y < margin_y and math.cos(yaw) < 0) or (y > height-margin_y and math.cos(yaw) > 0):
        yaw = math.pi-yaw
    return yaw % math.tau


async def read_frame_before(reader, deadline):
    remaining = deadline - monotonic()
    if remaining <= 0:
        raise asyncio.TimeoutError
    return await asyncio.wait_for(read_frame(reader), remaining)


async def read_frame(reader):
    size, = struct.unpack("<I", await reader.readexactly(4))
    if size < 2 or size > MAX_FRAME:
        raise ValueError(f"invalid frame size {size}")
    data = await reader.readexactly(size)
    return struct.unpack_from("<H",data)[0], data[2:]

class Histogram:
    """0.1 ms buckets, capped at 60 s. Memory is bounded for long soaks."""
    def __init__(self):
        self.buckets = collections.Counter()
        self.count = 0
        self.total = 0
        self.maximum = 0

    def add(self, seconds):
        ms = seconds*1000
        self.buckets[min(600000, math.ceil(ms*10))] += 1
        self.count += 1
        self.total += ms
        self.maximum = max(self.maximum, ms)

    def result(self):
        result = {"count":self.count,"max_ms":self.maximum}
        for q in [50,95,99]:
            threshold = math.ceil(self.count*q/100)
            count = 0
            result[f"p{q}_ms"] = None
            for bucket, n in sorted(self.buckets.items()):
                count += n
                if count >= threshold:
                    result[f"p{q}_ms"] = bucket/10
                    break
        return result

class GeneratorMeasurements:
    """Bounded process CPU and event-loop lag evidence, independent of RTTs.

    Include only sampling intervals wholly inside the measured input window;
    never prorate startup CPU into the full-population measurement.
    """
    def __init__(self, args):
        self.start = getattr(args, "measure_start", 0)
        self.end = getattr(args, "measure_end", None)
        self.previous = (monotonic(), time.process_time())
        self.first = self.previous
        self.seconds = self.cpu = self.peak = 0.0
        self.samples = 0
        self.lag = Histogram()

    def record(self, now, cpu, scheduled=None):
        before, previous_cpu = self.previous
        self.previous = (now, cpu)
        if before >= self.start and (self.end is None or now <= self.end) and now > before:
            elapsed, used = now-before, max(0, cpu-previous_cpu)
            self.seconds += elapsed
            self.cpu += used
            self.peak = max(self.peak, used/elapsed*100)
            self.samples += 1
            if scheduled is not None:
                self.lag.add(max(0, now-scheduled))

    async def sample(self, stop):
        while not stop.is_set():
            scheduled = monotonic()+1
            try:
                await asyncio.wait_for(stop.wait(), 1)
            except asyncio.TimeoutError:
                self.record(monotonic(), time.process_time(), scheduled)
        self.record(monotonic(), time.process_time())

    def result(self):
        return {"measured_seconds": self.seconds, "measured_cpu_seconds": self.cpu,
                "measured_cpu_percent_of_core": self.cpu/self.seconds*100 if self.seconds else None,
                "sample_cpu_percent_of_core_max": self.peak if self.samples else None,
                "samples": self.samples, "event_loop_lag": self.lag.result(),
                "total_cpu_seconds": self.previous[1]-self.first[1],
                "limits": "Process CPU only; one-second samples exclude intervals crossing measurement boundaries. Event-loop lag includes host scheduling contention."}

class MovementObservation:
    """Bounded evidence from correlated authoritative ACKs, without pose history."""
    def __init__(self):
        self.samples = self.chunk_transitions = self.region_transitions = 0
        self.distance_tiles = 0.0
        self.previous = self.bounds = None

    def add(self, pose):
        x, y = pose[:2]
        if not all(math.isfinite(value) and value >= 0 for value in (x, y)):
            raise ValueError('invalid authoritative movement position')
        if self.previous is not None:
            px, py = self.previous
            self.distance_tiles += math.hypot(x-px, y-py)
            self.chunk_transitions += (math.floor(x/32), math.floor(y/32)) != (math.floor(px/32), math.floor(py/32))
            self.region_transitions += (math.floor(x/256), math.floor(y/256)) != (math.floor(px/256), math.floor(py/256))
            self.bounds = [min(self.bounds[0], x), min(self.bounds[1], y),
                           max(self.bounds[2], x), max(self.bounds[3], y)]
        else:
            self.bounds = [x, y, x, y]
        self.samples += 1
        self.previous = (x, y)


def summarise_movement(observations):
    observed = [o for o in observations if o.samples]
    bounds = ([min(o.bounds[0] for o in observed), min(o.bounds[1] for o in observed),
               max(o.bounds[2] for o in observed), max(o.bounds[3] for o in observed)] if observed else None)
    return {'players_observed': len(observed),
            'players_crossed_chunks': sum(o.chunk_transitions > 0 for o in observed),
            'players_crossed_regions': sum(o.region_transitions > 0 for o in observed),
            'ack_pose_samples': sum(o.samples for o in observed),
            'chunk_transitions': sum(o.chunk_transitions for o in observed),
            'region_transitions': sum(o.region_transitions for o in observed),
            'observed_distance_tiles': sum(o.distance_tiles for o in observed),
            'player_distance_min_tiles': min((o.distance_tiles for o in observed), default=None),
            'player_distance_max_tiles': max((o.distance_tiles for o in observed), default=None),
            'position_bounds_tiles': bounds}


class Client:
    def __init__(self, index, args, stats):
        self.index, self.args, self.stats = index, args, stats
        self.pending = collections.OrderedDict()
        self.probes = {}
        self.combat_sequence = 0
        self.combat_target = 0
        self.combat_armed = False
        self.combat_animals = {}
        self.combat_started = set()
        self.fighter = args.scenario == "combat" and combat_role(index,getattr(args,"combat_share",1.0),getattr(args,"hotspot_players",0))
        self.mixed = args.scenario == "mixed" or (args.scenario == "combat" and not self.fighter)
        self.inventory = {}
        self.inventory_weights = {}
        self.inventory_damage = {}
        self.selected_item = None
        self.next_dig = 0
        self.next_quarry = 0
        self.hunger = self.thirst = 0.0
        self.world_size = (512, 512)
        self.revision = 0
        self.mutation = None
        self.mutation_kind = None
        self.mutation_target = 0
        self.retry_after = 0
        self.mutation_error = None
        self.rejected_action = None
        self.rejected_error_counted = False
        self.work_until = 0
        self.travel_until = 0
        self.forage_tiles = {}
        self.dropped_item = 0
        self.inventory_cycled = set()
        self.ecology = {}
        self.ecology_recovering = set()
        self.sequence = 0
        self.pose = None
        self.previous_pose = None
        self.movement_observation = MovementObservation()
        self.measured_movement_observation = MovementObservation()
        self.last_ack = 0
        self.expected_close = False
        self.writer = None
        self.phase = "scheduled"
        self.join_frames = collections.deque(maxlen=32)
        self.slow = args.scenario == "slow-readers" and index % 5 == 0

    async def send(self, kind, payload=b""):
        data = frame(kind,payload)
        self.writer.write(data)
        await asyncio.wait_for(self.writer.drain(), 5)
        self.stats["counts"]["bytes_sent"] += len(data)

    async def join(self):
        started = self.join_started = monotonic()
        self.phase = "connect"
        self.first_chunk_seen = False
        self.distant_seen = False
        if self.slow:
            # Negotiate a small receive window before the TCP handshake. Setting
            # SO_RCVBUF after login leaves a previously advertised large window.
            sock = socket.socket(socket.AF_INET,socket.SOCK_STREAM)
            sock.setblocking(False)
            sock.setsockopt(socket.SOL_SOCKET,socket.SO_RCVBUF,8192)
            try:
                await asyncio.wait_for(asyncio.get_running_loop().sock_connect(sock,(self.args.host,self.args.port)),5)
                self.reader,self.writer = await asyncio.open_connection(sock=sock,limit=65536)
            except BaseException:
                sock.close()
                raise
        else:
            self.reader,self.writer = await asyncio.wait_for(asyncio.open_connection(self.args.host,self.args.port,limit=65536),5)
        # Match the server's existing absolute ten-second login deadline.
        # A five-second per-frame timeout incorrectly rejects admitted joins;
        # resetting that timeout after every frame can also hide a stuck login.
        login_deadline = monotonic() + 10
        self.writer.transport.set_write_buffer_limits(high=131072,low=32768)
        self.phase = "handshake"
        await self.send(1,struct.pack("<H",PROTOCOL))
        kind,data = await asyncio.wait_for(read_frame(self.reader),5)
        if kind != 100 or struct.unpack("<H",data)[0] != PROTOCOL:
            raise ValueError("handshake rejected")
        self.phase = "login"
        await self.send(2,string(f"load_{self.index}")+string("load-test-only"))
        while True:
            kind,data = await read_frame_before(self.reader, login_deadline)
            self.join_frames.append(kind)
            self.stats["counts"]["bytes_received"] += len(data)+6
            if kind == 101:
                self.id,*pose = struct.unpack("<Qffff",data)
                self.pose = tuple(pose)
            self.accept_economy(kind,data)
            if kind in (102,114):
                raise ValueError(f"join rejected {data!r}")
            if kind == 126 and self.pose is not None:
                break
        self.stats["joins"].add(monotonic()-started)
        self.stats["counts"]["joined"] += 1
        if self.slow:
            self.writer.get_extra_info("socket").setsockopt(socket.SOL_SOCKET,socket.SO_RCVBUF,8192)
            self.writer.transport.pause_reading()

    def accept_economy(self, kind, data):
        if kind == 103:
            self.world_size = struct.unpack_from("<HH", data)
        elif kind == 133:
            self.revision, = struct.unpack('<Q',data)
        elif kind == 126:
            _, self.hunger, self.thirst = struct.unpack_from('<fff',data)
            if not all(math.isfinite(v) and 0 <= v <= 100 for v in (self.hunger,self.thirst)):
                raise ValueError('invalid hunger/thirst condition')
        elif kind == 111:
            count, = struct.unpack_from('<H',data,1)
            self.inventory = {struct.unpack_from('<Q',data,3+i*18)[0]:struct.unpack_from('<H',data,11+i*18)[0] for i in range(count)}
            self.inventory_weights = {struct.unpack_from("<Q", data, 3+i*18)[0]:
                struct.unpack_from("<I", data, 17+i*18)[0] for i in range(count)}
            self.inventory_damage = {struct.unpack_from('<Q',data,3+i*18)[0]:data[16+i*18] for i in range(count)}
            self.selected_item = list(self.inventory)[data[0]] if data[0] < count else None
        elif kind == 134:
            command,status,revision=struct.unpack('<16sBQ',data)
            self.revision=max(self.revision,revision)
            if command == self.mutation and not self.mutation_accepted:
                self.mutation_accepted=True
                received=monotonic()
                self.stats['action_accept_latency'].add(received-self.mutation_started)
                if getattr(self.args,'measure_start',0)<=self.mutation_started<=(getattr(self.args,'measure_end',None) or float('inf')):
                    self.stats['measured_action_accept_latency'].add(received-self.mutation_started)
                    label=self.mutation_kind if self.mutation_kind in (
                        'craft','gather','drop','pickup','unload','activate_shovel','terrain_dig','activate_pickaxe','quarry','consume') else 'other'
                    self.stats.setdefault('measured_action_by_kind',{}).setdefault(label,Histogram()).add(received-self.mutation_started)
            if command == self.mutation and status != 0:
                if status == 1:
                    self.stats['counts'][f'mixed_{self.mutation_kind}_completed'] += 1
                    at = monotonic()
                    start, end = getattr(self.args, 'measure_start', 0), getattr(self.args, 'measure_end', None)
                    if start and end is not None and start <= self.mutation_started <= at <= end:
                        minute = int((at-start)//60)
                        bins = self.stats.setdefault('mixed_minute_counts', {})
                        bins.setdefault(minute, collections.Counter())[self.mutation_kind] += 1
                else:
                    self.stats['counts']['mixed_mutations_failed'] += 1
                    if status == 3:
                        self.stats['counts']['mixed_interruptions'] += 1
                    self.rejected_action = self.mutation_kind if status == 2 else None
                    self.rejected_error_counted = False
                    self.count_expected_rejection(self.mutation_error)
                    self.retry_after = monotonic()+1
                    if self.mutation_kind == 'drop':
                        self.dropped_item = 0
                        self.inventory_cycled.discard(self.mutation_target)
                    elif self.mutation_kind == 'pickup':
                        self.dropped_item = self.mutation_target
                self.mutation=None
                self.work_until=0
        elif kind == 119:
            _,duration=struct.unpack_from('<HI',data)
            self.work_until=monotonic()+duration/1000+5

    async def mutate(self, kind, payload, name, target=0):
        self.mutation=uuid.uuid4().bytes
        self.mutation_kind=name
        self.mutation_target=target
        self.mutation_error=None
        self.rejected_action=None
        self.rejected_error_counted=False
        self.mutation_started=monotonic()
        self.mutation_accepted=False
        await self.send(14,self.mutation+struct.pack('<QH',self.revision,kind)+payload)
        self.stats['counts'][f'mixed_{name}_offered']+=1

    def count_expected_rejection(self, message):
        # Exhausted forage and a rejected stale client revision are ordinary
        # shared-world outcomes, not failed persistence operations. Require both its failed command result and
        # exact gameplay response. Never exempt storage/timeout/unknown errors.
        if self.rejected_action is not None and message is not None and not self.rejected_error_counted:
            self.rejected_error_counted = True
            if self.rejected_action == "gather" and message in ("This area is exhausted", "This habitat is recovering"):
                self.stats['counts']['mixed_expected_exhaustion'] += 1
            elif self.terrain_rejection(self.rejected_action,message):
                self.stats['counts']['mixed_expected_terrain'] += 1
            elif message == 'Inventory changed; retry with current revision':
                self.stats['counts']['mixed_expected_revision'] += 1
            elif message in ('Command storage busy; please retry',
                             'Command storage unavailable',
                             'Item storage busy; please try again',
                             'Action could not be saved; please try again',
                             'Transfer could not be saved; please try again'):
                # Still a failed run, unlike exhausted forage. Separate the
                # category so paired evidence can report pre-existing failures.
                self.stats['counts']['mixed_storage_rejections'] += 1
            else:
                self.stats['counts']['mixed_unexpected_rejections'] += 1

    @staticmethod
    def terrain_rejection(action,message):
        return ((action=='gather' and message=='A building protects this ground') or
                (action=='terrain_dig' and message=='You cannot dig rock') or
                (action=='quarry' and message in ('Remove the soil above the rock first',
                    'You have reached water level','The selected quarry corner changed')))

    def note_action_error(self, message):
        if self.mutation is not None:
            self.mutation_error = message
        else:
            self.count_expected_rejection(message)

    async def mixed_work(self, now):
        if self.mutation:
            if now-self.mutation_started>45:
                raise TimeoutError('mixed gameplay mutation did not settle')
            return 0
        if now<self.retry_after: return 0
        if getattr(self.args,'consume_forage',False) and max(self.hunger,self.thirst)>=20:
            food=next((i for i,t in self.inventory.items() if t==12),None)
            if food is not None:
                await self.mutate(12,struct.pack('<HBHHBQ',10,6,0,0,0,food),'consume',food)
                return 0
        if self.dropped_item:
            await self.mutate(12,struct.pack('<HBHHBQ',5,4,0,0,0,self.dropped_item),'pickup',self.dropped_item)
            self.dropped_item=0
            self.travel_until=now+5
            return 0
        if now<self.travel_until: return 1
        # Use ordinary drops to keep long-running actors mobile. No fixture
        # deletes, free replenishment or inventory/carry-limit overrides.
        if sum(self.inventory_weights.values()) > 12000 or len(self.inventory) >= 48:
            protected = {0}
            if getattr(self.args,'terrain_work',False): protected.add(11)
            if getattr(self.args,'quarry_work',False): protected.add(64)
            surplus = [i for i,t in self.inventory.items() if t not in protected]
            if surplus:
                item = max(surplus, key=lambda i: self.inventory_weights.get(i, 0))
                await self.mutate(12, struct.pack('<HBHHBQ',2,6,0,0,0,item), 'unload', item)
                self.travel_until = now+2
                return 0
        wall=next((i for i,t in self.inventory.items() if t==5 and i not in self.inventory_cycled),None)
        if wall:
            await self.mutate(12,struct.pack('<HBHHBQ',2,6,0,0,0,wall),'drop',wall)
            self.dropped_item=wall
            # Inventory capacity bounds this set; discard identities no longer held.
            self.inventory_cycled.intersection_update(self.inventory)
            self.inventory_cycled.add(wall)
            return 0
        if sum(t==0 for t in self.inventory.values())>=5:
            await self.mutate(5,b'','craft')
            return 0
        tile=(int(self.pose[0]),int(self.pose[1]))
        self.forage_tiles={p:until for p,until in self.forage_tiles.items() if until>now}
        # The disposable fixture has exposed rock on these corner columns.
        # Use the same nearest-corner selection as the real player action.
        corner_x=tile[0]+int(self.pose[0]-tile[0]>.5)
        exposed=getattr(self.args,'quarry_work',False) and 4<=corner_x%16<=7
        if exposed and 5<=corner_x%16<=6 and now>=self.next_quarry and tile not in self.forage_tiles:
            pick=next((i for i,t in self.inventory.items() if t==64 and self.inventory_damage.get(i,0)<100),None)
            if pick is None: raise ValueError('quarry workload exhausted its finite pickaxes')
            if self.selected_item!=pick:
                await self.mutate(9,struct.pack('<B',list(self.inventory).index(pick)),'activate_pickaxe',pick)
                return 0
            await self.mutate(12,struct.pack('<HBHHBQ',717,1,tile[0],tile[1],0,0),'quarry')
            self.next_quarry=now+60
            self.forage_tiles[tile]=now+1800
            self.travel_until=now+5
            return 0
        if exposed: return 1
        if (getattr(self.args,'terrain_work',False) and now>=self.next_dig
                and tile not in self.forage_tiles and len(self.forage_tiles)<2048):
            shovel=next((i for i,t in self.inventory.items() if t==11 and self.inventory_damage.get(i,0)<100),None)
            if shovel is None:
                raise ValueError('terrain workload exhausted its finite shovels')
            if self.selected_item!=shovel:
                await self.mutate(9,struct.pack('<B',list(self.inventory).index(shovel)),'activate_shovel',shovel)
                return 0
            await self.mutate(12,struct.pack('<HBHHBQ',9,1,tile[0],tile[1],0,0),'terrain_dig')
            self.next_dig=now+30
            self.forage_tiles[tile]=now+1800
            self.travel_until=now+5
            return 0
        if tile not in self.forage_tiles and len(self.forage_tiles)<2048:
            self.forage_tiles[tile]=now+1800
            await self.mutate(12,struct.pack('<HBHHBQ',4,1,tile[0],tile[1],0,0),'gather')
            self.travel_until=now+12
            return 0
        return 1

    def accept_ack(self, seq, pose):
        now = monotonic()
        if seq not in self.pending:
            self.stats["counts"]["unexpected_ack"] += 1
            return
        sent = self.pending[seq]
        self.stats["ack_latency"].add(now-sent)
        if getattr(self.args,"measure_start",0)<=sent<=(getattr(self.args,"measure_end",None) or float("inf")):
            self.stats["measured_ack_latency"].add(now-sent)
        self.stats["counts"]["acknowledged"] += 1
        self.movement_observation.add(pose)
        # Consecutive positions must both arrive inside the measured window.
        # The first measured ACK establishes a baseline, never a crossing.
        if getattr(self.args,"measure_start",0) <= now <= (getattr(self.args,"measure_end",None) or float("inf")):
            self.measured_movement_observation.add(pose)
        while self.pending:
            prior,_ = self.pending.popitem(last=False)
            if prior == seq:
                break
            self.stats["counts"]["coalesced_or_replaced"] += 1
        self.last_ack, self.pose = seq, pose

    async def accept_ecology(self, data):
        if len(data)<14: raise ValueError('short ecology packet')
        x,y,version,kind=struct.unpack_from('<HHBB',data)
        key=(x,y)
        if version!=1: raise ValueError('unknown ecology format')
        base,=struct.unpack_from('<Q',data,6)
        current,cells=self.ecology.get(key,(0,bytearray(1024)))
        if kind==0:
            extended=len(data)==1168 and data[1038:1040]==b'SP'
            if (len(data)!=1038 and not extended) or not base: raise ValueError('invalid ecology snapshot')
            values=data[14:1038]
            if any((v&31)>21 or (v>>5)&3>2 or (v&128 and (v&31) not in (1,4,10,13)) for v in values): raise ValueError('invalid surface')
            if base>=current:
                self.ecology[key]=(base,bytearray(values));self.ecology_recovering.discard(key)
            self.stats['counts']['ecology_snapshots']+=1
        elif kind==1:
            if len(data)<23: raise ValueError('short ecology delta')
            revision,count=struct.unpack_from('<QB',data,14)
            if count>64 or revision!=base+1 or len(data)!=23+count*3: raise ValueError('invalid ecology delta')
            entries=list(struct.iter_unpack('<HB',data[23:]))
            if len({i for i,_ in entries})!=count or any(i>=1024 or (v&31)>21 or (v>>5)&3>2 or (v&128 and (v&31) not in (1,4,10,13)) for i,v in entries):
                raise ValueError('invalid ecology entries')
            if revision>current:
                if base!=current:
                    if key not in self.ecology_recovering:
                        self.ecology_recovering.add(key);await self.send(24,struct.pack('<HH',x,y))
                        self.stats['counts']['ecology_recovery_requests']+=1
                else:
                    for i,v in entries: cells[i]=v
                    self.ecology[key]=(revision,cells)
            self.stats['counts']['ecology_deltas']+=1
        else: raise ValueError('unknown ecology packet')
        if len(self.ecology)>1024: raise ValueError('unbounded client ecology residency')
        self.stats['counts']['ecology_bytes']+=len(data)+6

    async def receive(self):
        try:
            while True:
                kind,data = await read_frame(self.reader)
                self.stats["counts"]["bytes_received"] += len(data)+6
                self.accept_economy(kind,data)
                if kind == 158:
                    await self.accept_ecology(data)
                elif kind == 118:
                    key=struct.unpack('<HH',data);self.ecology.pop(key,None);self.ecology_recovering.discard(key)
                elif kind == 130:
                    seq,*pose = struct.unpack("<Iffff",data)
                    self.accept_ack(seq,tuple(pose))
                elif kind == 131:
                    nonce, = struct.unpack("<Q",data)
                    sent = self.probes.pop(nonce,None)
                    if sent is not None:
                        received=monotonic()
                        self.stats["probe_latency"].add(received-sent)
                        if getattr(self.args,"measure_start",0)<=sent<=(getattr(self.args,"measure_end",None) or float("inf")):
                            self.stats["measured_probe_latency"].add(received-sent)
                        self.stats["counts"]["probes_acknowledged"] += 1
                elif kind == 106:
                    entity,*pose = struct.unpack("<Qffff",data)
                    if entity == self.id:
                        self.pose = tuple(pose)
                elif kind == 132:
                    count, = struct.unpack_from("<H",data)
                    if not 1 <= count <= 256 or len(data) != 2 + count * 24:
                        raise ValueError("invalid pose batch")
                    self.stats["counts"]["pose_batches_received"] += 1
                    self.stats["counts"]["poses_received"] += count
                    for entity,*pose in struct.iter_unpack("<Qffff",data[2:]):
                        if entity == self.id:
                            self.pose = tuple(pose)
                elif kind in (117,137) and not self.first_chunk_seen:
                    self.first_chunk_seen = True
                    self.stats["first_chunk"].add(monotonic()-self.join_started)
                elif kind == 136 and not self.distant_seen:
                    _,stride,sx,sy,offset,count = struct.unpack_from("<QHHHIH",data)
                    if not stride or count > 1024 or len(data) != 20+count*6:
                        raise ValueError("invalid distant page")
                    if offset+count == sx*sy:
                        self.distant_seen = True
                        self.stats["initial_stream"].add(monotonic()-self.join_started)
                elif kind == 121 and not self.distant_seen:
                    self.distant_seen = True
                    self.stats["initial_stream"].add(monotonic()-self.join_started)
                elif kind == 108 and self.fighter:
                    entity, = struct.unpack_from("<Q",data)
                    if entity >> 56 == 5:
                        tx,ty,ox,oy=struct.unpack_from("<HHff",data,18)
                        if len(self.combat_animals)<256 or entity in self.combat_animals:
                            self.combat_animals[entity]=(tx+ox,ty+oy)
                elif kind == 109 and self.fighter:
                    entity, = struct.unpack("<Q",data)
                    self.combat_animals.pop(entity,None)
                    if self.combat_target == entity: self.combat_target=0
                elif kind == 142 and self.fighter:
                    actor_kind,actor,life,seq,target,phase,stance,remaining,main,off=struct.unpack("<BQQIQBBIQQ",data)
                    if actor_kind == 1 and actor not in self.combat_animals and len(self.combat_animals)<256:
                        self.combat_animals[actor]=None
                    if actor_kind == 0 and actor == self.id:
                        self.combat_target=target
                        self.combat_armed=bool(main)
                        key=(life,seq)
                        if phase==2 and key not in self.combat_started:
                            self.stats["counts"]["combat_windups"] += 1
                            if len(self.combat_started)>64: self.combat_started.clear()
                            self.combat_started.add(key)
                elif kind == 143 and self.fighter:
                    actor,seq,target,damage,broken=struct.unpack("<QIQfB",data)
                    if actor==self.id:
                        self.stats["counts"]["combat_outcomes"] += 1
                        if damage>0: self.stats["counts"]["combat_hits"] += 1
                    if target==self.id: self.stats["counts"]["combat_incoming_hits"] += 1
                elif kind == 127 and self.fighter:
                    self.combat_target=0
                    self.combat_armed=False
                    self.stats["counts"]["combat_respawns"] += 1
                elif kind == 114:
                    self.stats["counts"]["action_errors"] += 1
                    size, = struct.unpack_from("<H", data)
                    message = data[2:2+min(size,512)].decode("utf-8", errors="replace")
                    self.note_action_error(message)
                    example = {"client": self.index, "action": self.mutation_kind,
                        "message": message, "pose": self.pose,
                        "during_measurement": getattr(self.args,"measure_start",0) <= monotonic()
                            <= (getattr(self.args,"measure_end",None) or float("inf"))}
                    examples = self.stats.setdefault("action_error_examples", [])
                    if len(examples) < 20:
                        examples.append(example)
                    # Expected exhaustion must not crowd out a later failure.
                    expected_ground=self.terrain_rejection(self.mutation_kind or self.rejected_action,message)
                    expected_exhaustion = (self.mutation_kind or self.rejected_action) == "gather" and message in ("This area is exhausted", "This habitat is recovering")
                    if not expected_exhaustion and message != "Inventory changed; retry with current revision" and not expected_ground:
                        critical = self.stats.setdefault("unexpected_action_error_examples", [])
                        if len(critical) < 20:
                            critical.append(example)
        except (ValueError, struct.error) as error:
            self.reader_error = str(error)
            self.stats["counts"]["decode_errors"] += 1
        except (asyncio.IncompleteReadError, ConnectionError):
            if not self.expected_close:
                self.stats["counts"]["unexpected_disconnects"] += 1

    async def move(self, yaw, fwd, strafe=0, repetitions=1):
        data = bytearray()
        for _ in range(repetitions):
            self.sequence = (self.sequence+1)&0xffffffff
            if not self.slow:
                self.pending[self.sequence] = monotonic()
            data.extend(frame(3,struct.pack("<Ifbbb",self.sequence,yaw,fwd,strafe,0)))
        self.stats["counts"]["offered"] += repetitions
        self.writer.write(data)
        await asyncio.wait_for(self.writer.drain(),5)
        self.stats["counts"]["bytes_sent"] += len(data)
        # 5 s of outstanding inputs is an explicit error, not unlimited retention.
        now = monotonic()
        while self.pending and (now-next(iter(self.pending.values())) > 5 or len(self.pending)>10000):
            sequence, sent = self.pending.popitem(last=False)
            self.stats["counts"]["input_timeouts"] += 1
            examples = self.stats.setdefault("input_timeout_examples", [])
            if len(examples) < 20:
                examples.append({"client": self.index, "sequence": sequence, "age_s": now-sent,
                    "pose": self.pose, "phase": self.phase, "action": self.mutation_kind,
                    "during_measurement": getattr(self.args,"measure_start",0) <= sent
                        <= (getattr(self.args,"measure_end",None) or float("inf"))})

    async def workload(self):
        if self.args.scenario == "invariants":
            await self.invariants()
            return
        rng = random.Random(self.args.seed+self.index)
        yaw = rng.random()*math.tau
        deadline = monotonic()+self.args.seconds
        step = 0
        started = monotonic()
        if self.slow:
            # Continue offering normal inputs while the read loop remains stopped.
            self.expected_close = True
        while monotonic()<deadline:
            if getattr(self,"reader_error",None):
                raise ValueError(self.reader_error)
            if self.mixed:
                if step % 200 == 0:
                    yaw += rng.uniform(-math.pi/3, math.pi/3)
                yaw = roaming_heading(yaw, self.pose, self.world_size)
            elif self.args.scenario != "travel" and step%100 == 0:
                yaw = (yaw+math.pi)%math.tau
            repeats = 50 if self.args.scenario == "flood" else 1
            forward=1
            if self.fighter:
                if self.combat_armed and not self.combat_target and self.combat_animals and step%20==0:
                    def distance(entity):
                        pos=self.combat_animals[entity]
                        return math.hypot(pos[0]-self.pose[0],pos[1]-self.pose[1]) if pos else float("inf")
                    target=min(self.combat_animals,key=distance)
                    self.combat_sequence+=1
                    await self.send(16,struct.pack("<BIQ",1,self.combat_sequence,target))
                    self.stats["counts"]["combat_engagements_offered"]+=1
                pos=self.combat_animals.get(self.combat_target)
                if pos and self.pose:
                    dx,dy=pos[0]-self.pose[0],pos[1]-self.pose[1]
                    yaw=math.atan2(dx,dy)
                    forward=1 if math.hypot(dx,dy)>.6 else 0
                else: forward=0
            elif self.mixed:
                forward=await self.mixed_work(monotonic())
            await self.move(yaw,forward,repetitions=repeats)
            if step%20 == 0 and not self.slow:
                nonce = self.index*1000000000+step
                self.probes[nonce] = monotonic()
                await self.send(13,struct.pack("<Q",nonce))
            if self.args.scenario == "actions" and step%120 == 0:
                await self.send(4)
                self.stats["counts"]["actions_offered"] += 1
            if len(self.probes)>5:
                raise TimeoutError("authoritative probe backlog exceeded five seconds")
            step += 1
            await asyncio.sleep(max(0,started+step/20-monotonic()))
        await self.move(yaw,0)

    async def finish_inputs(self):
        # Stop offering work, then use the same five-second input deadline as
        # move(). A slow handoff is still recorded in the RTT histogram; it
        # must not become an invented loss solely because shutdown waited less.
        while self.pending and monotonic()-next(iter(self.pending.values()))<5:
            if getattr(self,"reader_error",None):
                raise ValueError(self.reader_error)
            await asyncio.sleep(.01)
        if self.pending:
            self.stats["counts"]["unacknowledged_at_end"] += len(self.pending)

    async def invariants(self):
        def distance(a,b):
            return math.hypot(a[0]-b[0],a[1]-b[1])
        initial = self.pose
        await self.move(0.0,1)
        await asyncio.sleep(.4)
        stopped = self.pose
        d = distance(initial,stopped)
        if not .18 <= d <= .27:
            raise ValueError(f"250 ms input expiry moved {d:.4f} tiles")
        await asyncio.sleep(.35)
        if distance(stopped,self.pose)>.001:
            raise ValueError("movement continued after input expiry")
        # Replaying the already applied sequence must not refresh the intent.
        await self.send(3,struct.pack("<Ifbbb",self.sequence,math.pi,1,0,0))
        await asyncio.sleep(.3)
        if distance(stopped,self.pose)>.001:
            raise ValueError("stale sequence restarted movement")
        distances = []
        for repeats in (1,50):
            before = self.pose
            start = monotonic()
            for step in range(20):
                await self.move(0.0,1,repetitions=repeats)
                await asyncio.sleep(max(0,start+(step+1)/20-monotonic()))
            await self.move(0.0,0)
            await asyncio.sleep(.12)
            distances.append(distance(before,self.pose))
        if not all(.85<=d<=1.1 for d in distances) or abs(distances[0]-distances[1])>.1:
            raise ValueError(f"normal/flood displacement differs: {distances}")
        self.stats["counts"]["movement_invariants_passed"] += 1

async def run(args, fixture_metadata, fixture=None):
    stats = {"counts":collections.Counter(),"joins":Histogram(),"first_chunk":Histogram(),"initial_stream":Histogram(),"ack_latency":Histogram(),"probe_latency":Histogram(),"measured_ack_latency":Histogram(),"measured_probe_latency":Histogram(),"action_accept_latency":Histogram(),"measured_action_accept_latency":Histogram()}
    offset = getattr(args,"player_offset",0)
    clients = [Client(i,args,stats) for i in range(1+offset,args.players+1+offset)]
    tasks = []
    started = monotonic()
    errors = []
    def progress():
        destination = getattr(args, "output", None)
        if destination:
            path = Path(str(destination)+".progress.json")
            temporary = path.with_suffix(".tmp")
            temporary.write_text(json.dumps({"timestamp_ms": time.time_ns()//1000000,
                "phase_counts": dict(collections.Counter(c.phase for c in clients)),
                "counts": dict(stats["counts"]), "errors": errors,
                "action_error_examples": stats.get("action_error_examples", []),
                "unexpected_action_error_examples": stats.get("unexpected_action_error_examples", []),
                "input_timeout_examples": stats.get("input_timeout_examples", [])})+"\n")
            temporary.replace(path)
    async def report_progress(stop):
        while not stop.is_set():
            progress()
            try: await asyncio.wait_for(stop.wait(), 5)
            except asyncio.TimeoutError: pass
        progress()
    async def client_run(c):
        try:
            if args.scenario != "login-burst":
                await asyncio.sleep((c.index-1)*args.join_interval)
            await c.join()
            c.phase = "workload"
            reader = None if c.slow else asyncio.create_task(c.receive())
            if reader:
                tasks.append(reader)
            await c.workload()
            c.phase = "drain"
            if not c.slow:
                await c.finish_inputs()
                if c.mutation:
                    # Finish already admitted timed work before closing the connection.
                    drain_deadline=monotonic()+45
                    while c.mutation and monotonic()<drain_deadline:
                        await asyncio.sleep(.05)
                    if c.mutation: stats['counts']['mixed_unresolved_at_end']+=1
        except (TimeoutError, asyncio.TimeoutError, ConnectionError, asyncio.IncompleteReadError, ValueError) as error:
            if c.slow and isinstance(error,ConnectionError):
                stats["counts"]["slow_reader_disconnects"] += 1
            elif len(errors)<20:
                errors.append({"client":c.index,"error":str(error) or type(error).__name__,
                    "phase":c.phase,"join_frames":list(c.join_frames),"login_received":c.pose is not None})
                progress()
        finally:
            c.expected_close = True
            if c.writer:
                c.writer.close()
                with contextlib.suppress(ConnectionError):
                    await c.writer.wait_closed()
            c.phase = "closed"
    if args.scenario == "restart":
        try:
            await asyncio.gather(*(c.join() for c in clients))
            for c in clients:
                c.expected_close = True
            readers = [asyncio.create_task(c.receive()) for c in clients]
            fixture.stdin.write("restart\n")
            fixture.stdin.flush()
            await asyncio.wait_for(asyncio.gather(*readers),5)
            stats["counts"]["disconnected_on_restart"] = len(clients)
        finally:
            for c in clients:
                if c.writer:
                    c.writer.close()
        # The same users must rejoin the replacement generation successfully.
        clients = [Client(i,args,stats) for i in range(1+offset,args.players+1+offset)]
    measurements = GeneratorMeasurements(args)
    stop_measurements = asyncio.Event()
    sampler = asyncio.create_task(measurements.sample(stop_measurements))
    progress_task = asyncio.create_task(report_progress(stop_measurements))
    try:
        await asyncio.gather(*(client_run(c) for c in clients))
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks,return_exceptions=True)
        stop_measurements.set()
        await sampler
        await progress_task
    elapsed = monotonic()-started
    counts = dict(stats["counts"])
    failed = errors or any(counts.get(k,0) for k in ["input_timeouts","unexpected_ack","unexpected_disconnects","unacknowledged_at_end","decode_errors","mixed_unresolved_at_end"])
    failed = failed or counts.get("mixed_mutations_failed",0) > sum(counts.get(key,0) for key in
        ('mixed_expected_exhaustion', 'mixed_expected_terrain', 'mixed_expected_revision', 'mixed_interruptions'))
    if args.scenario == "slow-readers" and counts.get("slow_reader_disconnects",0) == 0:
        errors.append({"error":"workload did not demonstrate a slow-reader disconnect"})
        failed = True
    if args.scenario == "combat":
        if (any(c.fighter for c in clients) and (counts.get("combat_hits",0)==0 or counts.get("combat_incoming_hits",0)==0)) or counts.get("action_errors",0):
            errors.append({"error":"combat workload must produce confirmed outgoing and incoming hits without rejected commands"})
            failed=True
    if args.scenario == 'mixed' and not counts.get('mixed_gather_completed',0):
        errors.append({'error':'mixed workload did not complete any gather actions'})
        failed=True
    result = {"schema_version":1,"protocol":PROTOCOL,"passed":not bool(failed),
        "qualification":False,"elapsed_s":elapsed,"workload":vars(args),
        "generator":dict(hardware(),python=platform.python_version()),
        "generator_resources":measurements.result(),
        "server":fixture_metadata,"errors":errors,"counts":counts,
        "movement_observation": {
            'total': summarise_movement([c.movement_observation for c in clients]),
            'measured': summarise_movement([c.measured_movement_observation for c in clients]),
            'limits': 'Successive correlated authoritative ACK positions; distance is the sampled path length. '
                      'Region transitions are geometric crossings, not proof of a completed ownership handoff.'},
        "action_error_examples": stats.get("action_error_examples", []),
                "unexpected_action_error_examples": stats.get("unexpected_action_error_examples", []),
        "input_timeout_examples": stats.get("input_timeout_examples", []),
        "joins":stats["joins"].result(),"first_chunk":stats["first_chunk"].result(),
        "initial_stream":stats["initial_stream"].result(),"authoritative_ack_rtt":stats["ack_latency"].result(),
        "world_probe_rtt":stats["probe_latency"].result(),
        "measured_ack_rtt":stats["measured_ack_latency"].result(),
        "action_accept_rtt":stats['action_accept_latency'].result(),
        "mixed_minute_counts": {str(k):dict(v) for k,v in stats.get("mixed_minute_counts", {}).items()},
        "measured_action_accept_rtt":stats['measured_action_accept_latency'].result(),
        "measured_action_by_kind":{k:h.result() for k,h in stats.get('measured_action_by_kind',{}).items()},
        "measured_probe_rtt":stats["measured_probe_latency"].result()}
    if getattr(args,"histograms",False):
        result["histograms"] = {name:{"buckets":dict(stats[key].buckets),"maximum":stats[key].maximum}
            for name,key in [("authoritative_ack_rtt","ack_latency"),("measured_ack_rtt","measured_ack_latency"),("measured_probe_rtt","measured_probe_latency"),("world_probe_rtt","probe_latency"),
                             ('action_accept_rtt','action_accept_latency'),('measured_action_accept_rtt','measured_action_accept_latency'),
                             ("joins","joins"),("first_chunk","first_chunk"),("initial_stream","initial_stream")]}
        result['histograms'].update({'action_kind_'+name:{'buckets':dict(h.buckets),'maximum':h.maximum}
            for name,h in stats.get('measured_action_by_kind',{}).items()})
    return result

def main():
    global PROTOCOL
    parser = argparse.ArgumentParser(description=__doc__)
    destination = parser.add_mutually_exclusive_group(required=True)
    destination.add_argument("--host",help="explicit test server hostname")
    destination.add_argument("--local-fixture",action="store_true")
    parser.add_argument("--protocol",type=int,default=PROTOCOL,help="wire version of an archived paired baseline")
    parser.add_argument("--port",type=int,default=14000)
    parser.add_argument("--players",type=int,default=10)
    parser.add_argument("--player-offset",type=int,default=0,help="first account index minus one; remote test-server shards only")
    parser.add_argument("--histograms",action="store_true",help="retain bounded buckets for exact cross-process aggregation")
    parser.add_argument("--seconds",type=float,default=10)
    parser.add_argument("--measure-start",type=float,default=0,help="shared generator monotonic clock: start of measured input window")
    parser.add_argument("--measure-end",type=float,default=None,help="shared generator monotonic clock: end of measured input window")
    parser.add_argument("--seed",type=int,default=1)
    parser.add_argument("--join-interval",type=float,default=.05)
    parser.add_argument("--layout",choices=["spread","dense","dense-interior"],default="spread")
    parser.add_argument("--scenario",choices=["movement","mixed","actions","travel","login-burst","slow-readers","flood","invariants","restart","combat"],default="movement")
    parser.add_argument('--terrain-work',action='store_true',help='add activated-shovel context actions to mixed gameplay')
    parser.add_argument('--quarry-work',action='store_true',help='quarry fixture rock with ordinary finite pickaxes and timed context actions')
    parser.add_argument('--consume-forage',action='store_true',help='eat gathered berries through ordinary context actions when hungry or thirsty')
    parser.add_argument("--combat-share",type=float,default=1.0,help="fraction of accounts fighting in combat scenario (0.25 or 1.0)")
    parser.add_argument("--hotspot-players",type=int,default=0,help="first N accounts always fight in the prepared hotspot; remaining accounts use combat-share")
    parser.add_argument("--output",required=True)
    parser.add_argument("--require-latency-target",action="store_true",help="fail the run when p95 >= 50 ms or p99 >= 100 ms (hardware-dependent)")
    args = parser.parse_args()
    PROTOCOL=args.protocol
    if args.hotspot_players<0:
        parser.error('hotspot players must be nonnegative')
    if not 0 < args.combat_share <= 1:
        parser.error("combat share must be in (0,1]")
    if args.scenario == "combat" and args.local_fixture:
        parser.error("combat requires an explicitly prepared test server with melee equipment and animals")
    if args.players<1 or args.seconds<=0:
        parser.error("players and seconds must be positive")
    if args.player_offset<0 or (args.local_fixture and args.player_offset):
        parser.error("player offset must be nonnegative and is only supported with --host")
    if args.scenario == "restart" and not args.local_fixture:
        parser.error("restart is only available for an isolated local fixture")
    fixture = None
    database = None
    metadata = {}
    if args.local_fixture:
        database = IsolatedPostgres().__enter__()
        try:
            args.host = "127.0.0.1"
            directory = tempfile.mkdtemp(prefix="yonder-tcp-")
            # Keep the log outside the fixture's required empty data directory and
            # use a file so a chatty/failed server cannot block on an undrained pipe.
            log_path = Path(directory+".log")
            with log_path.open("w") as log:
                fixture = subprocess.Popen(["escript",str(Path(__file__).with_name("load_fixture.escript")),directory,str(args.port),str(args.players),args.layout],stdin=subprocess.PIPE,stdout=log,stderr=subprocess.STDOUT,text=True,env=database.env)
            deadline = monotonic()+120
            while monotonic()<deadline and fixture.poll() is None:
                lines = log_path.read_text().splitlines()
                ready = next((line[6:] for line in lines if line.startswith("READY ")),None)
                if ready:
                    metadata = json.loads(ready)
                    break
                time.sleep(.1)
            else:
                fixture.kill()
                fixture.wait()
                raise RuntimeError("fixture failed: "+log_path.read_text()[-6000:])
            metadata["postgres_artifacts"] = str(database.root)
            metadata["server_log"] = str(log_path)
            metadata["artifact_directory"] = directory
        except BaseException:
            if fixture and fixture.poll() is None:
                fixture.kill()
                fixture.wait()
            database.__exit__()
            raise
    try:
        result = asyncio.run(run(args,metadata,fixture))
        try:
            result["build_revision"] = subprocess.check_output(["git","rev-parse","HEAD"],cwd=Path(__file__).parent,text=True).strip()
            result["dirty_worktree"] = bool(subprocess.check_output(["git","status","--porcelain"],cwd=Path(__file__).parent,text=True).strip())
        except subprocess.CalledProcessError:
            result["build_revision"] = None
    finally:
        try:
            if fixture:
                try:
                    fixture.stdin.write("stop\n")
                    fixture.stdin.flush()
                except (BrokenPipeError, OSError):
                    pass
                try:
                    fixture.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    fixture.kill()
                    fixture.wait()
        finally:
            if database:
                database.__exit__()
    if fixture:
        result["server"]["hardware"] = hardware()
        result["server_metrics"] = summarise_server(Path(directory)/"metrics.jsonl")
        result["passed"] = result["passed"] and result["server_metrics"]["passed"]
    result["correctness_passed"] = result["passed"]
    latency = result["authoritative_ack_rtt"]
    result["latency_target_met"] = bool(latency["count"] and latency["p95_ms"]<50 and latency["p99_ms"]<100)
    if args.require_latency_target:
        result["passed"] = result["passed"] and result["latency_target_met"]
    Path(args.output).write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps({k:result[k] for k in ["passed","counts","authoritative_ack_rtt","errors"]},indent=2))
    raise SystemExit(0 if result["passed"] else 1)

if __name__ == "__main__":
    main()
