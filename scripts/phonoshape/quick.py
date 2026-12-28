"""One-shot dev smoke test. Compare identical sentences, not the full Cartesian product."""
import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from itertools import product
import json
import os
from pathlib import Path
import random
import secrets
import time

from trial import Codec, LAYOUTS, ROOT, SHAPES, live_batch, measure, read_corpus

MODES = ("stock", "plain", "random")
PAIRS = list(product(LAYOUTS, SHAPES))
SPECIAL = (
    ("4103", ("zrm", "moqi"), "plain", "fixed"),
    ("2943", ("mspy", "flypy"), "plain", "fixed"),
    ("25", ("zrm", "zrm"), "plain", "edit"),
    ("146", ("mspy", "moqi"), "random", "edit"),
)
DEV = ("eval0", "eval1", "eval2")


def sample(rows, seed=None):
    rng = random.Random(seed)
    reserved = {uid for uid, *_ in SPECIAL}
    groups = defaultdict(list)
    for row in rows:
        if row["split"] in DEV and row["id"] not in reserved:
            groups[row["domain"]].append(row)
    for name, group in groups.items():
        if len(group) < 3:
            raise ValueError(f"not enough development rows for three length bands: {name}")
        group.sort(key=lambda r: (len(r["sentence"]), int(r["id"])))
    # Draw once per disjoint length tercile, before expanding to the three modes.
    for band in range(3):
        for i, name in enumerate(sorted(groups)):
            group = groups[name]
            row = group[rng.randrange(band * len(group) // 3, (band + 1) * len(group) // 3)]
            yield row, PAIRS[(band * len(groups) + i) % len(PAIRS)]


def plan(rows, seed):
    samples = list(sample(rows, seed))
    ids = {r["id"] for r, _ in samples}
    if len(ids) != len(samples) or {p for _, p in samples} != set(PAIRS):
        raise ValueError("duplicate sentences or incomplete layout coverage")
    dev = {r["id"]: r for r in rows if r["split"] in DEV}
    codecs = {p: Codec(*p) for p in PAIRS}
    batches = defaultdict(list)

    def add(row, pair, mode, kind):
        sp, aux = pair
        parts = codecs[pair].pieces(row, mode)
        raw = "".join(parts)
        keys = list(raw)
        if kind == "edit":
            back = len("".join(parts[-2:]))
            left = len("".join(parts[len(parts) // 2:]))
            keys += ["{bs}"] * back + list(raw[-back:]) + ["{left}"] * left
            keys += ["x", "{bs}", "{end}"]
        batches[sp].append(dict(id=row["id"], sp=sp, aux="-" if mode == "stock" else aux,
                                domain=row["domain"], target=row["sentence"], parts=parts,
                                context=row["context"], mode=mode, kind=kind, keys=keys+["{space}"]))

    for row, pair in samples:
        for mode in MODES:
            add(row, pair, mode, "sample")
    for pair in PAIRS:
        add(dict(id="0", sentence="诗词", pinyin="shi ci", context="", domain="slash"),
            pair, "force", "fixed")
    for uid, pair, mode, kind in SPECIAL:
        add(dev[uid], pair, mode, kind)
    for context, target in [("", "使用"), ("写了一首", "诗")]:
        batches["zrm"].append(dict(id="uiys", sp="zrm", aux="zrm", domain="context",
                                    target=target, context=context, mode="plain", kind="fixed",
                                    parts=["ui", "ys"] if not context else ["uiys"],
                                    keys=[*"uiys", "{space}"]))
    return batches, codecs


def check(case, states, codec):
    n = sum(map(len, case["parts"]))
    result = measure(case, states[:n]+states[-1:], codec)
    faults = result["faults"]
    if case["kind"] == "edit":
        if any(s["commit"] for s in states[n:-1]):
            faults.append("early-edit-commit")
        for key in ("raw", "top", "alts"):
            if states[n-1][key] != states[-2][key]:
                faults.append("restore-" + key)
    if case["kind"] == "fixed" and not result["correct"]:
        faults.append("wrong-fixed-output")
    result["keys"] = len(states)
    return result


def run(out, seed=None):
    start = time.monotonic()
    out.mkdir(parents=True, exist_ok=False)
    if seed is None:
        seed = secrets.randbits(32)
    print(f"seed={seed}", flush=True)
    batches, codecs = plan(read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv"), seed)
    selected = [dict(id=c["id"], domain=c["domain"], length=len(c["target"]), sp=sp, aux=c["aux"])
                for sp in LAYOUTS for c in batches[sp] if c["kind"] == "sample" and c["mode"] == "plain"]
    (out / "sample.json").write_text(json.dumps(dict(seed=seed, rows=selected), indent=2)+"\n")

    def replay(sp):
        with (out / (sp + ".log")).open("w") as log:
            return [check(c, states, codecs.get((sp, c["aux"])))
                    for c, states in live_batch(batches[sp], log)]

    with ThreadPoolExecutor(max_workers=4) as pool:
        results = [r for group in pool.map(replay, LAYOUTS) for r in group]
    paired = defaultdict(dict)
    for r in results:
        if r["kind"] == "sample":
            paired[r["id"]][r["mode"]] = r["correct"] and not r["faults"]
    hits = {m: sum(p[m] for p in paired.values()) for m in MODES}
    failures = [r for r in results if r["faults"]]
    summary = dict(seed=seed, seconds=round(time.monotonic()-start, 2), cases=len(results),
                   keys=sum(r["keys"] for r in results), sentences=len(paired),
                   domains=len({r["domain"] for r in results if r["kind"] == "sample"}),
                   combinations=len(PAIRS), hits=hits, faults=len(failures),
                   fixed=sum(r["kind"] == "fixed" for r in results),
                   edits=sum(r["kind"] == "edit" for r in results),
                   wins=[k for k,p in paired.items() if p["plain"] and not p["stock"]],
                   losses=[k for k,p in paired.items() if p["stock"] and not p["plain"]])
    for name, data in (("cases", results), ("summary", summary)):
        (out / (name+".json")).write_text(json.dumps(data, ensure_ascii=False, indent=2)+"\n")
    print(summary)
    return bool(failures)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--seed", type=int, help="repeat a recorded sample on the same corpus")
    args = parser.parse_args()
    os.environ["NOVA_APP"] = str(args.app.resolve(strict=True))
    raise SystemExit(run(args.out, args.seed))
