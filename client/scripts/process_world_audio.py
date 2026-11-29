#!/usr/bin/env python3
"""Prepare generated world sounds as compact, seamless PCM WAV assets."""

import argparse
import array
import hashlib
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import wave


RATE = 22050
ASSET_DIR = Path(__file__).resolve().parents[1] / "assets" / "audio"


def read_samples(path):
    with wave.open(str(path), "rb") as sound:
        if (sound.getnchannels(), sound.getsampwidth(), sound.getframerate()) != (1, 2, RATE):
            raise ValueError(f"{path}: expected mono 16-bit {RATE} Hz PCM")
        samples = array.array("h", sound.readframes(sound.getnframes()))
    if sys.byteorder != "little":
        samples.byteswap()
    return [sample / 32768.0 for sample in samples]


def write_samples(path, samples):
    pcm = array.array("h", [round(max(-1.0, min(1.0, x)) * 32767) for x in samples])
    if sys.byteorder != "little":
        pcm.byteswap()
    with wave.open(str(path), "wb") as sound:
        sound.setnchannels(1)
        sound.setsampwidth(2)
        sound.setframerate(RATE)
        sound.writeframes(pcm.tobytes())


def convert(source, target):
    if shutil.which("ffmpeg"):
        command = ["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-i", str(source),
                   "-ac", "1", "-ar", str(RATE), "-c:a", "pcm_s16le", str(target)]
    elif shutil.which("afconvert"):
        command = ["afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1",
                   "--mix", str(source), str(target)]
    else:
        raise RuntimeError("Install ffmpeg, or run on macOS with afconvert available")
    subprocess.run(command, check=True)


def prepare(samples, loop, footstep, settings=None):
    settings = settings or {}
    if not samples:
        raise ValueError("Empty audio")
    mean = sum(samples) / len(samples)
    samples = [x - mean for x in samples]
    if loop:
        # Blend the tail into the head, then rotate the join into the interior.
        # The resulting loop boundary follows adjacent original source samples.
        overlap = min(round(0.35 * RATE), len(samples) // 4)
        joined = []
        for i in range(overlap):
            mix = 0.5 - 0.5 * math.cos(math.pi * i / (overlap - 1))
            joined.append(samples[-overlap + i] * (1 - mix) + samples[i] * mix)
        samples = joined + samples[overlap:-overlap]
    else:
        peak = max(abs(x) for x in samples)
        audible = next((i for i, x in enumerate(samples) if abs(x) > peak * 0.035), 0)
        if footstep or settings.get("trim_leading_silence", False):
            samples = samples[max(0, audible - round(0.004 * RATE)):]
        if "max_duration_seconds" in settings:
            samples = samples[:round(settings["max_duration_seconds"] * RATE)]
        attack = min(round(settings.get("attack_seconds", 0.003 if footstep else 0.02) * RATE), len(samples))
        release = min(round(settings.get("release_seconds", 0.03 if footstep else 0.12) * RATE), len(samples))
        for i in range(attack):
            samples[i] *= i / max(1, attack - 1)
        for i in range(release):
            samples[-release + i] *= 1 - i / max(1, release - 1)
    peak = max(abs(x) for x in samples)
    rms = math.sqrt(sum(x * x for x in samples) / len(samples))
    if rms < 0.00001:
        raise ValueError("Audio is silent")
    if loop:
        target = 10 ** (-20 / 20)
        limit = 10 ** (-5 / 20)
        gain = target / rms
        # Limit occasional crackles without letting one transient quiet the bed.
        for _ in range(4):
            limited = [limit * math.tanh(x * gain / limit) for x in samples]
            level = math.sqrt(sum(x * x for x in limited) / len(limited))
            gain *= target / level
        boundary = min(range(1, min(len(limited), round(0.04 * RATE))),
                       key=lambda i: abs(limited[i - 1]) + abs(limited[i]))
        return limited[boundary:] + limited[:boundary]
    return [x * (10 ** (settings.get("peak_dbfs", -4) / 20) / peak) for x in samples]


def inspect(path):
    samples = read_samples(path)
    peak = max(abs(x) for x in samples)
    rms = math.sqrt(sum(x * x for x in samples) / len(samples))
    return {
        "frames": len(samples),
        "duration_seconds": round(len(samples) / RATE, 6),
        "bytes": path.stat().st_size,
        "peak_dbfs": round(20 * math.log10(max(peak, 1e-10)), 2),
        "rms_dbfs": round(20 * math.log10(max(rms, 1e-10)), 2),
        "boundary_delta": round(abs(samples[0] - samples[-1]), 6),
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_dir", nargs="?", type=Path,
                        help="Directory containing generated files named as in manifest.json")
    parser.add_argument("--check", action="store_true", help="Validate existing assets without modifying them")
    parser.add_argument("--prefix", default="", help="Only process or check asset filenames with this prefix")
    args = parser.parse_args()
    manifest_path = ASSET_DIR / "manifest.json"
    manifest = json.loads(manifest_path.read_text())
    total_bytes = 0
    assets = [asset for asset in manifest["assets"] if asset["file"].startswith(args.prefix)]
    if not assets:
        parser.error(f"No audio assets match prefix {args.prefix!r}")
    for asset in assets:
        destination = ASSET_DIR / asset["file"]
        if not args.check:
            if args.source_dir is None:
                parser.error("source_dir is required unless --check is used")
            source = next((args.source_dir / (destination.stem + ext)
                           for ext in (".mp3", ".wav", ".m4a")
                           if (args.source_dir / (destination.stem + ext)).is_file()), None)
            if source is None:
                raise FileNotFoundError(f"Missing source for {destination.name}")
            with tempfile.TemporaryDirectory(prefix="yonder-audio-") as temp:
                converted = Path(temp) / "converted.wav"
                convert(source, converted)
                samples = prepare(read_samples(converted), asset["loop"], destination.stem.startswith("step_"), asset.get("processing"))
                write_samples(destination, samples)
        stats = inspect(destination)
        if stats["rms_dbfs"] < -55 or stats["peak_dbfs"] > -1:
            raise ValueError(f"{destination.name}: unexpected audio level {stats}")
        if asset["loop"] and stats["boundary_delta"] > 0.12:
            raise ValueError(f"{destination.name}: abrupt loop boundary")
        settings = asset.get("processing", {})
        if stats["duration_seconds"] > settings.get("max_duration_seconds", math.inf):
            raise ValueError(f"{destination.name}: exceeds configured maximum duration")
        if "peak_dbfs" in settings and stats["peak_dbfs"] > settings["peak_dbfs"] + 0.05:
            raise ValueError(f"{destination.name}: exceeds configured peak level")
        if args.check and stats["sha256"] != asset["output"]["sha256"]:
            raise ValueError(f"{destination.name}: checksum mismatch")
        if not args.check:
            asset["output"] = stats
        total_bytes += stats["bytes"]
        print(f"{destination.name}: {stats['duration_seconds']:.3f}s, "
              f"{stats['peak_dbfs']:.1f} dBFS peak, {stats['rms_dbfs']:.1f} dBFS RMS")
    if not args.check:
        manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Validated {len(assets)} mono PCM WAV assets; {total_bytes:,} bytes total")


if __name__ == "__main__":
    main()
