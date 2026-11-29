#!/usr/bin/env python3
"""Repeatable full-quality 2560x1440 render workloads; no server/account needed."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
MIXED = {"YONDER_PERF_DISTANT": "mixed"}
WALK = MIXED | {"YONDER_PERF_ROUTE": "walk"}
CASES = {
    "forest": (100000, {"YONDER_PERF_GRASS_VOLUME": "1"}),
    "mixed": (100000, MIXED),
    "walk": (100000, WALK),
    "coast": (100000, MIXED | {"YONDER_PERF_ROUTE": "coast"}),
    "vista": (100000, MIXED | {"YONDER_PERF_ELEVATION": "28", "YONDER_PERF_YAW": "-.35"}),
    "rain": (100000, WALK | {"YONDER_PERF_RAIN": "220", "YONDER_PERF_HOUR": "17"}),
    "night": (100000, WALK | {"YONDER_PERF_HOUR": "22", "YONDER_PERF_TORCH": "1"}),
    "cliffs": (100000, {"YONDER_PERF_DISTANT": "cliffs"}),
    "stream": (100000, WALK | {"YONDER_PERF_STREAMING": "1"}),
    "cold": (100000, WALK | {"YONDER_PERF_STREAMING": "cold"}),
    "rock": (0, {"YONDER_PERF_SURFACE": "rock"}),
    "flat": (0, {"YONDER_PERF_SURFACE": "rock-flat"}),
    "water": (0, {"YONDER_PERF_WATER": "1"}),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--label", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--binary", type=Path, default=ROOT / "client/build/bin/yonder_render_perf")
    parser.add_argument("--loader", type=Path)
    parser.add_argument("--cases", nargs="+", choices=CASES, default=list(CASES))
    parser.add_argument("--warmup", type=int, default=120)
    parser.add_argument("--samples", type=int, default=360)
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--captures", type=Path, help="Optional BMP output directory (large files)")
    parser.add_argument("--pause-client", type=int, help="Temporarily suspend this yonder_client PID during each run")
    parser.add_argument("--vsync", action="store_true", help="Check normal synchronized presentation instead of uncapped throughput")
    parser.add_argument("--enforce-budget", action="store_true", help="Exit 2 if any warmed run has p95 > 16.67 ms")
    args = parser.parse_args()
    if not 0 <= args.warmup <= 2000 or not 1 <= args.samples <= 2000 or args.repeat < 1:
        parser.error("warmup must be 0..2000, samples 1..2000, repeat >= 1")
    if args.pause_client:
        comm = subprocess.check_output(["ps", "-p", str(args.pause_client), "-o", "comm="], text=True).strip()
        if Path(comm).name != "yonder_client":
            parser.error("--pause-client must name a running yonder_client process")
    args.output.mkdir(parents=True, exist_ok=True)
    if args.captures:
        args.captures.mkdir(parents=True, exist_ok=True)
    loader = args.loader
    local_loader = ROOT / "tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib"
    if loader is None and sys.platform == "darwin" and local_loader.exists():
        loader = local_loader
    clean_env = {k: v for k, v in os.environ.items() if not k.startswith(("YONDER_PERF_", "YONDER_NO_")) and k != "YONDER_VALIDATE"}
    icd = ROOT / "tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
    if sys.platform == "darwin" and "VK_DRIVER_FILES" not in clean_env and icd.exists():
        clean_env["VK_DRIVER_FILES"] = str(icd)
    summary = []
    for repetition in range(args.repeat):
        for name in args.cases:
            count, options = CASES[name]
            stem = f"{args.label}-{name}" + (f"-{repetition+1}" if args.repeat > 1 else "")
            env = clean_env | options | {
                "YONDER_PERF_1440P": "1", "YONDER_UNCAPPED": "1", "MVK_CONFIG_LOG_LEVEL": "1",
                "YONDER_PERF_WARMUP": str(args.warmup), "YONDER_PERF_SAMPLES": str(args.samples),
                "YONDER_PERF_MAX_FRAME_MS": "1000", "YONDER_PERF_TRACE": str((args.output / f"{stem}.csv").resolve()),
            }
            if args.vsync:
                env.pop("YONDER_UNCAPPED", None)
            if args.captures:
                env["YONDER_PERF_CAPTURE"] = str((args.captures / f"{stem}.bmp").resolve())
            command = [str(args.binary.resolve()), str(count)] + ([str(loader.resolve())] if loader else [])
            paused = False
            try:
                if args.pause_client:
                    status = subprocess.check_output(["ps", "-p", str(args.pause_client), "-o", "stat="], text=True).strip()
                    if not status.startswith("T"):
                        os.kill(args.pause_client, signal.SIGSTOP)
                        paused = True
                with (args.output / f"{stem}.log").open("w") as log:
                    subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=180, check=True)
            finally:
                if paused:
                    try:
                        os.kill(args.pause_client, signal.SIGCONT)
                    except ProcessLookupError:
                        pass
            lines = (args.output / f"{stem}.log").read_text().splitlines()
            perf = next(line for line in lines if line.startswith("PERF "))
            fields = dict(word.split("=", 1) for word in perf.split()[1:])
            if fields["resolution"] != "2560x1440" or fields["validation_errors"] != "0":
                raise RuntimeError(f"{stem}: invalid resolution or Vulkan errors: {perf}")
            entry = {"case": name, "repetition": repetition+1, "settings": options, "warmup": args.warmup,
                     "samples": args.samples, "vsync": args.vsync, "metrics": fields,
                     "gpu": next(line for line in lines if line.startswith("GPU local_"))}
            summary.append(entry)
            (args.output / f"{args.label}-summary.json").write_text(json.dumps(summary, indent=2) + "\n")
            print(stem, perf, entry["gpu"], sep="\n", flush=True)
    if args.enforce_budget and any(float(e["metrics"]["p95_ms"]) > 1000/60 for e in summary if e["case"] != "cold"):
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
