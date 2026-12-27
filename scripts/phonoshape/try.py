"""Local keyboard preview. No installation, input source switch or learning."""

import argparse
import os
from pathlib import Path
import select
import subprocess
import sys
import termios
import tty

HERE = Path(__file__).resolve().parent
p = argparse.ArgumentParser()
p.add_argument("--sp", choices=["zrm", "flypy", "mspy", "sogou"], default="zrm")
p.add_argument("--aux", choices=["zrm", "flypy", "moqi"], default="zrm")
p.add_argument("--context", default="")
a = p.parse_args()
if not sys.stdin.isatty() or not sys.stdout.isatty():
    p.error("请在终端中运行。")
if not a.context.isprintable() and a.context:
    p.error("上文不能包含控制字符。")
for build in ("phonoshape-v5", "phonoshape-v4", "phonoshape-v3", "phonoshape-v2", "phonoshape-dev"):
    dev = HERE.parents[1] / ".scratch" / build / "Build/Products/Release/Squirrel.app"
    if dev.is_dir() and "NOVA_APP" not in os.environ:
        os.environ["NOVA_APP"] = str(dev)
        os.environ.setdefault("NOVA_PS_BUNDLED", "1")
        break


def read_key():
    ch = os.read(0, 1)
    if not ch or ch in (b"\x03", b"\x04"):
        return None
    if ch == b"\x1b":
        if not select.select([0], [], [], 0.05)[0]:
            return "{esc}"
        seq = os.read(0, 1)
        if seq == b"[" and select.select([0], [], [], 0.05)[0]:
            seq += os.read(0, 1)
        return {b"[D": "{left}", b"[C": "{right}", b"[F": "{end}"}.get(seq, "")
    if ch in (b"\x7f", b"\x08"):
        return "{bs}"
    if ch in (b"\r", b"\n", b" "):
        return "{space}"
    if ch == b"\t":
        return "{tab}"
    if 33 <= ch[0] <= 126 and ch not in (b"{", b"}"):
        return ch.decode("ascii")
    return ""


print("智能音形 · 隔离试用  " + a.sp + " / " + a.aux + "  请使用英文键盘，Ctrl+C 退出。")
print("小写连打，/ 强制筛字，Tab 聚焦，数字选字，空格确认，Esc 清空。正在加载…")
with subprocess.Popen(
    ["bash", str(HERE / "replay.sh")],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
    text=True,
    encoding="utf8",
    start_new_session=True,
) as child:

    def send(key, context="+"):
        child.stdin.write("\t".join(["private.live", context, a.sp, a.aux, key]) + "\n")
        child.stdin.flush()
        response = child.stdout.readline()
        if not response:
            raise SystemExit("引擎未启动，请检查 NOVA_APP 和开发版构建。")
        return response.rstrip("\n").split("\t")

    send("", a.context)
    settings = termios.tcgetattr(0)
    try:
        tty.setraw(0)
        print("\r\x1b[2K› ", end="", flush=True)
        while True:
            key = read_key()
            if key is None:
                break
            if not key:
                continue
            raw, top, commit, alts = send(key)
            if commit:
                print("\r\x1b[2K已确认：" + commit + "\r\n", end="")
            print("\r\x1b[2K› " + raw + "  " + top + "  " + alts, end="", flush=True)
    finally:
        termios.tcsetattr(0, termios.TCSADRAIN, settings)
        print()
