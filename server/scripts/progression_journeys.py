#!/usr/bin/env python3
"""Reproduce the seeded progression fixture against current and optional Git rules.

This compiles production Erlang plus the reusable test-only harness, never starts
a world, connects to a database, edits a save, or waits for simulated timers.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "server"


def run(argv: list[str], **kwargs: object) -> None:
    subprocess.run(argv, check=True, cwd=ROOT, **kwargs)


def compile_rules(source: Path, output: Path) -> None:
    output.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, ERL_LIBS=str(SERVER / "_build/default/lib"))
    run(["erlc", "-W0", "-o", str(output), "-I", str(source),
         *map(str, sorted(source.glob("*.erl")))], env=env)


def execute(ebin: Path, helpers: Path, output: Path, count: int) -> None:
    expression = (
        '[Out,Count]=init:get_plain_arguments(),'
        'ok=yonder_progression_journeys:write_report(Out,lists:seq(1,list_to_integer(Count))),halt().'
    )
    run(["erl", "-noshell", "-pa", str(ebin), "-pa", str(helpers), "-eval", expression,
         "-extra", str(output), str(count)])


def export_rules(ebin: Path, helpers: Path, directory: Path, label: str) -> dict:
    expression = (
        '[Out,Label]=init:get_plain_arguments(),'
        'ok=file:write_file(filename:join(Out,"cooking-"++Label++".json"),'
        'json:encode(yonder_cooking_progression_tests:report())),'
        'F=fun Normalize(V) when is_tuple(V)->Normalize(tuple_to_list(V));'
        'Normalize(V) when is_map(V)->maps:map(fun(_,X)->Normalize(X) end,V);'
        'Normalize(V) when is_list(V)->[Normalize(X)||X<-V];Normalize(V)->V end,'
        'io:format("~s",[json:encode(F(#{items=>yonder_catalogue:items(),'
        'recipes=>yonder_catalogue:recipes(),legacy=>yonder_craft:recipes()}))]),halt().'
    )
    return json.loads(subprocess.check_output(
        ["erl", "-noshell", "-pa", str(ebin), "-pa", str(helpers), "-eval", expression,
         "-extra", str(directory), label], cwd=ROOT, text=True))


def compare_rules(before: dict, after: dict) -> dict:
    # A future balance edit should deliberately update this narrow contract.
    assert before["items"] == after["items"], "Item catalogue changed"
    changes = []
    for group in ("recipes", "legacy"):
        assert len(before[group]) == len(after[group]), "Recipe catalogue changed"
        for old, new in zip(before[group], after[group]):
            if old != new:
                assert old == {k: v for k, v in new.items() if k != "min_chance"}, new
                changes.append({"action": new["action"], "product": new["product"],
                                "minimum_success": new["min_chance"]})
    return {"item_definitions_identical": True, "item_count": len(after["items"]),
            "catalogue_recipes": len(after["recipes"]), "legacy_recipes": len(after["legacy"]),
            "only_recipe_difference": "min_chance additions; bills, durations, skills, difficulties, output rules and staged bundles identical",
            "changes": changes}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--seeds", type=int, default=24)
    parser.add_argument("--baseline-ref", help="Existing Git revision containing the before rules")
    parser.add_argument("--baseline-ebin", type=Path, help="Existing compiled before rules (alternative to ref)")
    args = parser.parse_args()
    if args.seeds < 1 or args.seeds > 10000:
        parser.error("--seeds must be between 1 and 10000")
    if args.baseline_ref and args.baseline_ebin:
        parser.error("Choose either --baseline-ref or --baseline-ebin")
    output = args.output_dir.resolve()
    if not (args.baseline_ref or args.baseline_ebin) and any(
        (output / name).exists() for name in (
            "before.json", "cooking-before.json", "comparison.json", "catalogue-comparison.json")
    ):
        parser.error("This output directory contains baseline evidence; supply a baseline or choose a new directory")
    output.mkdir(parents=True, exist_ok=True)
    helpers = sorted((SERVER / "test").glob("yonder_progression_*.erl")) + [
        SERVER / "test/yonder_cooking_progression_tests.erl"]
    metadata = {
        "seeds": args.seeds,
        "baseline_ref": args.baseline_ref,
        "current_commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
        "runner_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        "erlang_otp_release": subprocess.check_output(
            ["erl", "-noshell", "-eval", 'io:format("~s",[erlang:system_info(otp_release)]),halt().'],
            cwd=ROOT, text=True).strip(),
        "harness_sha256": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                           for p in helpers},
        "current_rule_sha256": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                                for p in sorted((SERVER / "src").glob("*.erl"))},
    }
    with tempfile.TemporaryDirectory(prefix="yonder-progression-") as temporary:
        work = Path(temporary)
        helper_ebin = work / "helpers"
        helper_ebin.mkdir()
        run(["erlc", "-W0", "-o", str(helper_ebin), *map(str, helpers)])
        current = work / "current"
        compile_rules(SERVER / "src", current)
        execute(current, helper_ebin, output / "after.json", args.seeds)
        current_rules = export_rules(current, helper_ebin, output, "after")
        baseline = None
        if args.baseline_ref:
            ref = subprocess.check_output(
                ["git", "rev-parse", "--verify", args.baseline_ref + "^{commit}"], cwd=ROOT,
                text=True).strip()
            metadata["baseline_commit"] = ref
            archive = subprocess.check_output(["git", "archive", ref, "server/src"], cwd=ROOT)
            old_source = work / "baseline-source"
            with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
                # Extract only regular source files, including on Python versions
                # without tarfile's newer extraction filter API.
                for member in tar.getmembers():
                    path = Path(member.name)
                    if not member.isfile():
                        continue
                    if path.is_absolute() or ".." in path.parts or path.parts[:2] != ("server", "src"):
                        raise ValueError(f"Unexpected source archive path: {member.name}")
                    target = old_source / path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(tar.extractfile(member).read())
            baseline = work / "baseline"
            compile_rules(old_source / "server/src", baseline)
            execute(baseline, helper_ebin, output / "before.json", args.seeds)
        elif args.baseline_ebin:
            baseline = args.baseline_ebin.resolve()
            metadata["baseline_ebin"] = str(baseline)
            execute(baseline, helper_ebin, output / "before.json", args.seeds)
        if baseline:
            comparison = compare_rules(export_rules(baseline, helper_ebin, output, "before"), current_rules)
            comparison["baseline_revision"] = metadata.get("baseline_commit", str(baseline))
            (output / "catalogue-comparison.json").write_text(json.dumps(comparison, indent=2) + "\n")
        (output / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    after = json.loads((output / "after.json").read_text())
    before_path = output / "before.json"
    if (args.baseline_ref or args.baseline_ebin) and before_path.exists():
        before = json.loads(before_path.read_text())
        comparison = {"before": before["summary"], "after": after["summary"]}
        (output / "comparison.json").write_text(json.dumps(comparison, indent=2) + "\n")
    print(json.dumps(after["summary"], indent=2))


if __name__ == "__main__":
    main()
