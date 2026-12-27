"""Render deterministic evaluation streams. Keep the original eval0..3 boundaries."""

import argparse
import csv
import random
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read_corpus(path):
    # nova-eval TSV is unquoted: a leading " is literal editor context.
    with path.open(encoding="utf8") as f:
        rows = list(csv.DictReader(f, delimiter="\t", quoting=csv.QUOTE_NONE))
    if not rows or any(None in r or None in r.values() for r in rows):
        raise ValueError(f"malformed TSV: {path}")
    if len({r["id"] for r in rows}) != len(rows):
        raise ValueError(f"duplicate ids: {path}")
    return rows


def load(path):
    with path.open(encoding="utf8") as f:
        return dict(
            line.rstrip().split("\t") for line in f if line.strip() and not line.startswith("#")
        )


def render(row, keys, aux, mode):
    rng = random.Random(int(row["id"]))
    result = []
    for ch, py in zip(row["sentence"], row["pinyin"].split(), strict=True):
        code = keys.get(py)
        if not code:
            raise ValueError(f"missing syllable: {py}")
        n = rng.randrange(3) if mode == "random" else int(mode)
        result.append(code + aux.get(ch, "").split(",")[0][:n])
    return "".join(result)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("output", type=Path)
    ap.add_argument(
        "--plugins",
        type=Path,
        default=ROOT
        / "build-release/Build/Products/Release/Squirrel.app/Contents/SharedSupport/plugins",
    )
    ap.add_argument("--matrix", action="store_true")
    args = ap.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    rows = read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")
    zrm = {
        p[1]: p[2]
        for p in (
            r.split() for r in (ROOT / "nova-schema/nova_quanpin.txt").read_text().splitlines()
        )
        if p and p[0] == "s"
    }
    for sp in (["zrm", "flypy", "mspy", "sogou"] if args.matrix else ["zrm"]):
        keys = {}
        for key, py in load(args.plugins / sp / "keys.tsv").items():
            keys.setdefault(py, key)
            if py in zrm:
                keys.setdefault(("canonical", zrm[py]), key)
        for py, code in zrm.items():
            if ("canonical", code) in keys:
                keys.setdefault(py, keys["canonical", code])
        for kind in (["zrm", "flypy", "moqi"] if args.matrix else ["zrm"]):
            aux = load(args.plugins / ("aux-" + kind) / "codes.tsv")
            for mode in ("0", "1", "2", "random"):
                with (args.output / f"{sp}-{kind}-{mode}.in").open("w") as out:
                    for row in rows:
                        raw = render(row, keys, aux, mode)
                        print(row["id"], row["context"], sp, kind, raw, sep="\t", file=out)
