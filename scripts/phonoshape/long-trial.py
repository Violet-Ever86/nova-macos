"""Exercise long compositions, including retyping and edits away from the tail."""

import argparse
import json
from pathlib import Path

from trial import Codec, LAYOUTS, SHAPES, ROOT, live_batch, measure, read_corpus


def batch():
    data = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    rows = sorted(
        (r for r in data if r["split"] == "eval0" and len(r["sentence"]) >= 25),
        key=lambda r: (-len(r["sentence"]), int(r["id"])),
    )
    for i, sp in enumerate(LAYOUTS):
        for j, aux in enumerate(SHAPES):
            codec = Codec(sp, aux)
            row = rows[i * len(SHAPES) + j]
            for mode in ("plain", "random", "force"):
                parts = codec.pieces(row, mode)
                raw = "".join(parts)
                assert len(raw) < 256
                # Restore two syllables from the tail. Then insert a wrong key
                # midway and remove it, leaving every original delimiter intact.
                back = len(parts[-1] + parts[-2])
                left = len("".join(parts[len(parts) // 2 :]))
                keys = [
                    *raw,
                    *(["{bs}"] * back),
                    *raw[-back:],
                    *(["{left}"] * left),
                    "x",
                    "{bs}",
                    "{end}",
                    "{space}",
                ]
                yield dict(
                    id=row["id"],
                    context=row["context"],
                    sp=sp,
                    aux=aux,
                    mode=mode,
                    target=row["sentence"],
                    parts=parts,
                    keys=keys,
                    back=back,
                )


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    folder = p.parse_args().out
    folder.mkdir(parents=True, exist_ok=True)
    codecs = {}
    failed = 0
    with (folder / "replay.log").open("w") as log, (folder / "long.jsonl").open("w") as sink:
        for case, states in live_batch(list(batch()), log):
            key = case["sp"], case["aux"]
            if key not in codecs:
                codecs[key] = Codec(*key)
            n = len("".join(case["parts"]))
            result = measure(case, states[:n] + [states[-1]], codecs[key])
            faults = result["faults"]
            if any(s["commit"] for s in states[n:-1]):
                faults.append("edit-commit")

            def panel(s):
                return (s["raw"], s["top"], s["alts"])

            for i in range(2 * case["back"]):
                original = n - 1 - case["back"] + abs(case["back"] - 1 - i)
                if panel(states[original]) != panel(states[n + i]):
                    faults.append("tail-restore")
                    break
            if panel(states[n - 1]) != panel(states[-2]):
                faults.append("middle-restore")
            result["keys"] = len(states)
            result["restored"] = states[-2]["top"]
            if faults:
                result["states"] = states
                failed += 1
            print(json.dumps(result, ensure_ascii=False), file=sink, flush=True)
    print(failed, "long replay failures")
    raise SystemExit(int(bool(failed)))


if __name__ == "__main__":
    main()
