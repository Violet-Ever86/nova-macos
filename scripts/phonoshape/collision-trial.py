"""Find real collisions in packaged resources before observing any model output."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import xml.etree.ElementTree as ET

from trial import Codec, LAYOUTS, SHAPES, environment, live_batch


def lexicon(root):
    mapping = {
        f[1]: f[2]
        for line in (root / "nova_quanpin.txt").read_text().splitlines()
        if (f := line.split()) and f[0] == "s"
    }
    chars, words = {}, {}
    with (root / "nova_aux/phonoshape.lex").open() as lex:
        for line in lex:
            code, _, tail = line.rstrip().partition("\t")
            if len(code) == 2:
                chars[code] = [item.rsplit(":", 1)[0] for item in tail.split("\t")]
            elif len(code) == 4:
                word, n = tail.split("\t", 1)[0].rsplit(":", 1)
                if len(word) == 2:
                    words[code] = word, int(n)
    return mapping, chars, words


def collisions(codec, index, limit):
    mapping, chars, words = index
    keys = {}
    for py, key in codec.keys.items():
        if py in mapping:
            keys.setdefault(mapping[py], key)
    available = defaultdict(list)
    for code, group in chars.items():
        for ch in group:
            for aux in codec.aux.get(ch, "").split(","):
                if len(aux) == 2:
                    available[code, aux].append(ch)
    taken = set()
    for code, (word, n) in sorted(words.items(), key=lambda item: (-item[1][1], item[0])):
        head, tail = keys.get(code[:2]), keys.get(code[2:])
        valid = available.get((code[:2], tail))
        if not head or not valid or head + tail in taken:
            continue
        taken.add(head + tail)
        yield head, tail, word, valid
        if len(taken) >= limit:
            break


def challenges(sp, aux, index, limit):
    codec = Codec(sp, aux)

    def case(name, keys, **extra):
        return dict(sp=sp, aux=aux, name=name, keys=keys, **extra)

    for head, tail, word, valid in collisions(codec, index, limit):
        raw = head + tail
        for name, keys in [
            ("slash", [*raw, "/", "{bs}", "/"]),
            ("upper", [*head, *tail.upper()]),
            ("grave", [*head, "`", *tail]),
            ("separator", [*head, "'", *tail]),
        ]:
            yield case(name, keys + ["{space}"], raw=raw, word=word, valid=valid)
    row = dict(id="23", sentence="星语输入法", pinyin="xing yu shu ru fa")
    for context in ("", "人工智能", "长江大桥行李箱北京大学中华人民共和国人工智能", "我正在使用"):
        for mode in ("plain", "random", "full", "locked"):
            parts = codec.pieces(row, "plain" if mode == "plain" else "random")
            if mode in ("full", "locked"):
                parts[1] = codec.pieces(row, "two")[1] + ("/" if mode == "locked" else "")
            raw = "".join(parts)
            yield case(
                "context",
                [*raw, "{space}"],
                context=context,
                raw=raw,
                mode=mode,
                word=row["sentence"],
            )


def check(case, states):
    errors = []
    if any(s["commit"] for s in states[:-1]):
        errors.append("提前提交")
    panel, done = states[-2:]
    if not panel["top"] or done["commit"] != panel["top"] or done["raw"]:
        errors.append("面板与提交不符")
    if case["name"] == "context":
        return errors
    if case["name"] == "slash":
        for a, b in ((3, 5), (4, 6)):
            if any(states[a][k] != states[b][k] for k in ("raw", "top", "alts")):
                errors.append("重复输入未恢复")
    for ch in [panel["top"], *panel["alts"]]:
        if case["name"] == "separator":
            if len(ch) != 2:
                errors.append("跨越分隔符")
        elif ch not in case["valid"]:
            errors.append("音形不匹配:" + ch)
    return errors


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    p.add_argument("--limit", type=int, default=64)
    args = p.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    index = lexicon(Path(environment()["NOVA_APP"]) / "Contents/SharedSupport")
    suite = ET.Element("testsuite", name="真实重码与显式约束")
    with (args.out / "collision.jsonl").open("w") as out, (args.out / "collision.log").open(
        "w"
    ) as log:
        for sp in LAYOUTS:
            batch = [case for aux in SHAPES for case in challenges(sp, aux, index, args.limit)]
            for item, states in live_batch(batch, log):
                errors = check(item, states)
                print(
                    json.dumps(dict(**item, states=states, errors=errors), ensure_ascii=False),
                    file=out,
                )
                name = ".".join(
                    [
                        sp,
                        item["aux"],
                        item["name"],
                        item["raw"],
                        item.get("context", ""),
                        item.get("mode", ""),
                    ]
                )
                test = ET.SubElement(suite, "testcase", name=name)
                if errors:
                    ET.SubElement(test, "failure", message="; ".join(errors))
            out.flush()
            print(sp, len(batch), flush=True)
    fails = len(suite.findall(".//failure"))
    suite.set("tests", str(len(suite)))
    suite.set("failures", str(fails))
    ET.ElementTree(suite).write(args.out / "collision.xml", encoding="utf-8")
    print(len(suite), "checks", fails, "failures")
    raise SystemExit(int(fails > 0))


if __name__ == "__main__":
    main()
