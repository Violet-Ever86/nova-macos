"""Attribute misses on numeric corpus replays. Never log context or typed text."""

import argparse
from collections import Counter
import json
from pathlib import Path

from corpus import ROOT, read_corpus


def position(options, want):
    return options.index(want) + 1 if want in options else None


def diagnose(expected, beams, traces, outputs):
    """Separate dictionary pruning, model recall, snapshot selection and ranking."""
    rows = []
    for (uid, want), beam, trace, output in zip(expected.items(), beams, traces, outputs, strict=True):
        bid, wide, narrow = beam.rstrip("\n").split("\t")
        tid, codes, proposals, pick, tail, *paths = trace.rstrip("\n").split("\t")
        oid, top, commit, _, _ = output.rstrip("\n").split("\t")
        wide, narrow = wide.split(), narrow.split()
        if (not uid == bid == tid == oid or commit or not top or not paths
                or len(wide) > 32 or len(narrow) > 8 or not set(narrow) <= set(wide)
                or len(paths) > 9 or len(set(paths)) != len(paths)
                or not 1 <= int(pick) <= min(8, len(paths)) or paths[int(pick)-1] != top):
            raise ValueError(f"invalid snapshot or replay: {uid}")
        # A mixed query or an empty query is not a failed pure proposal.
        queried = len(codes) == 2 * len(want)
        model = proposals.split() if queried else []
        if top == want:
            stage = "hit"
        elif want in paths[8:]:
            stage = "manual_only"
        elif want in paths:
            stage = "ranking"
        elif want in narrow or want in model:
            stage = "snapshot"
        elif want in wide:
            stage = "dictionary_cut"
        else:
            stage = "not_recalled"
        rows.append(dict(id=uid, stage=stage, beam=position(wide, want),
                         dictionary=position(narrow, want), queried=queried,
                         proposed=position(model, want), snapshot=position(paths, want)))
    if not rows:
        raise ValueError("empty replay")
    return dict(stages=Counter(row["stage"] for row in rows), cases=rows)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path, help="plain corpus .in")
    parser.add_argument("prefix", type=Path, help="common prefix of .beam, .trace and .out")
    args = parser.parse_args()
    corpus = {r["id"]: r for r in read_corpus(ROOT.parent / "nova-eval/data/nova-eval.tsv")}
    expected = {}
    for line in args.source.read_text().splitlines():
        uid, context, _, _, raw = line.split("\t")
        row = corpus[uid]
        if uid in expected or row["context"] != context or len(raw) != 2 * len(row["sentence"]):
            raise ValueError(f"duplicate id or not a paired plain input: {uid}")
        expected[uid] = row["sentence"]
    def lines(ext):
        return Path(str(args.prefix) + "." + ext).read_text().splitlines()
    result = diagnose(expected, lines("beam"), lines("trace"), lines("out"))
    Path(str(args.prefix) + ".recall.json").write_text(json.dumps(result, indent=2) + "\n")
    print(result["stages"])


if __name__ == "__main__":
    main()
