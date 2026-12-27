"""Compare trial.py traces at identical syllable boundaries, including mixed input."""

import argparse
from collections import Counter
from itertools import accumulate
import json
from pathlib import Path

from trial import Codec, LAYOUTS, SHAPES, MODES, ROOT, read_corpus


def events(folder, sp, aux):
    with (folder / f"{sp}-{aux}.jsonl").open() as stream:
        yield from map(json.loads, stream)


def transitions(states, parts, target):
    """Map each eligible interval to whether its correct prefix was lost."""
    stops = list(accumulate(map(len, parts)))
    for i, (a, b) in enumerate(zip(stops, stops[1:]), 1):
        prefix = target[:i]
        if states[a - 1]["top"] == prefix and states[b - 1]["top"] == target[: i + 1]:
            yield i, any(not state["top"].startswith(prefix) for state in states[a : b - 1])


def compare(before, after):
    corpus = {r["id"]: r for r in read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")}
    stats = {m: Counter() for m in ("stock", *MODES)}
    ids = set()
    seen = set()
    for sp in LAYOUTS:
        for aux in SHAPES:
            codec = Codec(sp, aux)
            for old, new in zip(events(before, sp, aux), events(after, sp, aux), strict=True):
                uid, mode = old["id"], old["mode"]
                key = (sp, aux, uid, mode)
                if key in seen or (new["id"], new["mode"]) != (uid, mode):
                    raise ValueError(f"unpaired or repeated trace {key}")
                seen.add(key)
                ids.add(uid)
                row = corpus[uid]
                parts = codec.pieces(row, mode)
                keys = [*"".join(parts), "{space}"]
                a, b = old["states"], new["states"]
                if any([s["key"] for s in seq] != keys for seq in (a, b)):
                    raise ValueError(f"unexpected keys {key}")
                tally = stats[mode]
                tally["cases"] += 1
                tally["changed_states"] += sum(x != y for x, y in zip(a, b))
                # Count every boundary as well. A smaller set of correct
                # endpoints must not make the transient loss rate look better.
                stops = list(accumulate(map(len, parts)))
                for i, end in enumerate(stops):
                    prefix = row["sentence"][:i]
                    tally["endpoints"] += 1
                    start = stops[i - 1] if i else 0
                    for label, states in (("old", a), ("new", b)):
                        tally[label + "_correct"] += (
                            states[end - 1]["top"] == row["sentence"][: i + 1]
                        )
                        tally[label + "_lost_keys"] += sum(
                            not state["top"].startswith(prefix) for state in states[start:end]
                        )
                prev, curr = (dict(transitions(s, parts, row["sentence"])) for s in (a, b))
                tally["old_only"] += len(prev.keys() - curr.keys())
                tally["new_only"] += len(curr.keys() - prev.keys())
                for i in prev.keys() & curr.keys():
                    tally["paired"] += 1
                    tally["before"] += prev[i]
                    tally["after"] += curr[i]
                    tally["fixed"] += prev[i] and not curr[i]
                    tally["introduced"] += curr[i] and not prev[i]
    expected = {
        (sp, aux, uid, m)
        for sp in LAYOUTS
        for aux in SHAPES
        for uid in ids
        for m in (*MODES, "stock")
        if m != "stock" or aux == SHAPES[0]
    }
    if not ids or expected != seen:
        raise ValueError("missing or unexpected groups")
    return stats


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument(
        "--strict",
        action="store_true",
        help="performance-only changes: fail on any changed key state in any mode",
    )
    args = parser.parse_args()
    result = compare(args.before, args.after)
    (args.after / "prefix.json").write_text(json.dumps(result, indent=2) + "\n")
    print(result["random"])
    checked = result if args.strict else ("stock",)
    changes = {m: result[m]["changed_states"] for m in checked if result[m]["changed_states"]}
    if changes:
        raise SystemExit(f"changed key states: {changes}")
