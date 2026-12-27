"""Run the actual interactive try.py under a PTY, save every preedit and confirmation."""

import argparse
import errno
import json
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import sys

from trial import Codec, HERE, LAYOUTS, SHAPES, environment

# One continuous session per layout/shape pair. No reset between phrases.
PHRASES = """
你好 ni hao
早上好 zao shang hao
你今天有空吗 ni jin tian you kong ma
我马上到 wo ma shang dao
我们明天见 wo men ming tian jian
晚上吃什么 wan shang chi shen me
路上注意安全 lu shang zhu yi an quan
下雨了记得带伞 xia yu le ji de dai san
谢谢你的帮助 xie xie ni de bang zhu
我觉得这个办法不错 wo jue de zhe ge ban fa bu cuo
请把文件发给我 qing ba wen jian fa gei wo
收到请回复 shou dao qing hui fu
今天下午三点开会 jin tian xia wu san dian kai hui
这个问题怎么解决 zhe ge wen ti zen me jie jue
我已经提交了代码 wo yi jing ti jiao le dai ma
重新启动电脑 chong xin qi dong dian nao
重庆银行 chong qing yin hang
音乐会 yin yue hui
长江大桥 chang jiang da qiao
行李箱 xing li xiang
北京大学 bei jing da xue
中华人民共和国 zhong hua ren min gong he guo
人工智能 ren gong zhi neng
星语输入法 xing yu shu ru fa
小写辅助码 xiao xie fu zhu ma
欧阳修 ou yang xiu
诸葛亮 zhu ge liang
王小明 wang xiao ming
龘 da
镕 rong
鑫 xin
甄 zhen
""".strip().splitlines()


def scenarios(codec):
    def code(py, ch):
        return codec.keys[py] + codec.aux[ch].split(",")[0][:2]

    ni, hao = code("ni", "你"), code("hao", "好")
    shi, ci = code("shi", "诗"), code("ci", "词")
    for name, raw, target in [
        ("纯拼", ni[:2] + hao[:2], "你好"),
        ("单辅", ni[:3], "你"),
        ("双辅", ni, "你"),
        ("混输", ni + hao[:2], "你好"),
        ("连打", ni + hao, "你好"),
        ("大写", ni[:2] + ni[2:].upper() + hao[:2], "你好"),
        ("反引号", ni[:2] + "`" + ni[2:] + hao[:2], "你好"),
        ("音节分隔", ni[:2] + "'" + hao[:2], "你好"),
        ("连续强制", shi + "/" + ci + "/", "诗词"),
        ("退格重打", shi + "/\x7f/" + ci + "/", "诗词"),
        ("局部编辑", ni + hao + "\x1b[D\x7f" + hao[-2] + "\x1b[F", "你好"),
        ("聚焦选字", ni[:2] + "\t2" + hao[:2], "泥好"),
        ("明字键位", code("ming", "明") + "/", "明"),
        ("网址", "https://a.cn", "https://a.cn"),
    ]:
        yield name, raw + " ", target
    yield "数字提交", ni[:2] + "1", "泥"
    for i, line in enumerate(PHRASES):
        word, py = line.split(" ", 1)
        mode = ("plain", "one", "two", "random", "force")[i % 5] if i < 25 else "force"
        row = dict(id=str(i), sentence=word, pinyin=py)
        yield mode, "".join(codec.pieces(row, mode)) + " ", word


def run(sp, aux, out, cases, context=""):
    fd, slave = pty.openpty()
    cmd = [
        sys.executable,
        "-B",
        str(HERE / "try.py"),
        "--sp",
        sp,
        "--aux",
        aux,
        "--context",
        context,
    ]
    proc = subprocess.Popen(cmd, env=environment(), stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    buf = bytearray()
    try:
        pending = True
        while True:
            if not select.select([fd], [], [], 90)[0]:
                raise TimeoutError((sp, aux))
            try:
                data = os.read(fd, 65536)
            except OSError as exc:
                if exc.errno != errno.EIO:
                    raise
                break
            if not data:
                break
            buf.extend(data)
            if pending and "› ".encode() in buf:
                keys = ("".join(raw for _, raw, _ in cases) + "\x03").encode()
                # Send only after tty.setraw; avoid the terminal echo and Ctrl+C handling.
                if len(keys) > 1000 or os.write(fd, keys) != len(keys):
                    raise ValueError("bad PTY batch")
                pending = False
        if proc.wait(timeout=20):
            raise RuntimeError(buf.decode(errors="replace")[-500:])
    finally:
        os.close(fd)
        if proc.poll() is None:
            proc.terminate()
            proc.wait()
    lines = [s for s in buf.decode().replace("\x1b[2K", "").splitlines() if s]
    (out / f"{sp}-{aux}{'-context' if context else ''}.log").write_text("\n".join(lines) + "\n")
    # Each physical key produces one prompt, including a blank prompt on commit.
    events = []
    committed = ""
    for line in lines:
        if line.startswith("已确认："):
            committed += line.removeprefix("已确认：")
        elif line.startswith("› "):
            fields = line[2:].split("  ", 2)
            events.append((fields[0], fields[1] if len(fields) > 1 else "", committed))
            committed = ""
    cursor = 1
    for label, raw, target in cases:
        n = len(re.sub(r"\x1b\[[DCF]", "_", raw))
        states = events[cursor : cursor + n]
        cursor += n
        if len(states) != n:
            raise AssertionError((sp, aux, label, len(states), n))
        actual = "".join(s[2] for s in states)
        yield dict(
            sp=sp,
            aux=aux,
            label=label,
            keys=raw,
            target=target,
            actual=actual,
            count=n,
            ok=actual == target,
            early=any(s[2] for s in states[:-1]),
            states=states,
        )
    assert cursor == len(events), (cursor, len(events))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    args = p.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    with (args.out / "terminal.jsonl").open("w") as out:
        for sp in LAYOUTS:
            for aux in SHAPES:
                cases = list(scenarios(Codec(sp, aux)))
                results = list(run(sp, aux, args.out, cases))
                if (sp, aux) == ("zrm", "zrm"):
                    results.extend(
                        run(sp, aux, args.out, [("上下文反转", "uiys ", "诗")], "写了一首")
                    )
                for row in results:
                    print(json.dumps(row, ensure_ascii=False), file=out)
                out.flush()
                print(sp, aux, sum(r["ok"] for r in results), "/", len(results), flush=True)


if __name__ == "__main__":
    main()
