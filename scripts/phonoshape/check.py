"""Replay against a real, isolated librime session, including all intermediate keys."""

import argparse
import os
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

from corpus import ROOT, load

parser = argparse.ArgumentParser()
parser.add_argument("out", type=Path)
args = parser.parse_args()
args.out.mkdir(parents=True, exist_ok=True)
app = Path(os.environ.get("NOVA_APP", ROOT / "build-release/Build/Products/Release/Squirrel.app"))
plugins = app / "Contents/SharedSupport/plugins"
rows, expected = [], {}


def case(name, raw, top="", commit="", context="", sp="zrm", aux="zrm", learn=False):
    uid = ("" if learn else "private.") + sp + "." + aux + "." + name
    assert uid not in expected
    rows.append("\t".join([uid, context, sp, aux, raw]) + "\n")
    expected[uid] = (top, commit)


def stock(stage):
    for layout in ["zrm", "flypy", "mspy", "sogou", "quanpin"]:
        word = "nihao"
        if layout != "quanpin":
            keymap = {py: k for k, py in load(plugins / layout / "keys.tsv").items()}
            word = keymap["ni"] + keymap["hao"]
        for i in range(1, len(word) + 1):
            # Compare every intermediate preedit across an actual mode switch.
            case(stage + str(i), word[:i], sp=layout, aux="-")
        case(stage + "commit", word + "{space}", commit="你好", sp=layout, aux="-")


stock("before")
for raw, want in [
    ("ni", "你"),
    ("nir", "你"),
    ("nih", "你"),
    ("nihk{bs}", "你"),
    ("nireh", "你"),
    ("nirhk", "你好"),
    ("qybawfjmfaa/", "请把文件发"),
    ("qybawfjmfaa/{bs}", "请把文件发"),
    ("qybawfjmfaa/{bs}/gzwo", "请把文件发给我"),
    ("qybawfjm'faa/gzwo", "请把文件发给我"),
    ("nire", "你"),
    ("vfj", "镇"),
    ("vfjv", "镇"),
    ("uiys", "使用"),
    ("uiys/", "诗"),
    ("ui'ys", "使用"),
    ("nirehk", "你好"),
    ("nirehknz", "你好"),
    ("uiys/ciys/", "诗词"),
    ("uiys/{bs}", "使用"),
    ("nirehk{left}{bs}h{end}", "你好"),
    ("nirehk{left}{del}k", "你好"),
    ("ni{tab}2hk", "泥好"),
    ("ni{tab}{esc}", "你"),
]:
    case(raw, raw, want)
case("context", "uiys", "诗", context="写了一首")
case("context-echo", "diercimzle", "第二次没了", context="国产，感谢快递哥的热情，可惜的是第一次下单有一年的乐视会员，", sp="sogou", aux="flypy")
# A frequent neighbor alone must not erase a contextual reading.
case("context-reference", "woxdvidktadejxju", "我想知道它的结局",
     context="被养的小鼠咬的啊？ 嗯白养了白眼狼 ", aux="flypy")
case("context-name", "clvkwozonaqmmfmycedejcyi", "才找我做那乾门名册的交易",
     context="是文先生?不他许是会勘破此局,从中找到可以获得利益的地方,", aux="flypy")
