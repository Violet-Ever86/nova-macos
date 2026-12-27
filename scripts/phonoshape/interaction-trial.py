"""Cross-layout checks of composition edits and commits; retain failed states as evidence."""

import argparse
import json
from pathlib import Path
import xml.etree.ElementTree as ET

from trial import Codec, LAYOUTS, SHAPES, live_batch

BS, ESC, TAB, SPACE = "{bs}", "{esc}", "{tab}", "{space}"
LEFT, RIGHT, DELETE, END = "{left}", "{right}", "{del}", "{end}"


def cases(sp, aux):
    c = Codec(sp, aux)
    k = c.keys

    def full(py, ch):
        return k[py] + c.aux[ch].split(",")[0][:2]

    def make(group, name, keys, expected=None, context="", **extra):
        return dict(
            sp=sp,
            aux=aux,
            group=group,
            name=name,
            keys=list(keys),
            context=context,
            expected=expected,
            **extra,
        )

    ni, hao = full("ni", "你"), full("hao", "好")
    shi, ci = full("shi", "诗"), full("ci", "词")
    poet = shi + "/" + ci + "/"
    for label, raw in [
        ("plain", ni[:2] + hao[:2]),
        ("mixed", ni + hao[:2]),
        ("two", ni + hao),
        ("forced", poet),
        ("upper", ni[:2] + ni[2:].upper() + hao[:2]),
        ("tick", ni[:2] + "`" + ni[2:] + hao[:2]),
        ("sep", ni[:2] + "'" + hao[:2]),
        ("long", k["wo"] + k["men"] + k["ming"] + k["tian"] + k["jian"]),
    ]:
        yield make(
            "roundtrip",
            label,
            list(raw) + [BS] * (len(raw) - 1) + list(raw[1:]) + [SPACE],
            n=len(raw),
        )
    for width in (1, 2):
        for ch, py in (("你", "ni"), ("诗", "shi"), ("明", "ming"), ("镇", "zhen")):
            raw = full(py, ch)[: 2 + width]
            yield make("slash", ch + str(width), list(raw) + ["/", BS, "/", SPACE], n=len(raw))
    for i in range(1, 8):
        yield make("number", str(i), list(ni[:2]) + [str(i)], index=i)
    for i in range(1, 9):
        yield make("pin", str(i), list(ni[:2]) + [TAB, str(i), *hao[:2], SPACE], index=i)
    for i in range(len(ni + hao)):
        raw = ni + hao
        suffix = [LEFT] * (len(raw) - i)
        yield make(
            "edit", "replace-" + str(i), list(raw) + suffix + [DELETE, raw[i], END, SPACE], "你好"
        )
        yield make(
            "edit",
            "remove-extra-" + str(i),
            list(raw[:i] + "x" + raw[i:]) + suffix + [BS, END, SPACE],
            "你好",
        )
    for name, seq, want in [
        ("cancel", [*(ni + hao), ESC], ""),
        ("focus-escape", [*ni, TAB, ESC, SPACE], "你"),
        ("focus-cancel", [*ni, TAB, ESC, ESC], ""),
        ("focus-cycle", [*ni, TAB, TAB, TAB, ESC, SPACE], "你"),
        ("empty-after-delete", [*ni, *([BS] * len(ni))], ""),
        ("reset-cancel", [*ni, TAB, "1", ESC, *poet, SPACE], "诗词"),
        ("delete-marker", [*poet, BS, "/", SPACE], "诗词"),
        ("edit-before-marker", [*poet, *([LEFT] * 6), BS, shi[-1], END, SPACE], "诗词"),
        ("right", [*ni, LEFT, LEFT, RIGHT, RIGHT, *hao, SPACE], "你好"),
        ("invalid-number", [*ni, "9", SPACE], "你"),
    ]:
        yield make("control", name, seq, want)
    for name, seq, want in [
        ("empty-slash", ["/"], "、"),
        ("unmatched", [*ni[:2], "/"], "你、"),
        ("URL", [*"https://a.cn/b", SPACE], "https://a.cn/b"),
        ("comma", [*ni, ","], "你，"),
        ("question", [*ni, "?"], "你？"),
        ("period", [*ni, "."], "你。"),
    ]:
        yield make("boundary", name, seq, want)
    if aux == "zrm":
        for context, want in [("", "使用"), ("写了一首", "诗")]:
            yield make("context", context or "none", [*shi, SPACE], want, context)
        yield make("context", "separator", [*k["shi"], "'", *k["yong"], SPACE], "使用", "写了一首")
    row = dict(id="23", sentence="星语输入法", pinyin="xing yu shu ru fa")
    for mode in ["plain", "one", "two", "random", "force"]:
        parts = c.pieces(row, mode)
        yield make("brand", mode, [*"".join(parts), SPACE], row["sentence"])
    for name, extra in [("full", ""), ("locked", "/")]:
        parts = c.pieces(row, "random")
        parts[1] = full("yu", "语") + extra
        yield make("brand", "second-" + name, [*"".join(parts), SPACE], row["sentence"])


