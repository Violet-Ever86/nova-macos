"""Local keyboard preview. No installation, input source switch or learning."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import select
import subprocess
import sys
import termios
import tty

HERE = Path(__file__).resolve().parent
p = argparse.ArgumentParser()
p.add_argument("--sp", choices=["zrm", "flypy", "mspy", "sogou"], default="zrm")
p.add_argument("--aux", choices=["zrm", "flypy", "moqi"], default="zrm")
p.add_argument("--build", help="指定 .scratch 中的试打版本，例如 v10；缺失时拒绝回退")
group = p.add_mutually_exclusive_group()
group.add_argument("--context", default="")
group.add_argument("--case", metavar="ID", help="用开发语料上文启动，并先在独立会话逐键自检")
p.add_argument("--check-only", action="store_true", help="仅运行 --case 自检，不打开交互终端")
a = p.parse_args()
if a.check_only and not a.case:
    p.error("--check-only 需要 --case。")
if a.case and not a.build:
    p.error("--case 需要用 --build 明确指定试打版本。")
if not a.check_only and (not sys.stdin.isatty() or not sys.stdout.isatty()):
    p.error("请在终端中运行。")
if a.context and not a.context.isprintable():
    p.error("上文不能包含控制字符。")

root = HERE.parents[1]
product = "Build/Products/Release/Squirrel.app"
if a.build:
    if not re.fullmatch(r"v[0-9]+", a.build):
        p.error("试打版本格式应为 v 加数字。")
    app = root / ".scratch" / ("phonoshape-" + a.build) / product
    if not app.is_dir():
        p.error(f"找不到指定副本：{app}，不会回退至其他版本。")
    os.environ["NOVA_APP"] = str(app)
    os.environ["NOVA_PS_BUNDLED"] = "1"
elif not os.environ.get("NOVA_APP"):
    for build in ("v5", "v4", "v3", "v2", "dev"):
        dev = root / ".scratch" / ("phonoshape-" + build) / product
        if dev.is_dir():
            os.environ["NOVA_APP"] = str(dev)
            os.environ.setdefault("NOVA_PS_BUNDLED", "1")
            break

app = Path(os.environ.get("NOVA_APP") or root / "build-release" / product).resolve()
os.environ["NOVA_APP"] = str(app)
bundled = os.environ.get("NOVA_PS_BUNDLED") == "1"
lua = (app / "Contents/SharedSupport" if bundled else root / "nova-schema") / "lua"
try:
    decoder = hashlib.sha256((lua / "nova_ps_decode.lua").read_bytes()).hexdigest()[:12]
except OSError as error:
    p.error(f"无法读取解码器：{error}")
label = app.parents[3].name.removeprefix("phonoshape-") if app.as_posix().endswith("/" + product) else app.name
identity = f"{label} · {'包内' if bundled else '源码'} Lua {decoder}"
print(f"智能音形 · {identity} · {a.sp} / {a.aux}", flush=True)

probe_env = None
if a.case:
    from trial import Codec, environment, live_batch, read_corpus

    source = root.parent / "nova-eval/data/nova-eval.tsv"
    if not source.is_file():
        p.error(f"找不到开发语料：{source}")
    row = next((r for r in read_corpus(source)
                if r["id"] == a.case and r["split"] in ("eval0", "eval1", "eval2")), None)
    if row is None:
        p.error("未找到该编号的开发语料。")
    a.context = row["context"]
    keys = "".join(Codec(a.sp, a.aux).pieces(row, "plain"))
    print(f"自检 #{a.case}：{keys} + 空格", flush=True)
    # Close this probe before starting the keyboard session: no cached beam,
    # commit history or learned choices from the reference replay.
    probe_env = environment()
    case = dict(sp=a.sp, aux=a.aux, context=a.context, keys=["", *keys, "{space}"])
    [(_, states)] = live_batch([case], subprocess.DEVNULL)
    result = states[-1]["commit"]
    ok = (all(not s["commit"] and s["raw"] == keys[:i] for i, s in enumerate(states[:-1]))
          and not states[-1]["raw"] and states[-2]["top"] == result == row["sentence"])
    print(f"自检{'通过' if ok else '不一致'}：{result}  [{identity}]", flush=True)
    if not ok:
        print(f"预期：{row['sentence']}，末键首选：{states[-2]['top']}", flush=True)
    if a.check_only:
        sys.exit(0 if ok else 1)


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


print("隔离试用 · 请使用英文键盘，等提示符出现再输入。Ctrl+C 退出。")
print("小写连打，/ 强制筛字，Tab 聚焦，数字选字，空格确认，Esc 清空。正在加载…")
with subprocess.Popen(
    ["bash", str(HERE / "replay.sh")],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
    text=True,
    encoding="utf8",
    env=probe_env,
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
                if a.case:
                    print("\r\x1b[2K" + identity + " · #" + a.case + "\r\n", end="")
                print("\r\x1b[2K已确认：" + commit + "\r\n", end="")
            print("\r\x1b[2K› " + raw + "  " + top + "  " + alts, end="", flush=True)
    finally:
        termios.tcsetattr(0, termios.TCSADRAIN, settings)
        print()
