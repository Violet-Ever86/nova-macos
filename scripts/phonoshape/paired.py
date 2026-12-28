"""Compare complete shuangpin commits in two isolated sessions, rotating layouts."""

import argparse
import json
from collections import Counter
from pathlib import Path

from trial import Codec, LAYOUTS, ROOT, SHAPES, live_batch, measure, read_corpus


def replay(rows, mode, folder):
    batch, codecs = [], {}
    for i, row in enumerate(rows):
        sp = LAYOUTS[i % len(LAYOUTS)]
        aux = SHAPES[(i // len(LAYOUTS)) % len(SHAPES)]
        if (sp, aux) not in codecs:
            codecs[sp, aux] = Codec(sp, aux)
        parts = codecs[sp, aux].pieces(row, mode)
        if any(len(part) != 2 for part in parts):
            raise ValueError(f"not complete shuangpin: {row['id']}")
        batch.append(dict(id=row["id"], sp=sp, aux="-" if mode == "stock" else aux,
                          mode=mode, parts=parts, context=row["context"], target=row["sentence"],
                          keys=[*"".join(parts), "{space}"]))
    with (folder / f"{mode}.log").open("w") as log:
        for case, states in live_batch(batch, log):
            # measure only consults the auxiliary table in force mode.
            result = measure(case, states, None)
            if result["faults"]:
                raise ValueError(f"{mode}/{case['id']}: {result['faults']}")
            yield dict(id=case["id"], sp=case["sp"], aux=case["aux"], raw=result["raw"],
                       target=case["target"], result=result["commit"],
                       ends=[s["top"] for s in states[1:-1:2]])


def stable_rewrites(rows):
    """Count character changes after three matching, aligned full syllable endpoints."""
    counts = Counter(lost=0, corrected=0, other=0)
    for row in rows:
        ends, target = row["ends"], row["target"]
        for k in range(3, len(ends)):
            if any(len(ends[i]) != i + 1 for i in range(k - 3, k + 1)):
                continue  # A different segmentation is not a character rewrite.
            for j, old in enumerate(ends[k - 3]):
                new = ends[k][j]
                if old != new and old == ends[k - 2][j] == ends[k - 1][j]:
                    counts["lost" if old == target[j] else "corrected" if new == target[j] else "other"] += 1
    return counts


def compare(stock, plain):
    seen, changes = set(), []
    stats = {sp: Counter() for sp in LAYOUTS}
    for a, b in zip(stock, plain, strict=True):
        uid = a["id"]
        if uid in seen or any(a[k] != b[k] for k in ("id", "sp", "raw", "target")):
            raise ValueError(f"repeated or unpaired case: {uid}")
        seen.add(uid)
        target = a["target"]
        if (not target or len(a["raw"]) != 2 * len(target)
                or a["aux"] != "-" or b["aux"] not in SHAPES
                or any(len(r["ends"]) != len(target) or not r["result"]
                       or r["ends"][-1] != r["result"] for r in (a, b))):
            raise ValueError(f"bad endpoint or commit: {uid}")
        old, new = a["result"] == target, b["result"] == target
        counts = stats[a["sp"]]
        counts["cases"] += 1
        counts["stock"] += old
        counts["plain"] += new
        if old and new:
            counts["both"] += 1
            counts["different_prefix"] += a["ends"] != b["ends"]
        elif old != new:
            kind = "gain" if new else "loss"
            counts[kind] += 1
            changes.append(dict(kind=kind, id=uid, sp=b["sp"], aux=b["aux"],
                                raw=b["raw"], target=target, stock=a["result"], plain=b["result"]))
        else:
            counts["neither"] += 1
    if not seen:
        raise ValueError("no cases")
    total = Counter()
    for counts in stats.values():
        total.update(counts)
    return dict(total=total, layouts=stats, changes=changes)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    parser.add_argument("--split", choices=["eval0", "eval1", "eval2"], default="eval2")
    parser.add_argument("--stride", type=int, default=4)
    args = parser.parse_args()
    if args.stride < 1:
        parser.error("stride must be positive")
    rows = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    rows = [r for r in rows if r["split"] == args.split][::args.stride]
    args.out.mkdir(parents=True, exist_ok=False)
    results = []
    for mode in ("stock", "plain"):
        data = list(replay(rows, mode, args.out))
        if [r["id"] for r in data] != [r["id"] for r in rows]:
            raise ValueError(f"incomplete replay: {mode}")
        with (args.out / f"{mode}.jsonl").open("w") as out:
            for item in data:
                print(json.dumps(item, ensure_ascii=False), file=out)
        results.append(data)
    report = compare(*results)
    report.update(split=args.split, stride=args.stride,
                  stable_rewrites={mode: stable_rewrites(rows)
                                   for mode, rows in zip(("stock", "plain"), results)})
    (args.out / "paired.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(dict(report["total"]))


if __name__ == "__main__":
    main()
