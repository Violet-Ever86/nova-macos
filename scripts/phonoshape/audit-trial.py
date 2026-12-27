"""Check the paired trial's saved key events without running inference a second time."""

import argparse
from collections import Counter
import json
from pathlib import Path

from trial import Codec, LAYOUTS, SHAPES, MODES, environment
from corpus import load


def events(path):
    with path.open() as f:
        for line in f:
            yield json.loads(line)


def transitions(states, target):
    # Both endpoints must be correct in each engine. The only intermediate key is
    # the next initial. Count an empty top as loss, but allow extra predictions.
    for j in range(1, len(target)):
        first, mid, last = states[j * 2 - 1 : j * 2 + 2]
        if first["top"] == target[:j] and last["top"] == target[: j + 1]:
            yield j, not mid["top"].startswith(first["top"])


def audit(out):
    root = Path(environment()["NOVA_APP"]) / "Contents/SharedSupport"
    codes = {
        f[1]: f[2]
        for line in (root / "nova_quanpin.txt").read_text().splitlines()
        if (f := line.split()) and f[0] == "s"
    }
    chars = {}
    with (root / "nova_aux/phonoshape.lex").open() as lex:
        for line in lex:
            code, _, tail = line.rstrip().partition("\t")
            if len(code) == 2:
                chars[code] = {item.rsplit(":", 1)[0] for item in tail.split("\t")}
    data = {(r["sp"], r["aux"], r["mode"], r["id"]): r for r in events(out / "cases.jsonl")}
    ids = {k[-1] for k in data}
    if not ids or len(data) != len(ids) * len(LAYOUTS) * (1 + len(SHAPES) * len(MODES)):
        raise ValueError("missing cases")
    counts = Counter()
    failures = []
    for sp in LAYOUTS:
        readings = load(root / "plugins" / sp / "keys.tsv")
        baseline = {}
        for aux in SHAPES:
            codec = Codec(sp, aux)
            seen = set()
            for trace in events(out / f"{sp}-{aux}.jsonl"):
                mode, uid, states = trace["mode"], trace["id"], trace["states"]
                case = data[sp, "-" if mode == "stock" else aux, mode, uid]
                if (mode, uid) in seen or [s["key"] for s in states] != [*case["raw"], "{space}"]:
                    raise ValueError(("wrong trace", sp, aux, mode, uid))
                seen.add((mode, uid))
                if mode == "stock":
                    baseline[uid] = (case["raw"], dict(transitions(states, case["target"])))
                if mode == "plain":
                    raw, stock = baseline[uid]
                    if raw != case["raw"]:
                        raise ValueError("unpaired trial")
                    for j, lost in transitions(states, case["target"]):
                        if j in stock:
                            counts["paired"] += 1
                            counts["stock_loss"] += stock[j]
                            counts["plain_loss"] += lost
                            counts["both_loss"] += lost and stock[j]
                if mode != "force":
                    continue
                allowed = []
                for i, state in enumerate(states):
                    if state["key"] == "/":
                        part = case["raw"][i - 4 : i]
                        valid = {
                            c
                            for c in chars[codes[readings[part[:2]]]]
                            if part[2:] in codec.aux.get(c, "").split(",")
                        }
                        allowed.append(valid)
                        counts["slashes"] += 1
                    if not allowed:
                        continue
                    panel = (
                        [state["top"], *state["alts"]]
                        if state["key"] != "{space}"
                        else [state["commit"]]
                    )
                    for text in panel:
                        counts["candidates"] += 1
                        if len(text) < len(allowed) or any(
                            ch not in v for ch, v in zip(text, allowed)
                        ):
                            failures.append([sp, aux, uid, i, case["raw"][: i + 1], text])
            if len(seen) != len(ids) * (len(MODES) + (aux == SHAPES[0])):
                raise ValueError(("missing trace", sp, aux))
    if not all(counts[k] for k in ("paired", "slashes", "candidates")):
        raise ValueError("empty test")
    return dict(**counts, failures=failures)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    result = audit(args.out)
    (args.out / "audit.json").write_text(json.dumps(result, ensure_ascii=False) + "\n")
    errors = result.pop("failures")
    print(result, len(errors), "constraint violations", errors[:3])
    raise SystemExit(int(bool(errors)))
