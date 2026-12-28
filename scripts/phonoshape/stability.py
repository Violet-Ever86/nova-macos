"""Offline paired stability replay. Only developer splits; never capture real typing."""

import argparse
from collections import Counter
from itertools import accumulate
import json
from pathlib import Path

from paired import rewrite_events
from trial import Codec, LAYOUTS, MODES, ROOT, SHAPES, live_batch, measure, read_corpus


def replay(out, split, mode, stride, offset):
    if split not in ("eval0", "eval1", "eval2") or not 0 <= offset < stride:
        raise ValueError("invalid development slice")
    rows = [r for r in read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
            if r["split"] == split][offset::stride]
    if not rows:
        raise ValueError("empty slice")
    codecs, cases = {}, []
    for i, row in enumerate(rows):
        sp, aux = LAYOUTS[i % len(LAYOUTS)], SHAPES[i // len(LAYOUTS) % len(SHAPES)]
        if (sp, aux) not in codecs:
            codecs[sp, aux] = Codec(sp, aux)
        parts = codecs[sp, aux].pieces(row, mode)
        raw = "".join(parts)
        cases.append(dict(id=row["id"], sp=sp, aux=aux, parts=parts, target=row["sentence"],
                          domain=row["domain"], context=row["context"],
                          keys=[*raw, "{bs}", raw[-1], "{space}"]))
    out.mkdir(parents=True, exist_ok=False)
    with (out / "probe.log").open("w") as log, (out / "states.jsonl").open("w") as stream:
        for start in range(0, len(cases), 60):
            for case, states in live_batch(cases[start:start + 60], log):
                # Do not persist context. These traces contain public corpus candidates only.
                del case["context"]
                print(json.dumps(dict(**case, states=states), ensure_ascii=False), file=stream)
    (out / "slice.json").write_text(json.dumps(dict(split=split, mode=mode, stride=stride,
                                                    offset=offset, count=len(cases))))


def inspect(row, mode, codec=None):
    parts, target, states = row["parts"], row["target"], row["states"]
    raw = "".join(parts)
    expected = [*raw, "{bs}", raw[-1], "{space}"]
    if (len(parts) != len(target) or row["keys"] != expected
            or [s["key"] for s in states] != expected):
        raise ValueError(f"bad key sequence: {row['id']}")
    typed = states[:-3]
    back, retried, done = states[-3:]
    original = typed[-1]
    if any(s["commit"] for s in states[:-1]) or back["raw"] != raw[:-1] or retried["raw"] != raw:
        raise ValueError(f"unexpected commit or lost key: {row['id']}")
    # Validate coding constraints and confirmation on the actual retyped final key.
    checked = measure(dict(**row, mode=mode), typed[:-1] + [retried, done], codec)
    if checked["faults"] or original["raw"] != raw:
        raise ValueError(f"bad replay: {row['id']} {checked['faults']}")
    first = measure(dict(**row, mode=mode), typed + [done], codec)
    if mode == "force" and first["bad"]:
        raise ValueError(f"original force violation: {row['id']}")
    offsets = list(accumulate(map(len, parts)))
    stops = [typed[i - 1] for i in offsets]
    ends = [s["top"] for s in stops]
    events = list(rewrite_events(ends, target))
    found = [target[:i] in [s["top"], *s["alts"]] for i, s in enumerate(stops, 1)]
    drops = [k + 1 for k in range(1, len(stops)) if found[k - 1] and not found[k]]

    def panel(s):
        return s["top"], s["alts"]

    counts = Counter(cases=1, keys=len(states), correct=checked["correct"],
                     top=original["top"] == target, recalled=found[-1], drops=len(drops),
                     jumps=len(first["jumps"]), eligible=first["eligible"],
                     checks=checked["checks"], lost=0, corrected=0, other=0,
                     back_changed=panel(back) != panel(typed[-2]),
                     retry_changed=panel(original) != panel(retried))
    counts.update(kind for _, _, kind in events)
    # Measure only rewrites after the 16th completed syllable, not every
    # early change in a sentence that happens to end up long.
    counts["long_cases"] = int(len(parts) > 16)
    counts["long_ends"] = max(0, len(parts) - 16)
    counts.update("long_" + kind for end, _, kind in events if end > 16)
    intervals = {k: any(not s["top"].startswith(target[:k]) for s in typed[i:j - 1])
                 for k, (i, j) in enumerate(zip(offsets, offsets[1:]), 1)
                 if ends[k - 1] == target[:k] and ends[k] == target[:k + 1]}
    return counts, dict(ends=ends, events=events, drops=drops, intervals=intervals,
                        result=done["commit"], recalled=found[-1])


def compare(before, after, mode):
    totals = [Counter(), Counter()]
    seen, codecs, changes = set(), {}, []
    for a, b in zip(before, after, strict=True):
        uid = a["id"]
        if uid in seen or any(a[k] != b[k] for k in ("id", "target", "sp", "aux", "parts", "domain")):
            raise ValueError(f"duplicate or unmatched case: {uid}")
        seen.add(uid)
        key = (a["sp"], a["aux"])
        if mode == "force" and key not in codecs:
            codecs[key] = Codec(*key)
        details = []
        for total, row in zip(totals, (a, b)):
            counts, info = inspect(row, mode, codecs.get(key))
            total.update(counts)
            details.append(info)
        old, new = details
        common = old["intervals"].keys() & new["intervals"].keys()
        # Equal correction totals can hide a lost correction on another sentence.
        # Pair by (endpoint, character, kind), not just the final text.
        shared = set(old["events"]) & set(new["events"])
        shared_drops = set(old["drops"]) & set(new["drops"])
        aligned = len(old["result"]) == len(new["result"]) == len(a["target"])
        for total, info in zip(totals, details):
            total["unique_drops"] += len(info["drops"]) - len(shared_drops)
            total["unique_recalled"] += int(info["recalled"] and old["recalled"] != new["recalled"])
            # Two incorrect commits can still trade correct characters.
            # A different segmentation must not shift all subsequent positions.
            total["aligned_commits"] += int(aligned)
            if aligned:
                total["unique_correct_chars"] += sum(
                    left != right and info["result"][j] == a["target"][j]
                    for j, (left, right) in enumerate(zip(old["result"], new["result"])))
            total["comparable"] += len(common)
            total["paired_jumps"] += sum(info["intervals"][k] for k in common)
            for kind in ("lost", "corrected", "other"):
                total["unique_" + kind] += sum(e[2] == kind for e in set(info["events"]) - shared)
        if old != new:
            changes.append(dict(id=uid, domain=a["domain"], target=a["target"], before=old, after=new))
    if not seen:
        raise ValueError("empty replay")
    gains = [r["id"] for r in changes if r["after"]["result"] == r["target"] != r["before"]["result"]]
    losses = [r["id"] for r in changes if r["before"]["result"] == r["target"] != r["after"]["result"]]
    return dict(mode=mode, before=totals[0], after=totals[1], gains=gains, losses=losses, changes=changes)


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    record = commands.add_parser("record")
    record.add_argument("out", type=Path)
    record.add_argument("--split", choices=["eval0", "eval1", "eval2"], required=True)
    record.add_argument("--mode", choices=MODES, default="plain")
    record.add_argument("--stride", type=int, default=4)
    record.add_argument("--offset", type=int, default=0)
    diff = commands.add_parser("compare")
    diff.add_argument("before", type=Path)
    diff.add_argument("after", type=Path)
    args = parser.parse_args()
    if args.command == "record":
        replay(args.out, args.split, args.mode, args.stride, args.offset)
        return
    meta = json.loads((args.before / "slice.json").read_text())
    if meta != json.loads((args.after / "slice.json").read_text()):
        parser.error("different slices")
    with (args.before / "states.jsonl").open() as a, (args.after / "states.jsonl").open() as b:
        report = compare(map(json.loads, a), map(json.loads, b), meta["mode"])
    if report["before"]["cases"] != meta["count"]:
        parser.error("truncated replay")
    (args.after / "stability.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(report["before"], report["after"])


if __name__ == "__main__":
    main()
