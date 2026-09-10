"""Disposable component capacity fixture; deliberately not a release qualifier."""
import json
import hashlib
from datetime import datetime, timezone
import platform
import subprocess
from pathlib import Path
from isolated_pg import IsolatedPostgres

output = Path(__file__).resolve().parents[2] / 'docs/benchmarks/animals/component-capacity.json'
output.parent.mkdir(parents=True, exist_ok=True)
def fingerprint():
    root=Path(__file__).resolve().parents[1]
    sources=sorted((root/'src').glob('*.erl'))+sorted((root/'priv/sql').glob('*.sql'))
    return hashlib.sha256(b''.join(p.read_bytes() for p in sources)).hexdigest()
source_hash=fingerprint()
with IsolatedPostgres() as pg:
    subprocess.run(['escript', str(Path(__file__).with_suffix('.escript')), str(pg.port), str(output)], check=True)
    result = json.loads(output.read_text())
    result.update(platform=platform.platform(), postgres=subprocess.check_output([str(pg.bin/'postgres'), '--version'], text=True).strip(),
                  cpu=subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip(),
                  ram_bytes=int(subprocess.check_output(['sysctl', '-n', 'hw.memsize'], text=True)), shared_buffers_mb=64)
    result['server_source_sha256']=source_hash
    result['source_unchanged']=fingerprint()==source_hash
    result['measured_at']=datetime.now(timezone.utc).isoformat()
    baseline=result['storage'][0]['foreground_read_p95_us']
    result['component_max_read_regression_percent']=100*(max(r['foreground_read_p95_us'] for r in result['storage'])/baseline-1)
    result['component_read_10_percent_gate']=result['component_max_read_regression_percent']<=10
    output.write_text(json.dumps(result, indent=2)+'\n')
print(output)
