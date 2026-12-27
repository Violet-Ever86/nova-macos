"""Compare paired, isolated trial.py runs; do not mix with rotating coverage trials."""

import argparse
import json
from pathlib import Path

from trial import LAYOUTS, SHAPES, MODES


def read(folder):
    with (folder / "cases.jsonl").open() as stream:
        data = {}
        for row in map(json.loads, stream):
            key = tuple(row[k] for k in ("sp", "aux", "mode", "id"))
            if key in data:
                raise ValueError(f"duplicate case: {key}")
            data[key] = row
    return data, json.loads((folder / "audit.json").read_text())


def compare(before, after):
    old, baseline = read(before)
    new, audit = read(after)
    ids = {k[-1] for k in old}
    groups = [(sp, aux, mode) for sp in LAYOUTS for aux in SHAPES for mode in MODES]
    expected = {(*group, i) for group in groups + [(s, "-", "stock") for s in LAYOUTS] for i in ids}
    if not ids or set(old) != expected or set(new) != expected:
        raise ValueError("incomplete or unpaired matrix")
    if any((old[k]["target"], old[k]["raw"]) != (new[k]["target"], new[k]["raw"]) for k in old):
        raise ValueError("different target or input")

    def hits(data, sp, aux, mode):
        return sum(data[sp, aux, mode, i]["correct"] for i in ids)

    def results(data):
        return {
            mode: sum(r["correct"] for r in data.values() if r["mode"] == mode)
            for mode in ("stock", *MODES)
        }

    errors = []
    by_layout = []
    for sp in LAYOUTS:
        stock = hits(new, sp, "-", "stock")
        for aux in SHAPES:
            counts = {m: hits(new, sp, aux, m) for m in MODES}
            by_layout.append(dict(sp=sp, aux=aux, **counts))
            for mode in ("plain", "two"):
                if counts[mode] < hits(old, sp, aux, mode):
                    errors.append(f"{sp}/{aux}: {mode} regression")
            if counts["plain"] < stock - 0.01 * len(ids):
                errors.append(f"{sp}/{aux}: below stock")
            if counts["random"] < counts["plain"]:
                errors.append(f"{sp}/{aux}: mixed below plain")
            if counts["force"] != len(ids):
                errors.append(f"{sp}/{aux}: forced output")
    if any(r["faults"] for r in new.values()) or audit["failures"]:
        errors.append("key, commit or constraint fault")
    if not audit["paired"] or audit["plain_loss"] > 0.05 * audit["paired"]:
        errors.append("unstable prefix")
    if any(old[k]["commit"] != new[k]["commit"] for k in old if k[2] == "stock"):
        errors.append("stock commits changed")
    return dict(
        sentences=len(ids),
        before=results(old),
        after=results(new),
        before_audit=baseline,
        after_audit=audit,
        layouts=by_layout,
        errors=errors,
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    report = compare(args.before, args.after)
    (args.after / "quality.json").write_text(json.dumps(report, indent=2) + "\n")
    print(report["before"], report["after"], report["errors"])
    raise SystemExit(int(bool(report["errors"])))
