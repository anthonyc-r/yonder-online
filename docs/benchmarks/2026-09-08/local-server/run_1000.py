"""Repeat the local 1,000-player fixture; run from the repository root."""
import json
import pathlib
import shutil
import subprocess
import time

out = pathlib.Path(__file__).resolve().parent
result = out / "local-spread1000.json"
command = ["python3", "server/scripts/tcp_load.py", "--local-fixture",
           "--players", "1000", "--seconds", "120", "--layout", "spread",
           "--output", str(result)]
started = time.time()
with (out / "local-spread1000.console.txt").open("w") as log:
    code = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT).returncode
record = {"command": command, "started_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(started)),
          "wall_seconds": time.time() - started, "exit_code": code}
if result.exists():
    data = json.loads(result.read_text())
    meta = data["server"]
    for source, suffix in [(pathlib.Path(meta["artifact_directory"]) / "metrics.jsonl", ".metrics.jsonl"),
                           (pathlib.Path(meta["server_log"]), ".server.log"),
                           (pathlib.Path(meta["postgres_artifacts"]) / "postgres.log", ".postgres.log")]:
        if source.exists():
            shutil.copy2(source, out / ("local-spread1000" + suffix))
    record.update(correctness_passed=data["correctness_passed"], latency_target_met=data["latency_target_met"],
                  ack=data["authoritative_ack_rtt"], counts=data["counts"], errors=data["errors"])
(out / "1000-manifest.json").write_text(json.dumps(record, indent=2) + "\n")
print(json.dumps(record, indent=2), flush=True)
raise SystemExit(code)
