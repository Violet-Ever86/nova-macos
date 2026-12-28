"""Resumable, isolated macOS phonoshape matrix. No user data or live typing."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
import fcntl
import functools
import gzip
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

from trial import Codec, HERE, LAYOUTS, MODES, ROOT, SHAPES, live_batch, measure, read_corpus
from paired import rewrite_events

SOURCE = ROOT.parent / "nova-eval/data/nova-eval.tsv"
GROUPS = [(s, a, m) for m in MODES for a in SHAPES for s in LAYOUTS] + [
    (s, "-", "stock") for s in LAYOUTS]
CHUNK = 120


def digest(path):
    with path.open("rb") as f:
        h = hashlib.sha256()
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
        return h.hexdigest()


def save(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    tmp.replace(path)


def freeze(folder, app):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    package = app.parents[3] / "smart-phonoshape.novaplugin"
    files = [HERE / name for name in ("campaign.py", "paired.py", "trial.py", "corpus.py",
                                      "replay.sh", "probe.cc")]
    manifest = dict(corpus=digest(SOURCE), plugin=digest(package), chunk=CHUNK,
                    scripts={p.name: digest(p) for p in files},
                    app={str(p.relative_to(app)): digest(p) for p in sorted(app.rglob("*")) if p.is_file()})
    path = folder / "manifest.json"
    if path.exists():
        if json.loads(path.read_text()) != manifest:
            raise ValueError("build, runner or corpus changed; use a fresh run directory")
    else:
        save(path, manifest)
    return manifest


def distance(a, b):
    prev = list(range(len(b)+1))
    for i, x in enumerate(a, 1):
        line = [i]
        for j, y in enumerate(b, 1):
            line.append(min(line[-1]+1, prev[j]+1, prev[j-1]+(x != y)))
        prev = line
    return prev[-1]


def evaluate(case, states, codec):
    # The first preview and the actual retry are different observations.
    first, back, again, done = states[-4:]
    raw, target = "".join(case["parts"]), case["target"]
    result = measure(case, states[:-4] + [again, done], codec)
    faults = set(result["faults"])
    if any(s["commit"] for s in states[:-1]):
        faults.add("early-commit")
    if case["mode"] != "stock" and (first["raw"] != raw or back["raw"] != raw[:-1]):
        faults.add("raw")
    if case["mode"] == "force":
        original = measure(case, states[:-3] + [done], codec)
        if original["bad"]:
            faults.add("force")
    def panel(s):
        return s["raw"], s["top"], s["alts"]
    before = "".join(s["commit"] for s in states)
    counts = Counter(cases=1, keys=len(states), correct=int(before == target and not faults),
                     chars=len(target), errors=distance(target, before), faulty=int(bool(faults)),
                     checks=result["checks"], bad=result["bad"], jumps=len(result["jumps"]),
                     eligible=result["eligible"], back_changed=int(panel(states[-5]) != panel(back)),
                     retry_changed=int(panel(first) != panel(again)))
    counts.update("fault_" + f for f in faults)
    ends, pos, visible = [], 0, False
    for i, part in enumerate(case["parts"], 1):
        pos += len(part)
        s = states[pos-1]
        ends.append(s["top"])
        found = target[:i] in [s["top"], *s["alts"]]
        counts["drops"] += int(visible and not found)
        visible = found
    counts["recalled"] = int(visible)
    for k, _, kind in rewrite_events(ends, target):
        counts[kind] += 1
        if k > 16:
            counts["long_" + kind] += 1
    return dict(id=case["id"], domain=case["domain"], parts=case["parts"],
                target=target, faults=sorted(faults), counts=counts, states=states)


@functools.lru_cache(maxsize=12)
def table(sp, aux):
    return Codec(sp, aux if aux != "-" else SHAPES[0])


def shard(folder, name, group, rows):
    sp, aux, mode = group
    path = folder / (name + ".gz")
    summary = folder / (name + ".json")
    if path.is_file() and summary.is_file():
        saved = json.loads(summary.read_text())
        if (saved["ids"] != [r["id"] for r in rows] or saved["group"] != list(group)
                or saved["sha256"] != digest(path)):
            raise ValueError(f"checkpoint mismatch: {name}")
        return saved["counts"]
    if shutil.disk_usage(folder).free < 5 * 1024**3:
        raise OSError("less than 5 GiB free")
    codec = table(sp, aux)
    cases = []
    for r in rows:
        if r["context"] == "+":
            raise ValueError("reserved probe context")
        parts = codec.pieces(r, mode)
        raw = "".join(parts)
        cases.append(dict(id=r["id"], domain=r["domain"], target=r["sentence"], mode=mode,
                          sp=sp, aux=aux, parts=parts, context=r["context"],
                          keys=[*raw, "{bs}", raw[-1], "{space}"]))
    stats = Counter()
    tmp, log = path.with_suffix(".part"), path.with_suffix(".log")
    with log.open("w") as stream, gzip.open(tmp, "wt", compresslevel=2) as sink:
        for case, states in live_batch(cases, stream, matrix=True):
            item = evaluate(case, states, codec)
            stats.update(item["counts"])
            print(json.dumps(item, ensure_ascii=False, separators=(",", ":")), file=sink)
    if stats["cases"] != len(rows):
        raise ValueError("short replay")
    tmp.replace(path)
    save(summary, dict(group=group, ids=[r["id"] for r in rows], sha256=digest(path), counts=stats))
    log.unlink()
    return stats


def jobs(rows):
    # Interleave domains rather than placing every long case in one shard.
    width = (len(rows)+CHUNK-1)//CHUNK
    for i in range(width):
        for group in GROUPS:
            yield f"{i:03d}-" + "-".join(group), group, rows[i::width]


def run(out, builds, workers, stage):
    out.mkdir(exist_ok=True, parents=True)
    with (out / "running.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        manifests = []
        for label, app in builds:
            dest = out / label
            dest.mkdir(exist_ok=True)
            manifests.append(freeze(dest, app))
        if len(manifests) == 2:
            left, right = manifests
            if left["plugin"] != right["plugin"] or left["scripts"] != right["scripts"]:
                raise ValueError("unpaired build inputs")
            for k in left["app"].keys() | right["app"].keys():
                if (k.startswith(("Contents/Frameworks/", "Contents/SharedSupport/"))
                        and not k.endswith(("/nova_phonoshape.lua", "/nova_ps_decode.lua"))
                        and left["app"].get(k) != right["app"].get(k)):
                    raise ValueError(f"unpaired asset: {k}")
        source = read_corpus(SOURCE)
        if len(source) != 5736 or {r["split"] for r in source} != {f"eval{i}" for i in range(4)}:
            raise ValueError("unexpected evaluation corpus")
        for phase in (["dev"] if stage == "baseline" else ["dev", "blind"]):
            rows = [r for r in source if (r["split"] == "eval3") == (phase == "blind")]
            for label, app in builds:
                os.environ["NOVA_APP"] = str(app)
                table.cache_clear()
                folder = out / label / phase
                folder.mkdir(exist_ok=True)
                goal = len(rows)*len(GROUPS)
                total = Counter()
                start = time.monotonic()
                with ThreadPoolExecutor(max_workers=workers) as executor:
                    todo = {executor.submit(shard, folder, *job): job[0] for job in jobs(rows)}
                    try:
                        for i, f in enumerate(as_completed(todo), 1):
                            total.update(f.result())
                            state = dict(build=label, phase=phase, completed=total["cases"],
                                         target=goal, shards=i, total_shards=len(todo),
                                         elapsed_s=round(time.monotonic()-start, 1))
                            save(out / "progress.json", state)
                            if i == 1 or i % 8 == 0 or i == len(todo):
                                print(time.strftime("%F %T"), label, phase, total["cases"], "/", goal,
                                      "elapsed", state["elapsed_s"], flush=True)
                    except BaseException:
                        for f in todo:
                            f.cancel()
                        raise
                if total["cases"] != goal:
                    raise ValueError("incomplete phase")
                freeze(out / label, app)
                save(out / label / (phase + ".json"), total)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("out", type=Path)
    p.add_argument("--v12", type=Path, required=True)
    p.add_argument("--v13", type=Path)
    p.add_argument("--workers", type=int, choices=range(1, 17), default=8)
    args = p.parse_args()
    builds = [("v12", args.v12.resolve())]
    if args.v13:
        builds.append(("v13", args.v13.resolve()))
    run(args.out, builds, args.workers, "full" if args.v13 else "baseline")
