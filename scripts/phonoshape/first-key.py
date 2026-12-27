"""Interleave fresh processes; measure the same first key without model warm-up."""

import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess

HERE = Path(__file__).resolve().parent


def measure(app, log):
    env = {k: v for k, v in os.environ.items() if not k.startswith("NOVA_PS_")}
    env.pop("NOVA_CHECK_PS_STORE", None)
    result = subprocess.run(
        ["bash", str(HERE / "replay.sh")],
        text=True,
        input="1\t\tzrm\tzrm\tn\n",
        env=dict(env, NOVA_APP=str(app.resolve()), NOVA_PS_BUNDLED="1"),
        check=True,
        stdout=subprocess.PIPE,
        stderr=log,
    )
    uid, top, commit, timings, _ = result.stdout.rstrip("\n").split("\t")
    if uid != "1" or top != "n" or commit or timings.count(",") != 1:
        raise ValueError(f"unexpected cold replay: {result.stdout!r}")
    return int(timings.rstrip(",")) / 1000


def main():
    parser = argparse.ArgumentParser()
    for key in ("before", "after", "out"):
        parser.add_argument(key, type=Path)
    parser.add_argument("--pairs", type=int, default=6)
    args = parser.parse_args()
    if args.pairs < 2 or args.pairs % 2:
        parser.error("use a positive even pair count for balanced ordering")
    args.out.mkdir(parents=True, exist_ok=True)
    samples = dict(before=[], after=[])
    with (args.out / "first.log").open("w") as log:
        for i in range(args.pairs):
            order = ("before", "after") if i % 2 == 0 else ("after", "before")
            for name in order:
                samples[name].append(measure(getattr(args, name), log))
    result = {
        "samples_ms": samples,
        "median_ms": {k: statistics.median(v) for k, v in samples.items()},
    }
    (args.out / "first.json").write_text(json.dumps(result, indent=2) + "\n")
    print(result["median_ms"])


if __name__ == "__main__":
    main()
