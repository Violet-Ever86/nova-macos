"""Paired, bounded BPE replays. Do not mix timing runs with other probes."""
import argparse
from collections import defaultdict
import hashlib
import json
import os
from pathlib import Path
import random
import re

from benchmark import latency
from quick import PAIRS, DEV, SPECIAL
from sample_health import counts, summarize
from trial import ROOT, Codec, live_batch, read_corpus


def draw(rows, seeds, excluded):
    # Disjoint domains within a round. Rotate layouts across sentence lengths.
    seen = set(excluded) | {uid for uid,*_ in SPECIAL}
    pool = defaultdict(list)
    for r in rows:
        if r["split"] in DEV and 4 <= len(r["sentence"]) <= 16:
            pool[r["domain"]].append(r)
    for seed in seeds:
        rng = random.Random(seed)
        domains = rng.sample(sorted(pool),len(PAIRS))
        pairs = rng.sample(PAIRS,len(PAIRS))
        for i,(domain,pair) in enumerate(zip(domains,pairs)):
            group = sorted((r for r in pool[domain] if r["id"] not in seen),
                           key=lambda r: (len(r["sentence"]),int(r["id"])))
            if not group:
                raise ValueError("domain exhausted: "+domain)
            j=i%3
            row=rng.choice(group[len(group)*j//3:len(group)*(j+1)//3] or group)
            seen.add(row["id"])
            yield row, pair, seed


def compare(before, after):
    """Never treat different inputs or a missing ordinary tree as a paired result."""
    delta = defaultdict(lambda: dict(wins=0, losses=0, added=0, lost=0,
                                     changed=0, fingerprint=0))
    for a,b in zip(before, after, strict=True):
        for key in ("id","seed","mode","target","sp","aux","raw"):
            if a[key] != b[key]:
                raise ValueError(f"unpaired {key}: {a['id']}")
        mode, target = a["mode"], a["target"]
        d = delta[mode]
        if mode == "stock":
            d["fingerprint"] += a["fingerprint"] != b["fingerprint"]
        d["changed"] += a["text"] != b["text"]
        d["wins"] += a["text"] != target == b["text"]
        d["losses"] += a["text"] == target != b["text"]
        old, new = (target in [r["text"], *r["alts"]] for r in (a,b))
        d["added"] += new and not old
        d["lost"] += old and not new
    return dict(delta)


def run(app, out, model, seeds, exclude, require_bpe, baseline=None):
    os.environ["NOVA_APP"]=str(app.resolve(strict=True))
    out.mkdir(parents=True,exist_ok=False)
    rows=read_corpus(ROOT.parent/"nova-eval/data/nova-eval.tsv")
    excluded={r["id"] for f in exclude for r in json.loads(f.read_text())}
    codecs={pair:Codec(*pair) for pair in PAIRS}
    cases=[]
    def add(row,pair,mode,seed):
        parts=codecs[pair].pieces(row,mode)
        cases.append(dict(id=row["id"],sp=pair[0],aux="-" if mode=="stock" else pair[1],
                          parts=parts,mode=mode,context=row["context"],seed=seed,
                          target=row["sentence"],keys=[*"".join(parts),"{space}"]))
    for row,pair,seed in draw(rows,seeds,excluded):
        for mode in ("stock","plain","random"):
            add(row,pair,mode,seed)
    for pair in PAIRS:
        add(dict(id="0",sentence="今天天气",pinyin="jin tian tian qi",context=""),pair,"force",0)
    results=[]
    times=defaultdict(list)
    log=out/"replay.log"
    with log.open("w") as f:
        for c,states in live_batch(cases,f,matrix=True,model=model):
            codec=codecs.get((c["sp"],c["aux"]))
            r=summarize(c,states,codec)
            r["seed"]=c["seed"]
            if c["mode"]=="stock":
                trace=json.dumps([[s[k] for k in ("raw","top","tree","commit")] for s in states])
                r["fingerprint"]=hashlib.sha256(trace.encode()).hexdigest()
            if c["mode"]=="force":
                if r["text"]!=r["target"]:
                    raise ValueError(("force",c["sp"],c["aux"],r["text"]))
            times[c["mode"]].extend(s["us"] for s in states[:-1])
            results.append(r)
    if len(results)!=len(cases):
        raise ValueError("incomplete replay")
    diagnostics=log.read_text()
    hit=re.search(r"^ps_bpe_queries=(\d+)$",diagnostics,re.M)
    report=dict(seeds=seeds,queries=int(hit[1]) if hit else 0)
    cache=re.search(r"^ps_bpe_hits=(\d+)$",diagnostics,re.M)
    batches=re.search(r"^ps_rank_batches=(\d+)/(\d+)$",diagnostics,re.M)
    if cache:
        report["cached"]=int(cache[1])
    if batches:
        report["rank_batches"],report["ranks"]=map(int,batches.groups())
    for mode,t in times.items():
        report[mode]=dict(**counts(r for r in results if r["mode"]==mode),wall=latency(t))
    (out/"rows.json").write_text(json.dumps(results,ensure_ascii=False,indent=1))
    (out/"summary.json").write_text(json.dumps(report,indent=2))
    if require_bpe and report["queries"]<=report.get("cached",0):
        raise ValueError("no verified BPE proposal")
    if baseline:
        paired = compare(json.loads((baseline/"rows.json").read_text()),results)
        (out/"paired.json").write_text(json.dumps(paired,indent=2))
        if paired["stock"]["fingerprint"]:
            raise ValueError("ordinary key, tree or commit changed")
    print(report)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path)
    parser.add_argument("out",type=Path)
    parser.add_argument("--model",type=Path)
    parser.add_argument("--seeds",type=int,nargs="+",required=True)
    parser.add_argument("--exclude",type=Path,nargs="*",default=[])
    parser.add_argument("--require-bpe",action="store_true")
    parser.add_argument("--baseline",type=Path,help="previous model_health run on the same sample")
    run(**vars(parser.parse_args()))
