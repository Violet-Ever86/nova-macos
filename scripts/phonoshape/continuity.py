"""Compare ordinary typing alone and interleaved with phonoshape in one session."""

import argparse
import json
from pathlib import Path
import subprocess

from trial import Codec, HERE, LAYOUTS, SHAPES, environment


def sequence(rounds, interleave):
    codecs = {(sp, aux): Codec(sp, aux) for sp in LAYOUTS for aux in SHAPES}
    for cycle in range(rounds):
        for sp, aux in codecs:
            codec = codecs[sp, aux]
            k = codec.keys
            tag = f"private.{cycle}.{sp}.{aux}"
            if interleave:
                def full(py, ch):
                    return k[py] + codec.aux[ch].split(",")[0][:2]

                ni, hao = full("ni", "你"), full("hao", "好")
                # Leave an uncommitted slash lock and focus in every other round.
                # The next composition is cleared by the real session switch.
                if cycle % 2:
                    yield tag + ".lock", "", sp, aux, ni + "/{tab}", None
                else:
                    yield tag + ".edit", "", sp, aux, ni + "/{bs}/" + hao + "/", "你好"
                    yield tag + ".commit", "+", sp, aux, "{space}", "你好"
            # Same ordinary keys and explicit surrounding text in both sessions.
            # Include a semicolon for layouts that need it. Rotate in full pinyin.
            layout = "quanpin" if aux == "moqi" else sp
            syllables = ("ming", "tian", "jian") if aux == "flypy" else ("ni", "hao")
            raw = "".join(syllables if layout == "quanpin" else (k[s] for s in syllables))
            target = "明天见" if aux == "flypy" else "你好"
            for i, key in enumerate(raw):
                yield f"{tag}.key{i}", "+" if i else "", layout, "-", key, None
            yield tag + ".space", "+", layout, "-", "{space}", target


def replay(out, rounds, interleave):
    cases = list(sequence(rounds, interleave))
    batch = "".join("\t".join(row[:5]) + "\n" for row in cases)
    name = "switch" if interleave else "stock"
    with (out / f"{name}.log").open("w") as log:
        proc = subprocess.run(["bash", str(HERE / "replay.sh")], input=batch, env=environment(),
                              text=True, stdout=subprocess.PIPE, stderr=log, check=True)
    states = {}
    for case, line in zip(cases, proc.stdout.splitlines(), strict=True):
        uid, top, commit, _, tree = line.split("\t")
        if uid != case[0] or uid in states:
            raise ValueError(f"misaligned replay: {uid}")
        if case[4] == "{space}":
            if commit != case[5]:
                raise ValueError(f"{uid}: committed {commit!r}, expected {case[5]!r}")
        elif commit or not top or (case[5] and top != case[5]):
            raise ValueError(f"{uid}: unexpected preedit {top!r}, commit {commit!r}")
        if case[3] == "-":
            states[uid] = [top, commit, tree]
    (out / f"{name}.json").write_text(json.dumps(states, ensure_ascii=False))
    return states


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("out", type=Path)
    parser.add_argument("--rounds", type=int, default=4)
    args = parser.parse_args()
    if args.rounds < 2:
        parser.error("at least two rounds to exercise both lock and commit")
    args.out.mkdir(parents=True, exist_ok=False)
    stock = replay(args.out, args.rounds, False)
    switched = replay(args.out, args.rounds, True)
    if not stock or stock.keys() != switched.keys():
        raise ValueError("missing ordinary keys")
    changes = [k for k in stock if stock[k] != switched[k]]
    report = dict(switches=args.rounds * len(LAYOUTS) * len(SHAPES),
                  ordinary_keys=len(stock), changed=changes)
    (args.out / "continuity.json").write_text(json.dumps(report, indent=2) + "\n")
    print(report)
    raise SystemExit(int(bool(changes)))


if __name__ == "__main__":
    main()
