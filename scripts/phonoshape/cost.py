"""Compare two bundled engines on identical key streams, in ABBA order."""

import argparse
import json
import os
from pathlib import Path
import subprocess

from benchmark import latency
from trial import HERE, LAYOUTS, SHAPES


def parse(output, metrics, expected):
    wall, cpu, tops, indexes = [], [], [], []
    for (uid, n), row in zip(expected, output.splitlines(), strict=True):
        rid, top, commit, times, _ = row.split("\t")
        values = list(map(int, times.removesuffix(",").split(",")))
        if rid != uid or len(values) != n or not top or commit:
            raise ValueError(f"bad preedit or key count: {uid}")
        tops.append(top)
        wall.extend(values)
        indexes.extend((uid, str(i + 1)) for i in range(n))
    counters = {}
    for line in metrics.splitlines():
        if line.startswith("key\t"):
            _, uid, key, elapsed, used, _ = line.split("\t")
            if (len(cpu) >= len(wall) or (uid, key) != indexes[len(cpu)]
                    or int(elapsed) != wall[len(cpu)] or min(int(used), int(elapsed)) < 0):
                raise ValueError(f"unpaired key metric: {uid}/{key}")
            cpu.append(int(used))
        elif line.startswith(("ps_rank_batches=", "ps_parents=")):
            name, value = line.split("=")
            if value:
                used, total = map(int, value.split("/"))
                if not 0 <= used <= total:
                    raise ValueError(name)
                counters[name] = [used, total]
    if not wall or len(wall) != len(cpu):
        raise ValueError("incomplete metrics")
    return wall, cpu, tops, counters


def run(source, before, after, out, stock=False, pause_ms=0):
    if not 0 <= pause_ms <= 1000:
        raise ValueError("pause must be 0..1000 ms")
    expected, batch = [], []
    seen = set()
    for line in source.read_text().splitlines():
        uid, context, sp, aux, raw = line.split("\t")
        if (uid in seen or not uid.isascii() or not uid.isdecimal() or context == "+"
                or sp not in LAYOUTS or aux not in SHAPES or not 1 <= len(raw) <= 256
                or any(key not in "abcdefghijklmnopqrstuvwxyz;" for key in raw)):
            raise ValueError(f"invalid benchmark row: {uid}")
        if stock and (len(raw) % 2 or ";" in raw and sp not in ("sogou", "mspy")):
            raise ValueError(f"stock comparison requires plain shuangpin: {uid}")
        seen.add(uid)
        expected.append((uid, len(raw)))
        batch.append((uid, context, sp, aux, raw))
    if not batch:
        raise ValueError("empty benchmark")
    out.mkdir(parents=True, exist_ok=False)
    results = {}
    order = [("before", before), ("after", after), ("after", after), ("before", before)]
    for i, (label, app) in enumerate(order):
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("NOVA_PS_") and k != "NOVA_CHECK_PS_STORE"}
        env.update(NOVA_APP=str(app.resolve()), NOVA_PS_BUNDLED="1", NOVA_PS_METRICS="1")
        env["NOVA_PS_PAUSE_MS"] = str(pause_ms)
        ordinary = stock and label == "before"
        keys = "".join("\t".join([uid, ctx, sp, "-" if ordinary else aux, raw]) + "\n"
                       for uid, ctx, sp, aux, raw in batch)
        log = out / f"{i}-{label}.log"
        with log.open("w") as stream:
            proc = subprocess.run(["bash", str(HERE / "replay.sh")], input=keys,
                                  stdout=subprocess.PIPE, stderr=stream, text=True,
                                  check=True, env=env)
        wall, cpu, tops, counters = parse(proc.stdout, log.read_text(), expected)
        group = results.setdefault(label, dict(wall=[], cpu=[], runs=[], tops=tops))
        if group["tops"] != tops:
            raise ValueError(f"non-repeatable endpoint: {label}")
        group["wall"].extend(wall)
        group["cpu"].extend(cpu)
        group["runs"].append(dict(wall=latency(wall), cpu=latency(cpu), **counters))
        print(label, group["runs"][-1], flush=True)
    pairs = zip(expected, results["before"]["tops"], results["after"]["tops"], strict=True)
    changed = [uid for (uid, _), a, b in pairs if a != b]
    for group in results.values():
        del group["tops"]
        for k in ("wall", "cpu"):
            group[k] = latency(group[k])
    report = dict(sentences=len(expected), stock=stock, pause_ms=pause_ms, changed=changed, **results)
    (out / "cost.json").write_text(json.dumps(report, indent=2) + "\n")
    print("changed endpoints", len(changed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--stock", action="store_true", help="use ordinary shuangpin for before")
    parser.add_argument("--pause-ms", type=int, default=0, help="idle time between measured keys, excluded from latency")
    args = parser.parse_args()
    run(**vars(args))
