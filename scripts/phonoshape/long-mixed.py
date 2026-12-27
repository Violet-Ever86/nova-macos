"""Replay each long development sentence once with rotating mixed layouts."""

import argparse
from itertools import product
import json
from pathlib import Path

from trial import Codec, LAYOUTS, SHAPES, ROOT, live_batch, measure, read_corpus


def assignments():
    rows = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    rows = [
        r for r in rows if r["split"] in ("eval0", "eval1", "eval2") and len(r["sentence"]) >= 25
    ]
    layouts = list(product(LAYOUTS, SHAPES))
    for i, row in enumerate(sorted(rows, key=lambda r: (-len(r["sentence"]), int(r["id"])))):
        yield (*layouts[i % len(layouts)], row)


def compare(before, after):
    def records(folder):
        with (folder / "cases.jsonl").open() as stream:
            yield from map(json.loads, stream)

    def counts(row, common):
        return dict(
            correct=int(row["correct"]),
            endpoints=sum(row["endpoints"]),
            lost_keys=sum(row["dropped"]),
            jumps=sum(bool(row["dropped"][i]) for i in common),
        )

    report = dict(cases=0, syllables=0, keys=0, common=0, before={}, after={}, gained=[], lost=[])
    for (sp, aux, row), a, b in zip(assignments(), records(before), records(after), strict=True):
        size = len(row["sentence"])
        for entry in (a, b):
            if (
                (entry["id"], entry["sp"], entry["aux"], entry["target"])
                != (row["id"], sp, aux, row["sentence"])
                or entry["mode"] != "random"
                or entry["faults"]
            ):
                raise ValueError(f"invalid case {row['id']}")
            if len(entry["endpoints"]) != size or len(entry["dropped"]) != size:
                raise ValueError("missing syllable")
        if a["raw"] != b["raw"] or a["keys"] != b["keys"]:
            raise ValueError("different keys")
        # At shared correct endpoints, a loss cannot be in the final key.
        common = [
            i
            for i in range(1, size)
            if all(r["endpoints"][i - 1] and r["endpoints"][i] for r in (a, b))
        ]
        report["common"] += len(common)
        report["cases"] += 1
        report["syllables"] += size
        report["keys"] += len(a["raw"])
        for name, entry in (("before", a), ("after", b)):
            for field, n in counts(entry, common).items():
                report[name][field] = report[name].get(field, 0) + n
        if a["correct"] != b["correct"]:
            report["gained" if b["correct"] else "lost"].append(row["id"])
    if not report["cases"] or not report["common"]:
        raise ValueError("empty paired trial")
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    parser.add_argument("--compare", type=Path, metavar="BEFORE", help="compare existing runs")
    args = parser.parse_args()
    out = args.out
    if args.compare:
        report = compare(args.compare, out)
        (out / "paired.json").write_text(json.dumps(report, indent=2) + "\n")
        print(report)
        return
    out.mkdir(parents=True, exist_ok=True)
    codecs = {(sp, aux): Codec(sp, aux) for sp, aux in product(LAYOUTS, SHAPES)}
    batch = []
    for sp, aux, row in assignments():
        parts = codecs[sp, aux].pieces(row, "random")
        raw = "".join(parts)
        if len(raw) > 256:
            raise ValueError("overlength input: " + row["id"])
        batch.append(
            dict(
                sp=sp,
                aux=aux,
                mode="random",
                id=row["id"],
                target=row["sentence"],
                context=row["context"],
                parts=parts,
                keys=[*raw, "{space}"],
            )
        )
    if not batch:
        raise ValueError("empty long-sentence corpus")
    errors = 0
    with (out / "replay.log").open("w") as log, (out / "cases.jsonl").open("w") as sink:
        for item, states in live_batch(batch, log):
            row = measure(item, states, codecs[item["sp"], item["aux"]])
            errors += bool(row["faults"])
            position = 0
            endpoints, dropped = [], []
            for i, part in enumerate(item["parts"]):
                end = position + len(part)
                prefix = item["target"][:i]
                dropped.append(sum(not s["top"].startswith(prefix) for s in states[position:end]))
                endpoints.append(states[end - 1]["top"] == item["target"][: i + 1])
                position = end
            row.update(endpoints=endpoints, dropped=dropped)
            print(json.dumps(row, ensure_ascii=False), file=sink)
    print(len(batch), "long mixed cases,", errors, "key or commit faults")
    raise SystemExit(int(bool(errors)))


if __name__ == "__main__":
    main()
