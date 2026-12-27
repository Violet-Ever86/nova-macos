"""Move one shape through a sentence, keeping all other syllables plain."""

import argparse
import json
from pathlib import Path

from trial import Codec, LAYOUTS, SHAPES, live_batch, measure

SENTENCES = """
你好 ni hao
明天见 ming tian jian
使用说明 shi yong shuo ming
重庆银行 chong qing yin hang
星语输入法 xing yu shu ru fa
我写了一首诗 wo xie le yi shou shi
请把文件发给我 qing ba wen jian fa gei wo
我们今天下午开会 wo men jin tian xia wu kai hui
""".strip().splitlines()


def cases(sp, aux, codec, separated=False):
    for i, line in enumerate(SENTENCES):
        sentence, py = line.split(" ", 1)
        row = dict(id=str(i), sentence=sentence, pinyin=py)
        plain = codec.pieces(row, "plain")

        def case(mode, parts, pos):
            return dict(
                sp=sp,
                aux=aux,
                id=str(i),
                mode=mode,
                position=pos,
                target=sentence,
                parts=parts,
                keys=[*"".join(parts), "{space}"],
            )

        if separated:
            for j, part in enumerate(codec.pieces(row, "one")):
                if j > 0:
                    parts = plain.copy()
                    parts[j - 1] += "'"
                    parts[j] = part + "/"
                    yield case("one/", parts, j + 1)
            continue
        yield case("plain", plain, 0)
        for width in ("one", "two"):
            for j, part in enumerate(codec.pieces(row, width)):
                for marker in ("", "/"):
                    parts = plain.copy()
                    parts[j] = part + marker
                    yield case(width + marker, parts, j + 1)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    p.add_argument(
        "--separated", action="store_true", help="single shape plus slash after a boundary"
    )
    args = p.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    faults = 0
    with (args.out / "cases.jsonl").open("w") as out, (args.out / "replay.log").open("w") as log:
        for sp in LAYOUTS:
            codecs = {a: Codec(sp, a) for a in SHAPES}
            batch = [item for a, c in codecs.items() for item in cases(sp, a, c, args.separated)]
            for item, states in live_batch(batch, log):
                score = measure(item, states, codecs[item["aux"]])
                faults += bool(score["faults"])
                print(json.dumps(dict(**score, states=states), ensure_ascii=False), file=out)
            out.flush()
            print(sp, len(batch), flush=True)
    print(faults, "key or commit faults")
    raise SystemExit(int(faults > 0))


if __name__ == "__main__":
    main()
