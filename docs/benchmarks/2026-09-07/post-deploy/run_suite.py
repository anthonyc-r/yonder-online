import json, os, shutil, subprocess, sys, time
from pathlib import Path
root=Path(sys.argv[1]).resolve()
out=Path(sys.argv[2]).resolve();out.mkdir(parents=True,exist_ok=True)
suite=sys.argv[3]
cases=([('local-spread10',10,10,'spread','movement')] if suite=='local' else [
 ('vps-spread10',10,10,'spread','movement'),
 ('vps-spread100',100,30,'spread','movement'),
 ('vps-dense100',100,30,'dense','movement'),
 ('vps-spread250',250,30,'spread','movement'),
 ('vps-actions10',10,15,'spread','actions'),
 ('vps-invariants',2,2,'spread','invariants'),
 ('vps-restart',2,2,'spread','restart')])
vmstat=None
if shutil.which('vmstat'):
    vmfile=(out/'host.vmstat.txt').open('w')
    vmstat=subprocess.Popen(['vmstat','-t','1'],stdout=vmfile)
try:
    manifest=[]
    for name,n,seconds,layout,scenario in cases:
        command=[sys.executable,str(root/'scripts/tcp_load.py'),'--local-fixture','--port','14000','--players',str(n),'--seconds',str(seconds),'--layout',layout,'--scenario',scenario,'--output',str(out/(name+'.json'))]
        started=time.time()
        print('START',name,time.strftime('%Y-%m-%d %H:%M:%S UTC',time.gmtime()),flush=True)
        with (out/(name+'.console.txt')).open('w') as log:
            try:
                code=subprocess.run(command,cwd=root,stdout=log,stderr=subprocess.STDOUT,timeout=180).returncode
            except subprocess.TimeoutExpired:
                code=124
        row={'name':name,'command':command,'started_utc':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime(started)),'wall_seconds':time.time()-started,'exit_code':code}
        path=out/(name+'.json')
        if path.exists():
            r=json.loads(path.read_text()); meta=r['server']
            for src,dest in [(Path(meta['artifact_directory'])/'metrics.jsonl',name+'.metrics.jsonl'),(Path(meta['server_log']),name+'.server.log'),(Path(meta['postgres_artifacts'])/'postgres.log',name+'.postgres.log')]:
                if src.exists():shutil.copy2(src,out/dest)
            row.update(correctness_passed=r['correctness_passed'],latency_target_met=r['latency_target_met'],ack=r['authoritative_ack_rtt'],errors=r['errors'])
        manifest.append(row)
        (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
        print('DONE',json.dumps(row),flush=True)
        # Abort if setup or runner failed without results; do not leave accumulating fixtures.
        if code==124 or not path.exists():break
finally:
    if vmstat:
        vmstat.terminate();vmstat.wait();vmfile.close()
