"""Time a single uninterrupted, non-learning phonoshape session on eval0–2."""

import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess
import time

from benchmark import latency
from trial import Codec, HERE, ROOT, environment, read_corpus


def stream():
    codec = Codec("zrm", "zrm")
    rows = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    while True:
        for row in rows:
            if row["split"] not in ("eval0", "eval1", "eval2"):
                continue
            for mode in ("plain", "random"):
                raw = "".join(codec.pieces(row, mode))
                if len(raw) > 256:
                    continue
                yield mode, raw
            yield "edit", "uiys/{bs}/ciys/"


def metrics(lines, cases, keys):
    footprints, wall, cpu = [], [], []
    reviews, retries, uid, ordinal = 0, None, 0, 0
    for line in lines:
        if line.startswith("footprint\t"):
            footprints.append(int(line.split()[2]))
        elif line.startswith("key\t"):
            _, row, index, elapsed, used, review = line.rstrip("\n").split("\t")
            if int(row) == uid + 1:
                uid, ordinal = uid + 1, 0
            ordinal += 1
            if int(row) != uid or int(index) != ordinal or (uid % 2 == 0 and ordinal != 1):
                raise ValueError(f"unexpected key sequence: {row}/{index}")
            reviews += bool(review)
            wall.append(int(elapsed))
            cpu.append(int(used))
        elif line.startswith("ps_tree_retries="):
            retries = int(line.partition("=")[2])
    if retries is None or uid != cases * 2 or len(wall) != keys or not wall:
        raise ValueError("incomplete soak metrics")
    report = dict(reviews=reviews, retries=retries, wall=latency(wall), cpu=latency(cpu))
    if footprints:
        report["footprint_bytes"] = dict(samples=len(footprints), first=footprints[0],
                                         last=footprints[-1], peak=max(footprints))
    return report


def run(out, seconds):
    out.mkdir(parents=True, exist_ok=False)
    counts, errors, keys = Counter(), [], 0
    env = dict(environment(), NOVA_PS_METRICS="1")
    with (out / "metrics.log").open("w") as log, (out / "samples.tsv").open("w") as samples, \
         subprocess.Popen(["bash", str(HERE / "replay.sh")], env=env, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=log, text=True) as proc:
        def send(uid, context, raw):
            proc.stdin.write(f"{uid}\t{context}\tzrm\tzrm\t{raw}\n")
            proc.stdin.flush()
            fields = proc.stdout.readline().rstrip("\n").split("\t")
            if len(fields) != 5 or fields[0] != str(uid):
                raise ValueError(f"invalid response: {uid}")
            _, top, commit, durations, _ = fields
            return top, commit, durations.count(",")

        # Only the first command sets the schema and turns off learning.
        # All subsequent commands keep the actual commit history.
        send("private.start", "", "ni{esc}")
        start = time.monotonic()
        for i, (mode, raw) in enumerate(stream(), 1):
            top, early, n = send(i*2-1, "+", raw)
            _, commit, m = send(i*2, "+", "{space}")
            if early or not top or commit != top or (mode == "edit" and commit != "诗词"):
                errors.append(i)
            counts[mode] += 1
            keys += n+m
            elapsed = time.monotonic()-start
            print(i, mode, round(elapsed, 3), keys, len(errors), sep="\t", file=samples, flush=True)
            if elapsed >= seconds:
                break
        proc.stdin.close()
        if proc.wait() != 0:
            raise RuntimeError("isolated engine failed")
    with (out / "metrics.log").open() as log:
        report = dict(seconds=elapsed, keys=keys, cases=i, modes=counts, faults=errors,
                      **metrics(log, i, keys))
    (out / "soak.json").write_text(json.dumps(report, indent=2)+"\n")
    print(report)
    return bool(errors)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    parser.add_argument("--seconds", type=int, default=1800)
    args = parser.parse_args()
    if args.seconds <= 0:
        parser.error("positive duration required")
    raise SystemExit(run(args.out, args.seconds))
