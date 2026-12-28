"""Small paired dev trials. Freeze the baseline's correction keys, never infer them from the challenger."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from itertools import accumulate
import json
import os
from pathlib import Path

from paired import rewrite_events
from quick import PAIRS, sample
from trial import Codec, ROOT, live_batch, measure, read_corpus


def select(rows, seeds, exclude=()):
    # Keep the first occurrence across rounds; no overlap with development when testing new seeds.
    seen = set(exclude)
    for seed in seeds:
        for row, pair in sample(rows, seed):
            if row["id"] not in seen:
                yield row, pair
                seen.add(row["id"])


def insert_keys(parts):
    """Edit from the right so earlier unedited syllable offsets stay valid."""
    raw = "".join(p[:2] for p in parts)
    keys, cursor = list(raw), len(raw)
    for i in range(len(parts)-1, -1, -1):
        suffix = parts[i][2:]
        if suffix:
            at = 2*(i+1)
            keys.extend(["{left}"]*(cursor-at))
            keys.extend(suffix)
            cursor = at+len(suffix)
    return keys+["{end}", "{space}"]


def summarize(case, states, codec):
    if case["mode"] == "insert":
        shown, done = states[-2:]
        raw = "".join(case["parts"])
        at = len(case["parts"])*2-1
        if (any(s["commit"] for s in states[:-1]) or shown["raw"] != raw
                or not shown["top"] or done["commit"] != shown["top"] or done["raw"]
                or states[at]["raw"] != "".join(p[:2] for p in case["parts"])):
            raise ValueError(("insert",case["id"],raw,shown,done))
        return dict(id=case["id"], sp=case["sp"], aux=case["aux"], mode=case["mode"],
                    raw=raw, target=case["target"], text=done["commit"], events=[],
                    before_edit=states[at]["top"], ends=[], alts=shown["alts"], jumps=0)
    result = measure(case, states, codec)
    raw = result["raw"]
    if result["faults"]:
        raise ValueError((case["id"], raw, result["faults"]))
    ends = [states[n-1]["top"] for n in accumulate(map(len, case["parts"]))]
    events = list(rewrite_events(ends, case["target"]))
    # Keep endpoint text and evidence, not editor context or the full event stream.
    return dict(id=case["id"], sp=case["sp"], aux=case["aux"], mode=case["mode"],
                raw=raw, target=case["target"], text=result["commit"], events=events,
                ends=ends, alts=states[-2]["alts"], jumps=len(result["jumps"]))


def correction_parts(parts, target, original, shape):
    if len(original) != len(target):
        return None
    return [p if a == b else p+s[2]+"/"
            for p, a, b, s in zip(parts, original, target, shape, strict=True)]


def counts(records):
    stats = Counter(cases=0, correct=0, lost=0, corrected=0, still_wrong=0)
    for row in records:
        target, text = row["target"], row["text"]
        stats.update(cases=1, correct=int(text == target), jumps=row["jumps"],
                     in_menu=int(target in [text, *row["alts"]]))
        for _, j, kind in row["events"]:
            stats[kind] += 1
            if kind == "lost" and text[j-1:j] != target[j-1]:
                stats["still_wrong"] += 1
        if "original" in row:
            original = row["original"]
            stats["targets"] += sum(a != b for a,b in zip(original,target,strict=True))
            if len(text) != len(target):
                stats["unaligned"] += 1
                continue
            for a,b,c in zip(original,target,text,strict=True):
                stats["fixed"] += int(a != b and b == c)
                stats["collateral"] += int(a == b and b != c)
    return stats


def replay(cases, codecs, out, label):
    def batch(i):
        with (out / f"{label}-{i}.log").open("w") as log:
            return [summarize(c, states, codecs.get((c["sp"], c["aux"])))
                    for c,states in live_batch(cases[i::4],log)]
    with ThreadPoolExecutor(max_workers=4) as pool:
        records = [r for part in pool.map(batch, range(min(4,len(cases)))) for r in part]
    if len(records) != len(cases):
        raise ValueError("short replay")
    return records


def run(out, seeds, modes, baseline=None, exclude=()):
    out.mkdir(parents=True, exist_ok=False)
    rows = read_corpus(ROOT.parent/"nova-eval/data/nova-eval.tsv")
    samples = list(select(rows, seeds, exclude))
    codecs = {p: Codec(*p) for p in PAIRS}
    def make(row, pair, mode, parts):
        return dict(id=row["id"], sp=pair[0], aux="-" if mode=="stock" else pair[1],
                    context=row["context"], target=row["sentence"], parts=parts, mode=mode,
                    keys=[*"".join(parts), "{space}"])
    cases = [make(row,pair,m,codecs[pair].pieces(row,m)) for row,pair in samples for m in modes]
    results = replay(cases,codecs,out,"main")
    source = json.loads((baseline/"rows.json").read_text()) if baseline else results
    plain = {r["id"]:r for r in source if r["mode"]=="plain"}
    if set(plain) != {r["id"] for r,_ in samples}:
        raise ValueError("unpaired sample")
    corrections, skipped = [], []
    for row,pair in samples:
        before = plain[row["id"]]
        codec = codecs[pair]
        parts = codec.pieces(row, "plain")
        if (before["sp"],before["aux"],before["raw"],before["target"]) != (*pair,"".join(parts),row["sentence"]):
            raise ValueError("unpaired layout, input or target")
        if before["text"] == row["sentence"]:
            continue
        fixed = correction_parts(parts,row["sentence"],before["text"],codec.pieces(row,"one"))
        if fixed is None:
            skipped.append(row["id"])
        else:
            corrections.append(make(row,pair,"repair",fixed))
            edit = make(row,pair,"insert",fixed)
            edit["keys"] = insert_keys(fixed)
            corrections.append(edit)
    for r in replay(corrections,codecs,out,"repair"):
        r["original"] = plain[r["id"]]["text"]
        results.append(r)
    groups = defaultdict(list)
    for r in results:
        groups[r["mode"]].append(r)
    summary = dict(seeds=seeds, skipped=skipped, **{k:counts(v) for k,v in groups.items()})
    for name,obj in [("rows",results),("summary",summary)]:
        (out/(name+".json")).write_text(json.dumps(obj,ensure_ascii=False,indent=1)+"\n")
    print(summary)


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("app",type=Path)
    p.add_argument("out",type=Path)
    p.add_argument("--seeds",nargs="+",type=int,required=True)
    p.add_argument("--baseline",type=Path)
    p.add_argument("--exclude",type=Path,help="previous rows.json to exclude")
    p.add_argument("--modes",nargs="*",choices=["plain","random","stock"],default=["plain","random"])
    a=p.parse_args()
    os.environ["NOVA_APP"]=str(a.app.resolve(strict=True))
    exclude={r["id"] for r in json.loads(a.exclude.read_text())} if a.exclude else set()
    run(a.out,a.seeds,a.modes,a.baseline,exclude)
