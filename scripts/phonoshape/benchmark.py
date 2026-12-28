"""Measure ordered per-key replays by split and corpus id, without removing slow keys."""

import argparse
import json
import math
import os
import subprocess
from pathlib import Path

from corpus import read_corpus

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def metrics(path, expected, commit_lengths=None):
    times, spaces, correct = [], [], 0
    with path.open() as replay:
        lines = list(replay)
    for (key, sentence), line in zip(expected.items(), lines, strict=True):
        uid, text, committed, durations, tree = line.rstrip("\n").split("\t")
        values = [int(t) for t in durations.removesuffix(",").split(",")]
        if any(t < 0 for t in values):
            raise ValueError(f"negative key latency: {uid}")
        if commit_lengths is None:
            if uid != key or committed:
                raise ValueError((key, uid, committed))
        else:
            # The probe disables learning for private.*. Never count a failed
            # commit as an unusually fast space or as a successful preedit.
            if uid != "private." + key or text or not committed:
                raise ValueError(f"unexpected commit state: {uid}")
            if len(values) != commit_lengths[key] + 1 or len(values) < 2:
                raise ValueError(f"missing or extra key latency: {uid}")
            spaces.append(values.pop())
            text = committed
        correct += text == sentence
        times.extend(values)
    result = {
        "exact": correct,
        "sentences": len(lines),
        "accuracy": round(correct * 100 / len(lines), 2),
        **latency(times),
    }
    if spaces:
        result["space"] = latency(spaces)
    return result


def latency(durations):
    times = sorted(durations)
    return {
        "keys": len(times),
        "p95_ms": times[math.ceil(len(times) * 0.95) - 1] / 1000,
        "p99_ms": times[math.ceil(len(times) * 0.99) - 1] / 1000,
        "p999_ms": times[math.ceil(len(times) * 0.999) - 1] / 1000,
        "max_ms": times[-1] / 1000,
        "over_50_ms": sum(t > 50000 for t in times),
    }


def recall(path, expected):
    """Plain input only. Separate LM generation, fusion and final choice."""
    queried = lost = hits = top = 0
    for (key, want), line in zip(expected.items(), path.read_text().splitlines(), strict=True):
        uid, codes, proposals, pick, tail, *paths = line.split("\t")
        # Only slots 1..8 participate in ranking. Slot 9 can be picked manually.
        if (uid != key or len(paths) > 9 or len(set(paths)) != len(paths)
                or not 1 <= int(pick) <= min(8, len(paths))):
            raise ValueError(f"invalid snapshots: {uid}")
        hits += want in paths
        if proposals and len(codes) == 2 * len(want):
            first = proposals.split()[0]
            queried += 1
            lost += first not in paths[:8]
            top += first == want
    return dict(proposed=queried, missing_top=lost, correct_proposal=top, in_candidates=hits)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("corpus", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--split", default="eval3", choices=["eval1", "eval2", "eval3", "all"])
    p.add_argument("--stride", type=int, default=1)
    p.add_argument("--layout", default="zrm")
    p.add_argument("--shape", default="zrm")
    group = p.add_mutually_exclusive_group()
    group.add_argument("--pair-only", action="store_true", help="only stock and plain phonoshape")
    group.add_argument("--mixed-only", action="store_true", help="continuous random mixed replay")
    group.add_argument(
        "--mixed-space", action="store_true", help="mixed replay; report space commits separately"
    )
    args = p.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    if args.stride < 1:
        p.error("--stride must be positive")
    corpus = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    rows = [r for r in corpus if args.split in ("all", r["split"])]
    if not rows:
        p.error("no samples in split")
    expected = {r["id"]: r["sentence"] for r in rows[:: args.stride]}
    results = {}
    modes = ("stock", "0") if args.pair_only else ("stock", "0", "1", "2", "random")
    if args.mixed_only or args.mixed_space:
        modes = ("random",)
    for mode in modes:
        suffix = "0" if mode == "stock" else mode
        source = args.corpus / f"{args.layout}-{args.shape}-{suffix}.in"
        batch = []
        commit_lengths = {} if args.mixed_space else None
        for record, row in zip(corpus, source.read_text().splitlines(), strict=True):
            fields = row.split("\t")
            if len(fields) != 5 or fields[:4] != [
                record["id"],
                record["context"],
                args.layout,
                args.shape,
            ]:
                raise ValueError(f"{source}: bad row for id {record['id']}; regenerate corpus")
            if fields[0] in expected:
                if mode == "stock":
                    fields[3] = "-"
                if args.mixed_space:
                    commit_lengths[fields[0]] = len(fields[4])
                    fields[0] = "private." + fields[0]
                    fields[4] += "{space}"
                batch.append("\t".join(fields) + "\n")
        if args.mixed_space:
            mode = "random-space"
        output = args.output / f"{mode}.out"
        env = os.environ.copy()
        env.pop("NOVA_PS_TRACE", None)
        if mode == "0":
            trace = output.with_suffix(".trace").resolve()
            env["NOVA_PS_TRACE"] = str(trace)
        with output.open("w") as out, output.with_suffix(".log").open("w") as log:
            subprocess.run(
                ["bash", str(HERE / "replay.sh")],
                input="".join(batch),
                text=True,
                stdout=out,
                stderr=log,
                check=True,
                env=env,
            )
        results[mode] = metrics(output, expected, commit_lengths)
        if mode == "0":
            results[mode].update(recall(trace, expected))
        print(mode, results[mode], flush=True)
    report = {
        "split": args.split,
        "stride": args.stride,
        "sp": args.layout,
        "aux": args.shape,
        "results": results,
    }
    (args.output / "report.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