# Weak openings without history must survive until their right context arrives.
case("technical-opening", "jnqikenguijnqildgoditaclhviuxmxiho", "进气可能是进气量过低它才会出现熄火")
case("late-resolution", "wohvjyihyiwfxpdewlbcllyjuinzxndeffnuma", "我会经常以温驯的外表来掩饰内心的愤怒吗")
# Later syllables can correct the suffix without dislodging the prefix.
brand_keys = "dkzbvhmbdeuhhlkamopldmpyie"
brand_ctx = "4、2015年1月8日凌晨，被告人华某窜至桐城市紫玉府小区，"
brand = "盗走张某的上海卡摩牌电瓶车"
for end in (20, 22, 24, 26):
    case(f"stable-prefix-{end}", brand_keys[:end],
         brand[:end // 2] if end >= 24 else brand[:8] + "莫" + brand[9:end // 2],
         context=brand_ctx, aux="moqi")
for end, number in ((18, 4), (20, 3), (22, 3)):
    case(f"carry-{end}", brand_keys[:end] + str(number), commit=brand[:end // 2],
         context=brand_ctx, aux="moqi")
for name, edit in (("direct", ""), ("retry", "{bs}e"), ("focus", "{tab}{esc}"),
                   ("cursor", "{left}{right}")):
    case("recovered-name-" + name, brand_keys + edit + "{space}", commit=brand,
         context=brand_ctx, aux="moqi")
case("prefix-can-lose", brand_keys + "{bs}e6", commit="盗走张某的上海喀摩牌电瓶车",
     context=brand_ctx, aux="moqi")
case("late-correction", "jbtmjqjnnivsyitnyh", "今天就教你中医调养",
     context="，像是一只骆驼吃喝一次然后苦熬几天，贪婪地过着长昼长夜...", sp="flypy")
# A temporary high-frequency fallback must not displace an established
# reading; a genuinely informative continuation must still be able to win.
case("stable-rare", "lkdbklilybsjlpie{bs}e{space}", commit="老豆开柴油三轮车",
     context="我小时候,", sp="mspy", aux="flypy")
case("stable-pair", "fzgudevsyr", "腓骨", sp="sogou")
case("stable-pair-right-context", "fzgudevsyrdrguvexuykzoubuu", "腓骨的中远端骨折需要做手术", sp="sogou")
case("release-subject", "natadbybnaxxzopnne", "那她都有哪些作品呢",
     context="少女标本”组合，从而正式进入演艺圈。 是啊，这个还真不知道，", sp="sogou", aux="moqi")
case("release-word", "ynerzuvibzgkrfgombmbdatm", "因而阻止被告人郭某某打田",
     context="的农田里用拖拉机耕田。被害人周某某认为该农田的承包存在争议，", sp="sogou", aux="moqi")
# A dictionary pair can straddle a word boundary. Keep the earlier reading
# available, but let a corroborated right context change the winner.
pair_keys = "vhsjbadgiileyij;"
pair_opts = dict(context="口，忽见数名“九分半阁”的徒众，闪入另一小户人家的竹篱去。 ",
                 sp="sogou", aux="flypy")
case("pair-before", pair_keys[:-2], "张三把灯吃了一", **pair_opts)
case("pair-release", pair_keys + "{bs};{space}", commit="张三爸等吃了一惊", **pair_opts)
case("pair-alternative", pair_keys + "5", commit="张三把灯吃了一惊", **pair_opts)
case("long-subject", "rhtamfysvryedeviuigksuniruhedugoq;tbldbldexwtm",
     "让她们用专业的知识告诉你如何度过清透亮白的夏天", context="测试完即可咨询美妆老师，",
     sp="mspy", aux="flypy")
case("long-release", "xwfutsjighmfvvvhgjhlybkengybqitayrynynqi",
     "下腹痛及肛门坠胀感还有可能由其他原因引起", sp="mspy")
case("long-prefix", "dlbiyphrncpnzfmehvuiaadlhryigeythbncpnybuixdxcbmxcduzijqvhvhdezfmehvui"
     "yancyehwyjlemzuiphgdheufye",
     "带避孕环尿频怎么回事啊带环一个月后尿频有时想小便小肚子就胀胀的怎么回事呀",
     sp="mspy", aux="moqi")
extra_keys = "ullirfvingmddc"
extra_opts = dict(sp="flypy", aux="flypy")
case("manual-only-not-ranked", extra_keys + "{space}", commit="双立人只能买到", **extra_opts)
for label, edit in (("direct", ""), ("retry", "{bs}c"), ("focus", "{tab}{esc}")):
    case("manual-only-" + label, extra_keys + edit + "8", commit="双立人只能买刀", **extra_opts)
case("true-tail", "gvdh", "归档", context="把")
# Numeric selection must use the same proof as the displayed extra candidate.
case("extra-retry", "naqkwfycgdiguaya{bs}a4", commit="那请问要改成啥压",
     context="633 86行造成结点自循环了嘛，所以后面的结点就都丢了。 ", sp="flypy", aux="flypy")
for subject in ("她", "他"):
    case("context-subject-" + subject, "tajnnmdodale{space}",
         commit=subject + "今年多大了", context=subject + "上小学了，")
# The isolated pronunciation of 否 can be pi, but 是否 cannot read shi pi.
# Conversely, respect the uncommon reading di when attested in a word.
case("polyphone-word", "uipiufjy", "是皮神经", context="这根神经")
case("polyphone-attested", "yibjkjxdmudijmrsxyxuqq", "一般看项目的兼容性需求")
case("commit", "uiys/ciys/{space}", commit="诗词")
case("empty-slash", "/", commit="、")
case("punctuation", "ni/", commit="你、")
case("url", "https://a.cn{space}", commit="https://a.cn")
case("cancel", "nire{esc}")
case("number", "ni1", commit="泥")
case("person", "ouqq/yheo/xqrp/", "欧阳修")
case("rare", "dall/", "龘")
case("rare-two", "rsjr/", "镕")
case("name", "xnjj", "鑫")
case("variant-1", "vfwt/", "甄")
case("variant-2", "vfwy/", "甄")
case("pending", "n", "n")
# A previous syllable can borrow the first letter of the next complete
# reading. The completed reading must still be considered after retyping.
case("mixed-recut", "ybvduilmzihrwbzj", "又是连环赞")
case("mixed-recut-retype", "ybvduilmzihrwbzj{bs}j{space}", commit="又是连环赞")
for sp in ["zrm", "flypy", "mspy", "sogou"]:
    keys = {py: key for key, py in load(plugins / sp / "keys.tsv").items()}
    for aux in ["zrm", "flypy", "moqi"]:
        codes = load(plugins / ("aux-" + aux) / "codes.tsv")

        def code(py, ch):
            return keys[py] + codes[ch].split(",")[0][:2]

        ni, hao = code("ni", "你"), code("hao", "好")
        tests = [
            ("plain", keys["ni"] + keys["hao"], "你好"),
            ("one", ni[:3], "你"),
            ("two", ni, "你"),
            ("mixed", ni + keys["hao"], "你好"),
            ("double", ni + hao, "你好"),
            ("slash", ni + "/", "你"),
            ("continue", ni + "/" + hao + "/", "你好"),
            ("backspace", ni + "/{bs}", "你"),
            ("upper", ni[:2] + ni[2:].upper() + keys["hao"], "你好"),
            ("grave", ni[:2] + "\x60" + ni[2:] + keys["hao"], "你好"),
            ("edit", ni + hao + "{left}{bs}" + hao[-2] + "{end}", "你好"),
            ("pin", ni + "/{tab}1" + hao + "/", "你好"),
            ("boundary", keys["ni"] + "'" + keys["hao"], "你好"),
        ]
        if sp in ("mspy", "sogou"):
            assert ";" in keys["ming"]
            tests.append(("semicolon", code("ming", "明") + "/", "明"))
        for label, syllables, want in [
            ("product", "xing yu shu ru fa", "星语输入法"),
            ("short-label", "mo qi ma", "墨奇码"),
            ("layout", "zi ran ma shuang pin", "自然码双拼"),
        ]:
            tests.append((label, "".join(keys[py] for py in syllables.split()), want))
        homophone = "".join(keys[py] for py in ("mo", "qi", "ma"))
        case("label-context", homophone, "墨奇码", context="我正在使用", sp=sp, aux=aux)
        case("phrase-context", homophone, "默契吗", context="我们俩配合得", sp=sp, aux=aux)
        for name, raw, want in tests:
            case("matrix-" + name, raw, want, sp=sp, aux=aux)
        case("matrix-space", ni + "/" + hao + "/{space}", commit="你好", sp=sp, aux=aux)
stock("after")
case("undo", "ni{space}{bs}", commit="你", learn=True)
case("learning", "uiys/ciys/{space}", commit="诗词", learn=True)
case("private", "ni{space}", commit="你")
case("cancel-learn", "nire{esc}", learn=True)
case("pending-no-learn", "nih{space}", commit="你", learn=True)
case("manual-undo", "ni1{bs}", commit="泥", learn=True)
case("manual", "ni1", commit="泥", learn=True)
case("manual-private", "ni1", commit="泥")
case("manual-only-undo", extra_keys + "8{bs}", commit="双立人只能买刀", learn=True, **extra_opts)
case("manual-only-learn", extra_keys + "8", commit="双立人只能买刀", learn=True, **extra_opts)
batch = "".join(rows)
(args.out / "matrix.in").write_text(batch)
r = subprocess.run(
    ["bash", str(ROOT / "scripts/phonoshape/replay.sh")],
    input=batch,
    text=True,
    capture_output=True,
    env={**os.environ, "NOVA_CHECK_PS_STORE": "1"},
)
(args.out / "matrix.log").write_text(r.stderr)
(args.out / "matrix.out").write_text(r.stdout)
suite = ET.Element("testsuite", name="智能音形")
failed = 0


def check(uid, got, want):
    global failed
    test = ET.SubElement(suite, "testcase", name=uid)
    if got != want:
        failed += 1
        msg = f"{uid}: {got!r} != {want!r}"
        print(msg)
        ET.SubElement(test, "failure", message=msg).text = msg


check("librime", r.returncode, 0)
actual = {}
for line in r.stdout.splitlines():
    uid, top, committed, timing, tree = line.split("\t")
    actual[uid] = top, committed, tree
for uid, want in expected.items():
    if uid.endswith(".long-prefix"):
        top, committed, _ = actual.get(uid, ("", "", ""))
        check(uid, (top[:len(want[0])], committed), want)
    elif uid.endswith(".stable-pair"):
        # The unfinished last word can still improve; test only the stable pair.
        top, committed, _ = actual.get(uid, ("", "", ""))
        check(uid, (top[:2], committed), want)
    elif ".-.after" in uid:
        before = uid.replace(".-.after", ".-.before")
        check(uid, actual.get(uid), actual.get(before, ("missing",)))
    elif ".-.before" not in uid or uid.endswith("commit"):
        check(uid, actual.get(uid, ())[:2], want)
check(
    "learning-isolation",
    [s for s in r.stderr.splitlines() if s.split("\t")[0].count(":") == 1 and s.count("\t") == 4],
    ["zrm:zrm\tuici\tuiys/ciys/\t诗词\t1", "zrm:zrm\tni\tni\t泥\t3",
     "flypy:flypy\tudlirfvingmldk\tullirfvingmddc\t双立人只能买刀\t3"],
)
suite.set("tests", str(len(suite)))
suite.set("failures", str(failed))
ET.ElementTree(suite).write(args.out / "matrix.xml", encoding="utf-8")
print(len(suite), "checks,", failed, "failed")
raise SystemExit(bool(failed))