def verify(case, states):
    group = case["group"]
    last = states[-1]
    errors = []

    def check(ok, reason):
        if not ok:
            errors.append(reason)

    def same(a, b):
        return all(a[f] == b[f] for f in ("top", "raw", "alts"))

    if group != "boundary":
        check(not any(s["commit"] for s in states[:-1]), "提前提交")
    if case["expected"] is not None:
        check("".join(s["commit"] for s in states) == case["expected"], "提交文本不符")
    if case["keys"][-1] == SPACE and group != "boundary":
        check(states[-2]["top"] == last["commit"] and bool(last["commit"]), "首选与提交不符")
    if group == "roundtrip":
        n = case["n"]
        for j in range(n - 1):
            check(same(states[n + j], states[n - 2 - j]), f"退格后第{n-1-j}键不一致")
            check(same(states[2 * n - 1 + j], states[j + 1]), f"重打第{j+2}键不一致")
    elif group == "slash":
        check(same(states[-5], states[-3]), "删除斜线未恢复")
        check(same(states[-4], states[-2]), "再次消歧不一致")
        check(states[-2]["raw"].endswith("/"), "未保留斜线")
    elif group in ("pin", "number"):
        i = case["index"] - 1
        panel = states[2 if group == "pin" else 1]["alts"]
        check(len(panel) > i, "缺少对应编号")
        if len(panel) > i:
            if group == "number":
                check(last["commit"] == panel[i], "数字与面板不符")
            else:
                check(all(s["top"].startswith(panel[i]) for s in states[3:-1]), "锁定字被改写")
                check(last["commit"].startswith(panel[i]), "提交时丢失锁定字")
    check(not last["raw"], "结束时仍在组字")
    return errors


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    batch = [x for sp in LAYOUTS for aux in SHAPES for x in cases(sp, aux)]
    suite = ET.Element("testsuite", name="音形逐键交互")
    with (args.out / "interaction.jsonl").open("w") as out, (args.out / "interaction.log").open(
        "w"
    ) as log:
        for case, states in live_batch(batch, log):
            errors = verify(case, states)
            print(
                json.dumps(dict(**case, states=states, errors=errors), ensure_ascii=False), file=out
            )
            t = ET.SubElement(
                suite, "testcase", name=".".join(case[k] for k in ("sp", "aux", "group", "name"))
            )
            if errors:
                ET.SubElement(t, "failure", message="; ".join(errors)).text = (
                    "".join(case["keys"]) + " : " + "".join(s["commit"] for s in states)
                )
    n = len(suite.findall(".//failure"))
    suite.set("tests", str(len(suite)))
    suite.set("failures", str(n))
    ET.ElementTree(suite).write(args.out / "interaction.xml", encoding="utf-8")
    print(len(suite), "cases;", n, "expectation mismatches")
    raise SystemExit(int(n > 0))


if __name__ == "__main__":
    main()
