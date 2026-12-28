"""Real per-key trial of the bundled IME using try.py's private.live protocol."""

import argparse
import collections
import json
import os
from pathlib import Path
import random
import re
import subprocess

from corpus import ROOT, load, read_corpus

HERE = Path(__file__).resolve().parent
LAYOUTS = ("zrm", "flypy", "mspy", "sogou")
SHAPES = ("zrm", "flypy", "moqi")
MODES = ("plain", "one", "two", "random", "force")


def environment():
    app = Path(os.environ.get("NOVA_APP", ""))
    if "NOVA_APP" not in os.environ:
        for build in (
            "phonoshape-v5",
            "phonoshape-v4",
            "phonoshape-v3",
            "phonoshape-v2",
            "phonoshape-dev",
        ):
            app = ROOT / ".scratch" / build / "Build/Products/Release/Squirrel.app"
            if app.is_dir():
                break
    if not app.is_dir():
        raise FileNotFoundError(app)
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith("NOVA_PS_") and k != "NOVA_CHECK_PS_STORE"
    }
    return dict(env, NOVA_APP=str(app.resolve()), NOVA_PS_BUNDLED="1")


class Codec:
    def __init__(self, sp, aux):
        root = Path(environment()["NOVA_APP"]) / "Contents/SharedSupport"
        self.keys = {}
        self.aux = load(root / "plugins" / ("aux-" + aux) / "codes.tsv")
        for key, py in load(root / "plugins" / sp / "keys.tsv").items():
            self.keys.setdefault(py, key)
        # Same canonical readings as corpus.py, including zero initials.
        table = (root / "nova_quanpin.txt").read_text().splitlines()
        codes = {f[1]: f[2] for line in table if (f := line.split()) and f[0] == "s"}
        canonical = {codes[py]: key for py, key in self.keys.items() if py in codes}
        for py, code in codes.items():
            if code in canonical:
                self.keys.setdefault(py, canonical[code])

    def pieces(self, row, mode):
        rng = random.Random(int(row["id"]))
        parts = []
        for ch, py in zip(row["sentence"], row["pinyin"].split(), strict=True):
            n = (
                rng.randrange(3)
                if mode == "random"
                else {"stock": 0, "plain": 0, "one": 1, "two": 2, "force": 2}[mode]
            )
            aux = self.aux.get(ch, "").split(",")[0][:n]
            if len(aux) != n:
                raise ValueError(f"missing shape: {ch}, {n}")
            parts.append(self.keys[py] + aux + ("/" if mode == "force" else ""))
        return parts


