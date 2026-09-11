#!/usr/bin/env python3
"""Disposable multiprocess TCP combat diagnostic; never certifies hosting capacity.

Use tcp_load.py --host on separately prepared representative test servers for
hardware qualification. This fixture deliberately retains normal damage/death.
"""
import argparse
import collections
import hashlib
import json
import math
from pathlib import Path
import struct
import subprocess
import time
from isolated_pg import IsolatedPostgres
from capacity_check import merge_histograms
from tcp_load import summarise_server

SCRIPTS = Path(__file__).resolve().parent

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--players',type=int,default=10)
    parser.add_argument('--workers',type=int,default=2)
    parser.add_argument('--seconds',type=float,default=10)
    parser.add_argument('--layout',choices=['spread','dense','boundary','hotspot'],default='spread')
    parser.add_argument('--combat-share',type=float,default=1)
    parser.add_argument('--output-directory',required=True)
    args=parser.parse_args()
    if not 1<=args.workers<=args.players or not 0<args.combat_share<=1 or args.seconds<=0:
        parser.error('invalid population, workers, duration or combat share')
    root=Path(args.output_directory).resolve()
    root.mkdir(parents=True,exist_ok=True)
    if any(root.iterdir()): parser.error('output directory must be empty')
    height=32*math.ceil(max(64,32+args.players/8*4)/32)
    count=513*(height+1)
    with (root/'fixture.ymap').open('wb') as out:
        out.write(struct.pack('<4sHHHfffI',b'YMAP',2,512,height,20.5,20.5,0,1))
        out.write(struct.pack('<II',1,count*5));out.write(struct.pack('<hBh',80,0,20)*count)
    with IsolatedPostgres() as db, (root/'server.log').open('w') as log:
        fixture=subprocess.Popen(['escript',str(SCRIPTS/'combat_tcp_fixture.escript'),str(root),args.layout,str(args.players),str(float(args.combat_share))],
            env=db.env,stdin=subprocess.PIPE,stdout=log,stderr=subprocess.STDOUT,text=True)
        workers=[];logs=[]
        try:
            ready=None;deadline=time.monotonic()+180
            while time.monotonic()<deadline and fixture.poll() is None:
                lines=[line[6:] for line in (root/'server.log').read_text().splitlines() if line.startswith('READY ')]
                if lines: ready=json.loads(lines[-1]);break
                time.sleep(.1)
            if not ready: raise RuntimeError((root/'server.log').read_text()[-6000:])
            offset=0
            for worker in range(args.workers):
                n=args.players//args.workers+(worker<args.players%args.workers)
                output=(root/f'worker-{worker}.log').open('w');logs.append(output)
                command=['python3',str(SCRIPTS/'tcp_load.py'),'--host','127.0.0.1','--port',str(ready['port']),
                    '--players',str(n),'--player-offset',str(offset),'--seconds',str(args.seconds),
                    '--scenario','combat','--combat-share',str(args.combat_share),'--hotspot-players',str(min(50,args.players) if args.layout=='hotspot' else 0),'--histograms','--output',str(root/f'worker-{worker}.json')]
                workers.append(subprocess.Popen(command,stdout=output,stderr=subprocess.STDOUT));offset+=n
            codes=[worker.wait(timeout=args.seconds+args.players*.05+90) for worker in workers]
            rows=[json.loads((root/f'worker-{worker}.json').read_text()) for worker in range(args.workers)]
            counts=collections.Counter()
            for row in rows: counts.update(row['counts'])
            sources=sorted((SCRIPTS.parent/'src').glob('*.erl'))+sorted((SCRIPTS.parent/'src').glob('*.hrl'))
            report={'qualification':False,'fixture':'flat synthetic world; generator, server and PostgreSQL share this host',
                'source_sha256':hashlib.sha256(b''.join(p.read_bytes() for p in sources)).hexdigest(),
                'workload':vars(args),'counts':dict(counts),'exit_codes':codes,
                'diagnostic_passed':all(row['passed'] for row in rows) and not any(codes),
                'authoritative_ack_rtt':merge_histograms(rows,'authoritative_ack_rtt'),
                'world_probe_rtt':merge_histograms(rows,'world_probe_rtt'),
                'server_metrics':summarise_server(root/'metrics.jsonl')}
            (root/'result.json').write_text(json.dumps(report,indent=2)+'\n')
            print(json.dumps({k:v for k,v in report.items() if k not in ('server_metrics',)},indent=2))
            return 0 if report['diagnostic_passed'] else 1
        finally:
            for worker in workers:
                if worker.poll() is None: worker.terminate();worker.wait(timeout=10)
            for output in logs: output.close()
            if fixture.poll() is None:
                fixture.stdin.write('stop\n');fixture.stdin.flush();fixture.wait(timeout=20)
            fixture.stdin.close()

if __name__=='__main__': raise SystemExit(main())
