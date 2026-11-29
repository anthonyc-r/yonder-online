#!/usr/bin/env python3
"""Render separate, deterministic game footage clips and encode them for editing."""
import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
SHOTS = ("forest-walk", "wilderness", "town-walk", "harbour", "sailing", "distant-shore")


def encoder(requested=None):
    if requested:
        found = shutil.which(requested)
        if found:
            return found
        raise RuntimeError(f"Cannot find FFmpeg: {requested}")
    found = shutil.which("ffmpeg")
    if found:
        return found
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except ImportError:
        raise RuntimeError("FFmpeg is required. Install ffmpeg or run this script with a Python environment containing imageio-ffmpeg.") from None


def capture_metadata(directory):
    with (directory / "capture.json").open() as source:
        capture = json.load(source)
    if capture.get("shot") not in SHOTS or not 1 <= capture.get("fps", 0) <= 120:
        raise RuntimeError(f"Invalid capture metadata in {directory}")
    frames = capture.get("frames", 0)
    if not isinstance(frames, int) or frames < 1 or capture.get("validation_errors") != 0:
        raise RuntimeError(f"Incomplete or invalid capture in {directory}")
    if not all(isinstance(capture.get(key), int) and capture[key] > 0 for key in ("width", "height")):
        raise RuntimeError(f"Invalid capture dimensions in {directory}")
    expected = {f"frame-{n:06d}.bmp" for n in range(frames)}
    actual = {path.name for path in directory.glob("frame-*.bmp")}
    if actual != expected:
        raise RuntimeError(f"Frame sequence is incomplete in {directory}; expected {frames}, found {len(actual)}")
    return capture


def encode(ffmpeg, directory, destination, codec):
    capture = capture_metadata(directory)
    if destination.exists():
        raise RuntimeError(f"Refusing to overwrite {destination}")
    temporary = destination.with_name(destination.stem + ".partial" + destination.suffix)
    command = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-n",
               "-framerate", str(capture["fps"]), "-start_number", "0",
               "-i", str(directory / "frame-%06d.bmp"), "-frames:v", str(capture["frames"]), "-an"]
    if codec == "prores":
        command += ["-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le"]
    else:
        command += ["-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p", "-movflags", "+faststart"]
    if temporary.exists():
        raise RuntimeError(f"An earlier partial video already exists: {temporary}")
    try:
        subprocess.run(command + [str(temporary)], check=True)
    except (subprocess.CalledProcessError, KeyboardInterrupt):
        temporary.unlink(missing_ok=True)
        raise
    temporary.rename(destination)
    return capture


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "dist" / "trailer" / datetime.now().strftime("%Y%m%d-%H%M%S"))
    parser.add_argument("--build-dir", type=Path, default=ROOT / "client" / "build")
    parser.add_argument("--shots", choices=SHOTS, nargs="+", default=list(SHOTS))
    parser.add_argument("--fps", type=int, choices=(24, 30, 60), default=30)
    parser.add_argument("--seconds", type=int, default=12)
    parser.add_argument("--width", type=int, default=1920)
    parser.add_argument("--height", type=int, default=1080)
    parser.add_argument("--codec", choices=("h264", "prores"), default="h264")
    parser.add_argument("--ffmpeg")
    parser.add_argument("--validation", action="store_true")
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--keep-frames", action="store_true", help="Keep large BMP sequences after successful encoding")
    parser.add_argument("--encode-only", action="store_true", help="Recover completed captures after an encoding failure")
    args = parser.parse_args()
    if not 1 <= args.seconds <= 120:
        parser.error("--seconds must be 1..120")
    if not 320 <= args.width <= 7680 or not 240 <= args.height <= 4320 or args.width % 2 or args.height % 2:
        parser.error("Choose even dimensions within 320..7680 by 240..4320")
    if len(set(args.shots)) != len(args.shots):
        parser.error("Choose each shot only once")
    ffmpeg = encoder(args.ffmpeg)
    output = args.output.resolve()
    if not args.encode_only:
        if output.exists() and any(output.iterdir()):
            raise RuntimeError(f"Choose an empty output directory: {output}")
        output.mkdir(parents=True, exist_ok=True)
    build = args.build_dir.resolve()
    if not args.no_build and not args.encode_only:
        subprocess.run(["cmake", "-S", str(ROOT / "client"), "-B", str(build), "-DCMAKE_BUILD_TYPE=Release"], check=True)
        subprocess.run(["cmake", "--build", str(build), "--target", "yonder_client", "--config", "Release", "-j", "6"], check=True)
    binaries = [build / "bin" / name for name in ("yonder_client", "yonder_client.exe", "Release/yonder_client.exe")]
    binary = next((path for path in binaries if path.is_file()), None)
    if not args.encode_only and binary is None:
        raise RuntimeError(f"No client executable in {build / 'bin'}")
    results = json.loads((output / "clips.json").read_text()) if args.encode_only and (output / "clips.json").exists() else []
    for shot in args.shots:
        index = SHOTS.index(shot) + 1
        stem = f"{index:02d}-{shot}"
        directory = output / f"{stem}-frames"
        if not args.encode_only:
            environment = os.environ.copy()
            environment["YONDER_SETTINGS_DIR"] = str(output / ".settings")
            command = [str(binary), "--trailer", shot, "--capture-dir", str(directory), "--fps", str(args.fps),
                       "--seconds", str(args.seconds), "--width", str(args.width), "--height", str(args.height)]
            if args.validation:
                command += ["--validation"]
            print(f"Rendering {shot} ({args.seconds}s at {args.fps} fps)…", flush=True)
            with (output / f"{stem}.log").open("w") as log:
                subprocess.run(command, env=environment, stdout=log, stderr=subprocess.STDOUT, check=True)
        suffix = ".mov" if args.codec == "prores" else ".mp4"
        destination = output / (stem + suffix)
        capture = encode(ffmpeg, directory, destination, args.codec)
        results = [item for item in results if item["shot"] != shot]
        results.append(dict(capture, file=destination.name))
        results.sort(key=lambda item: SHOTS.index(item["shot"]))
        # Persist the shot list after every clip, including an interrupted batch.
        (output / "clips.json").write_text(json.dumps(results, indent=2) + "\n")
        if not args.keep_frames:
            shutil.rmtree(directory)
        print(f"Ready: {destination}", flush=True)
    print(f"Footage: {output}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Trailer export failed: {error}\nCompleted clips, logs and unencoded frames are preserved.", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        print("Trailer export cancelled. Completed clips and unencoded frames are preserved.", file=sys.stderr)
        sys.exit(130)