def sample(per_domain):
    groups = collections.defaultdict(list)
    rows = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    for r in rows:
        if r["split"] == "eval1":
            groups[r["domain"]].append(r)
    selected = []
    for group in groups.values():
        group.sort(key=lambda r: (len(r["sentence"]), int(r["id"])))
        # Evenly spaced quantiles, not cases chosen for their expected results.
        for j in range(per_domain):
            selected.append(group[(2 * j + 1) * len(group) // (2 * per_domain)])
    extra = [
        r
        for group in groups.values()
        for r in group
        if len(r["sentence"]) <= 51 and r not in selected
    ]
    selected.extend(sorted(extra, key=lambda r: -len(r["sentence"]))[:4])
    return selected


def live_batch(cases, log, *, matrix=False, model=None):
    inputs = []
    for item in cases:
        for j, key in enumerate(item["keys"]):
            context = item.get("context", "") if j == 0 else "+"
            inputs.append("\t".join(["private.live", context, item["sp"], item["aux"], key]) + "\n")
    env = environment()
    if model is not None:
        env["NOVA_PS_REPLAY_MODEL"] = str(Path(model).resolve(strict=True))
    r = subprocess.run(
        ["bash", str(HERE / "replay.sh")],
        input="".join(inputs),
        env=dict(env, NOVA_PS_MATRIX="1") if matrix else env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=log,
        check=True,
    )
    responses = r.stdout.rstrip("\n").split("\n")
    if len(responses) != len(inputs):
        raise ValueError(f"{len(responses)} responses, expected {len(inputs)}")
    pos = 0
    for item in cases:
        states = []
        for key in item["keys"]:
            raw, top, commit, alts, *extra = responses[pos].split("\t")
            profile = {}
            if matrix:
                elapsed, tree = extra
                profile["us"] = int(elapsed.removesuffix(","))
                if item["aux"] == "-":
                    profile["tree"] = bytes.fromhex(tree).decode()
            elif extra:
                raise ValueError("unexpected live response")
            states.append(
                dict(
                    key=key,
                    raw=raw,
                    top=top,
                    commit=commit,
                    alts=re.findall(r" [0-9]+\.([^ ]+)", alts),
                    **profile,
                )
            )
            pos += 1
        yield item, states


def measure(case, states, codec):
    target, parts = case["target"], case["parts"]
    shown, done = states[-2:]
    all_text = "".join(s["commit"] for s in states)
    raw = "".join(parts)
    faults = []
    if any(s["commit"] for s in states[:-1]):
        faults.append("early-commit")
    if not shown["top"] or done["commit"] != shown["top"] or done["raw"]:
        faults.append("space")
    if case["mode"] != "stock" and any(s["raw"] != raw[:i] for i, s in enumerate(states[:-1], 1)):
        faults.append("raw")
    stops = []
    at = 0
    for part in parts:
        at += len(part)
        stops.append(at - 1)
    checks = bad = 0
    if case["mode"] == "force":
        for i, end in enumerate(stops):
            state = states[end]
            for candidate in [state["top"], *state["alts"]]:
                checks += 1
                if len(candidate) != i + 1 or any(
                    part[2:-1] not in codec.aux.get(ch, "").split(",")
                    for ch, part in zip(candidate, parts)
                ):
                    bad += 1
        if bad:
            faults.append("force")
    # Both endpoint prefixes correct; report any transient loss inside the next syllable.
    eligible = 0
    jumps = []
    for j, (a, b) in enumerate(zip(stops, stops[1:]), 1):
        if states[a]["top"] != target[:j] or states[b]["top"] != target[: j + 1]:
            continue
        eligible += 1
        for middle in states[a + 1 : b]:
            if not middle["top"].startswith(target[:j]):
                jumps.append([states[a]["top"], middle["raw"], middle["top"], states[b]["top"]])
                break
    return {
        **{k: v for k, v in case.items() if k not in ("context", "keys", "parts")},
        "raw": raw,
        "top": shown["top"],
        "commit": all_text,
        "keys": len(states),
        "correct": all_text == target,
        "in_menu": target in [shown["top"], *shown["alts"]],
        "faults": faults,
        "checks": checks,
        "bad": bad,
        "eligible": eligible,
        "jumps": jumps,
    }


def coverage():
    """Each corpus id once. Rotate the 48 conditions within and across domains."""
    rows = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    combinations = [(sp, aux, mode) for sp in LAYOUTS for aux in SHAPES for mode in MODES[:-1]]
    random.Random(137).shuffle(combinations)
    result = collections.defaultdict(list)
    for i, row in enumerate(sorted(rows, key=lambda r: (r["domain"], r["split"], int(r["id"])))):
        result[combinations[i % len(combinations)]].append(row)
    return result


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    group = p.add_mutually_exclusive_group()
    group.add_argument("--per-domain", type=int, default=2, choices=range(1, 60))
    group.add_argument(
        "--coverage", action="store_true", help="assign each sentence once across the 48 conditions"
    )
    args = p.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    corpus = sample(args.per_domain) if not args.coverage else []
    assignments = coverage() if args.coverage else {}
    visited = set()
    with (args.out / "cases.jsonl").open("w") as results, (args.out / "replay.log").open(
        "w"
    ) as log:
        for sp in LAYOUTS:
            for aux in SHAPES:
                codec = Codec(sp, aux)
                batch = []
                modes = (
                    MODES[:-1]
                    if args.coverage
                    else (("stock",) if aux == SHAPES[0] else ()) + MODES
                )
                for mode in modes:
                    for row in assignments.get((sp, aux, mode), corpus):
                        if args.coverage and row["id"] in visited:
                            raise ValueError("repeated id")
                        visited.add(row["id"])
                        parts = codec.pieces(row, mode)
                        if sum(map(len, parts)) > 256:
                            raise ValueError("exceeds engine input limit: " + row["id"])
                        batch.append(
                            dict(
                                id=row["id"],
                                domain=row["domain"],
                                mode=mode,
                                sp=sp,
                                aux="-" if mode == "stock" else aux,
                                parts=parts,
                                target=row["sentence"],
                                context=row["context"],
                                keys=list("".join(parts)) + ["{space}"],
                            )
                        )
                with (args.out / f"{sp}-{aux}.jsonl").open("w") as trace:
                    for item, states in live_batch(batch, log):
                        score = measure(item, states, codec)
                        print(json.dumps(score, ensure_ascii=False), file=results)
                        print(
                            json.dumps(
                                dict(id=item["id"], mode=item["mode"], states=states),
                                ensure_ascii=False,
                            ),
                            file=trace,
                        )
                results.flush()
                print(sp, aux, len(batch), "completed", flush=True)
    if args.coverage and len(visited) != sum(map(len, assignments.values())):
        raise ValueError("incomplete coverage")


if __name__ == "__main__":
    main()
