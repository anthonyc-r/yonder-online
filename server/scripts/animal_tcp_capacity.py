"""Compare full prepared wide worlds with identical nearby animals and TCP load."""
import json
import sys
import hashlib
from datetime import datetime, timezone
from pathlib import Path
import struct
import subprocess
import tempfile
import time
from isolated_pg import IsolatedPostgres
from tcp_load import summarise_server

scripts=Path(__file__).resolve().parent
diagnostic='--diagnostic-largest' in sys.argv
dormant_mode='--dormant' in sys.argv or diagnostic
output=scripts.parents[1]/('docs/benchmarks/animals/tcp-dormant-capacity.json' if dormant_mode else 'docs/benchmarks/animals/tcp-width-capacity.json')
def fingerprint():
    return hashlib.sha256(b''.join(p.read_bytes() for p in sorted((scripts.parent/'src').glob('*.erl'))+sorted((scripts.parent/'priv/sql').glob('*.sql')))).hexdigest()
source_hash=fingerprint()
if diagnostic: output=Path('/tmp/yonder-animal-tcp-diagnostic.json')
results=[]
cases=[(65535,n) for n in [0,100000,1000000,2000000]] if dormant_mode else [(w,0) for w in [512,8192,65535]]
if diagnostic: cases=cases[-1:]
for width,dormant in cases:
    with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-animal-tcp-') as folder:
        root=Path(folder); path=root/'fixture.ymap'; count=(width+1)*65
        with path.open('wb') as f:
            f.write(struct.pack('<4sHHHfffI',b'YMAP',2,width,64,42.5,30.5,0,1))
            f.write(struct.pack('<II',1,count*5))
            block=struct.pack('<hBh',80,0,20)*65536
            while count:
                n=min(count,65536); f.write(block[:n*5]); count-=n
        log=root/'server.log'
        with log.open('w') as stream:
            fixture=subprocess.Popen(['escript',str(scripts/'animal_tcp_fixture.escript'),folder,str(width),str(dormant)],env=db.env,stdin=subprocess.PIPE,stdout=stream,stderr=subprocess.STDOUT,text=True)
        try:
            deadline=time.monotonic()+300
            while time.monotonic()<deadline and fixture.poll() is None:
                lines=log.read_text().splitlines()
                ready=next((json.loads(line[6:]) for line in lines if line.startswith('READY ')),None)
                if ready: break
                time.sleep(.2)
            else: raise RuntimeError(log.read_text()[-7000:])
            print(f'TCP workload on {width} x 64, {dormant} dormant animals',flush=True)
            result_path=root/'result.json'
            run=subprocess.run(['python3',str(scripts/'tcp_load.py'),'--host','127.0.0.1','--port',str(ready['port']),'--players','2','--seconds','15','--output',str(result_path)],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
            if run.returncode:
                Path("/tmp/yonder-animal-tcp-server-failure.log").write_text(log.read_text())
                raise RuntimeError(run.stdout[-4000:]+"\nSERVER: "+log.read_text()[-7000:])
            result=json.loads(result_path.read_text()); result['server']=ready
            result['background_failures']=sum('animal lifecycle batch failed' in line for line in log.read_text().splitlines())
            result['background_passed']=result['background_failures']==0
            if result['background_failures']:
                Path('/tmp/yonder-animal-tcp-background-failure.log').write_text(log.read_text())
                lines=log.read_text().splitlines()
                result['background_errors']=['\n'.join(lines[n:n+20]) for n,line in enumerate(lines) if 'animal lifecycle batch failed' in line]
            results.append(result)
        finally:
            if fixture.poll() is None:
                fixture.stdin.write('stop\n');fixture.stdin.flush()
                try: fixture.communicate(timeout=10)
                except subprocess.TimeoutExpired: fixture.kill();fixture.wait()
            final=next((json.loads(line[6:]) for line in log.read_text().splitlines() if line.startswith('FINAL ')),None)
            if not final or final['animals_with_committed_updates']==0:
                raise RuntimeError('Animal AI did not commit updates: '+log.read_text()[-7000:])
            result['animal_verification']=final
            result['server_metrics']=summarise_server(root/'metrics.jsonl')
    baseline=results[0]['authoritative_ack_rtt']['p95_ms']
    report={'qualification':False,'scope':'Two players, 64 nearby dogs, 15-second full-TCP runs; fixed height 64; production background scheduler drains due records',
            'worlds':results,'server_source_sha256':source_hash,'source_unchanged':fingerprint()==source_hash,'measured_at':datetime.now(timezone.utc).isoformat(),'max_ack_p95_regression_percent':100*(max(r['authoritative_ack_rtt']['p95_ms'] for r in results)/baseline-1)}
    report['dormant_10_percent_gate' if dormant_mode else 'width_10_percent_gate']=None if diagnostic else report['max_ack_p95_regression_percent']<=10
    output.write_text(json.dumps(report,indent=2)+'\n')
print(output)
