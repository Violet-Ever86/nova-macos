# 智能音形开发版

这些工具从 nova-macos 根目录运行。只需本地构建，不需要安装输入法，也不接触系统输入源。默认使用 build-release/Build/Products/Release/Squirrel.app；其他构建可通过环境变量 NOVA_APP 指定绝对路径。回放需要 Xcode 命令行工具、Lua 5.3+ 和 Python 3.10+。测试使用临时用户目录，退出时清理。开发回放默认读当前源码中的 Lua 和 schema。设置 NOVA_PS_BUNDLED=1 改读开发版内的副本。两种方式均不代表已验证系统输入源的事件路由。

## 快速回归（单次运行）

从 nova-macos 根目录执行，第一项参数指定待测 app，第二项是尚不存在的结果目录：

```bash
python3 -B scripts/phonoshape/quick.py build-release/Build/Products/Release/Squirrel.app "$(mktemp -d)/quick"
```

只用指定 app 的包内资源。每轮从 eval0–2 排除固定专项句，各领域按句长排序分成三组，每组随机抽一句，轮换 12 种组合。同一句、同一上文分别回放普通双拼、智能音形纯双拼、随机混输。另测强制筛字、上下文反转、历史错例和编辑恢复，不计入抽样准确率。只执行一次，不启动定时任务。

默认每轮生成新种子，回放前在结果目录写出 `sample.json`（种子、语料编号、领域、句长和方案组合）。对比改动前后版本时，在命令末尾加 `--seed` 和上次的种子值，使用相同语料及新的输出目录。不同种子的准确率不宜直接当作版本差异。

`summary.json` 的 wins / losses 比较智能音形纯双拼和普通双拼；`cases.json` 保存逐例输出。固定预期、编辑恢复或按键提交不符时退出非零。抽样首选错误单独计数，不代表完整验收；并行运行耗时不是单键延迟。

## 多轮配对抽样：稳定性和补码

在同一份语料上，用相同种子和排除表跑两个不同的包内副本。以下示例要求先指定 BEFORE、AFTER 两个 app 路径。输出目录不能已存在。

```bash
out=$(mktemp -d)
python3 -B scripts/phonoshape/sample_health.py "$BEFORE" "$out/before" --seeds 1104636312 2280404571 4282074844 --modes plain random stock
python3 -B scripts/phonoshape/sample_health.py "$AFTER" "$out/after" --seeds 1104636312 2280404571 4282074844 --baseline "$out/before"
```

沿用快速回归的分层抽样，轮间按题号去重。复验换新种子，两条命令都加 `--exclude 上一批/rows.json`。各轮合计覆盖组合，不是每句跑全部组合。只使用 eval0–2，不当作盲测。原始上文不写入 rows.json。

- plain / random：连续三个完整音节端点同一位置显示同一字，下一个端点改变时计一次。四个端点字数须分别与已输入音节数相等。lost 为对改错，still_wrong 为其中提交时仍错的次数，corrected 为错改对。切分不齐不算稳定改写。
- repair / insert：以改动前的纯双拼错位为准，同一位置补一位辅助码和斜杠。分别从头重打、在原句中从右向左移动光标插入。统计改对的目标字 fixed、被改错的其他字 collateral 和整句命中 correct。原句长度不齐列入 skipped，补码后长度不齐另计 unaligned。目标字没排第一不等于违反辅助码条件。
- 延迟单独串行跑 `cost.py`。默认连续输入，加 `--pause-ms 35` 可在句内两次按键之间停顿；停顿不计入 process_key 耗时。不要同时跑其他回放。

## V15 大模型配对回放

`model_health.py` 在临时用户目录运行指定副本，模型路径只下发给回放会话，不安装模型插件。先指定 BEFORE、AFTER 两个 app 路径和 MODEL 本地模型文件。对照脚本使用同一份语料、种子和排除表。不要在计时期间并跑其他测试。

```bash
out=$(mktemp -d)
python3 -B scripts/phonoshape/model_health.py "$BEFORE" "$out/before" --model "$MODEL" --seeds 1382183023 789468461
python3 -B scripts/phonoshape/model_health.py "$AFTER" "$out/after" --model "$MODEL" --seeds 1382183023 789468461 --require-bpe --baseline "$out/before"
```

每个种子从 eval0–2 抽取 12 个不同领域的 4–16 字句子，按长度分层、跨轮去重，每种组合每轮一次。固定专项句不进入抽样；可用 `--exclude` 排除之前的 rows.json（可传多个）。同句分别测普通双拼、音形纯双拼、随机混输，另测各组合的强制辅助码。内置模型对照去掉 `--model` 和 `--require-bpe`。

queries 统计本轮得到非空 BPE 提议的查询次数，不是命中率。`--require-bpe` 在没有成功提议时退出非零，不能拿只做终排的结果冒充搜索已生效。paired.json 的 added/lost 统计目标句进入/离开可见候选集（含首选）；wins/losses 只算上屏全句。普通双拼逐键原始输入、首选、词块树、提交的指纹必须一致。wall 为单次回放的 process_key 时间，不含空格、模型预热或前端绘制，不能代替专门的延迟门禁。

## V17 局部补码最小改写

- 句中移动光标补码时，捕获首次编辑前的完整胜出句作为锚点，按 `{end}` 不清除；撤销恢复原串、清空、切方案或末尾追加新音节时自动清理。
- 纯双拼句末单处显式补码（前面全为纯双拼，无更早 `/`）自动从历史帧回溯同音节原句作为锚点；前面已有 `/` 时不回溯，避免长句重打误保旧错字。
- 音节序列对齐且存在未编辑字位时，对模型提议和词典首路径合成「仅改补码位、保留未动原字」且通过辅助码硬校验的最小改写候选进入终排池，并对未编辑字位漂移施加温和软惩罚（上限 24），仍由语言模型终排、不硬锁。
- 普通双拼、纯双拼与随机混输零改动。

## V16 搜索与前文复核

- V16 对 BPE 同一读音和掩码的最后一次查询做精确缓存。词典首选与上文必须一致；更换模型或重置前缀树时清空。合批提示只预计算词典句的前缀，不参与候选排序。独立音形通道限制可选的词典替换数量，不改变普通双拼的搜索宽度。
- `model_health.py` 的 `summary.json` 中，`queries` 包含命中缓存的非空提议，`cached` 是其中直接复用的次数。`rank_batches` 是终排还需新增模型节点的次数，`ranks` 是终排次数。旧构建不提供的计数可能缺失，不按零处理。减少批次不等同于同比例降低单键延迟。
- 逐字模型只复核同一切分中连续三次出现的词典长词。如果模型仅改动该词首字，替换写法未收录，可以让原词带着相同右文参加评分。末字对新写法的条件概率更高时不恢复旧词。此复核不覆盖大模型、辅助码混输或用户固定的字块。
- 逐键对照需同时检查首选和可见备选。可见目标句命中数相同，不代表所有备选文字和顺序一致。

## 试打

try.py 和扩展试打在未设置 NOVA_APP 时优先使用 .scratch/phonoshape-v5/Build/Products/Release/Squirrel.app，缺失时依次回退到同结构的 phonoshape-v4、phonoshape-v3、phonoshape-v2、phonoshape-dev。自动选择时使用包内 Lua，避免错配旧版模型插件。切到英文键盘，在终端执行：

    python3 scripts/phonoshape/try.py
    python3 scripts/phonoshape/try.py --context 写了一首
    python3 scripts/phonoshape/try.py --sp flypy --aux moqi

默认自然码双拼配自然码辅助码。试打 uiys，接着按 /，再输入 ciys/，最后按空格。试打工具显示原始按键、首选和编号备选。Tab 聚焦，Esc 清空或退出焦点，Ctrl+C 退出。确认仅在终端显示，不学习，也不会把文字写入其他应用。不要把敏感文本作为命令行上文。

插件中心试用需要支持 phonoshape 的宿主。离线包的使用说明见 nova-plugins/examples/smart-phonoshape/README.md。旧版不支持本类型，不要绕过校验复制文件。

### V12 右文纠错、末位备选与长句试打

V12 仍用独立的智能音形通道；必须显式指定版本，不替换普通双拼或默认试打版本。

    python3 -B scripts/phonoshape/try.py --build v12 --sp sogou --aux flypy --case 2714

输入 `vhsjbadgiileyij;`，末尾是英文分号。打到 `yi` 时暂显「张三把灯吃了一」，补完 `j;` 应改为「张三爸等吃了一惊」。退格后再补分号，空格确认。前文由语料提供，不要另行输入。去掉 `--case` 就不再有同一上文。

    python3 -B scripts/phonoshape/try.py --build v12 --sp flypy --aux flypy

输入 `ullirfvingmddc`，首选「双立人只能买到」。此时按数字 8 选「双立人只能买刀」。重新打一次，按空格仍选原首选。这里测试的是备选能否手选，不是模型已经选对。终端默认从 1 开始编号，其他界面以实际显示的编号为准。

- 旧字对即使在词典中也可能跨词界。若模型前两条提议右文相同、均支持改掉同一位置的旧字，不再给首提议扣旧词保护分。并非直接指定胜者。
- 模型仍只排前八条。完整纯双拼在有连续历史时，可额外提供一条仅供手选的快照。它使用当前读音和键区间，不参与后续前缀投票。焦点、固定字、显式辅助码和待定尾键不触发该补位。
- 稳定前文与词典尾词组合的上限由 32 字扩至 64 字。更长的纯双拼在 33 至 64 字之间可以补入相邻两个多字词结尾，仍由模型终排。旧前文没有额外保底分。

按下方 V11 方法把构建名改成 v11、v12 比较。V12 另记录 unique_drops（配对后各自独有的目标前缀消失次数）、unique_recalled（只有一版末尾仍可见的句数）、long_lost 和 long_corrected（第 17 个及以后完整端点的稳定字改错和纠正）。unique_correct_chars 在两版提交长度均等于目标字数时，统计只有本版正确的字位；两版整句都错也计入。aligned_commits 为可比较句数。

### V11 同右文复核实验

指定本地隔离副本，不改变默认试打版本：

    python3 -B scripts/phonoshape/try.py --build v11 --sp mspy --aux flypy --case 2943
    python3 -B scripts/phonoshape/try.py --build v11 --aux moqi --case 4103

第一例输入 lkdbklilybsjlpie，退格再补 e，空格确认「老豆开柴油三轮车」。第二例沿用下方 V10 的「卡摩牌」回放。

完整纯双拼在 4 至 16 字时，只复核已有相同右文的两种写法。旧字需连续三个完整音节端点不变，分歧后还要有两个未变的字。单字检查模型是否退回首频字，双字检查旧词是否有词典支持。只调整分数，不固定文字。17 至 32 字允许把稳定前文与词典尾词组合，仍按原句末规则终排。已知风险：旧词也可能只是同音误选，复核会延迟甚至挡住后续纠正。

用同一批语料比较两份本地构建。请先确认副本完整；下例只读包内资源，回放输出写入新目录：

    out="$(mktemp -d)"
    for build in v10 v11; do
        app="$PWD/.scratch/phonoshape-$build/Build/Products/Release/Squirrel.app"
        NOVA_APP="$app" NOVA_PS_BUNDLED=1 python3 -B scripts/phonoshape/stability.py record "$out/$build" --split eval2 --stride 4 --offset 0
    done
    python3 -B scripts/phonoshape/stability.py compare "$out/v10" "$out/v11"
    NOVA_APP="$app" python3 -B scripts/phonoshape/paired.py "$out/stock-v11" --split eval2 --stride 4 --offset 0 --retry

record 支持 eval0、eval1、eval2，按 offset 起点每 stride 条取一条，轮换 12 种组合。--mode 可选 plain、one、two、random、force。每条打完后退格一次、重打末键并空格确认。不保存上文。对照目录必须使用相同分片、编码和顺序。报告在第二个目录的 stability.json，保留报告后清理临时目录。

- correct 按实际确认计；recalled 看首次打完时的首选和可见备选。drops 表示目标前缀在上一个完整端点可见、下一个完整端点消失，不等于首选易位。
- lost 和 corrected 按下方 V10 口径计数。unique_lost、unique_corrected 只计本版本独有的事件，按语料 ID、音节端点、字位和变化方向配对；总数不变也须检查差异。
- jumps 统计相邻完整端点首选都正确、中间按键却丢失旧前缀的区间。paired_jumps 仅统计两版本共同符合条件的区间（comparable）。
- back_changed、retry_changed 分别比较退格、重打后与首次同位置的首选和备选顺序。提前上屏、原码异常、强制筛字违规、空格与面板不一致会中止比较。
- 最后一条命令额外对比同一构建中的普通双拼与音形纯双拼，结果写入 stock-v11/paired.json。--retry 使两边都先退格再重打末键，以重打后的首选和实际提交为准。

### V10 逐键前缀保护实验

在 nova-macos 目录运行：

    python3 -B scripts/phonoshape/try.py --build v10 --aux moqi --case 4103

`--build` 指定本地副本和包内 Lua，优先于环境变量，找不到不回退。启动行显示版本目录与解码器 SHA-256 前 12 位。`--case` 从相邻 nova-eval 仓库读取开发语料（eval0 至 eval2），在独立会话逐键检查原始编码、末键首选和空格确认，再用同一上文开启全新终端试打会话。等提示符出现再输入。追加 `--check-only` 只做自检，结果不一致时返回非零退出码。不指定 `--case` 时不依赖语料。原环境变量用法仍可用：

    export NOVA_APP="$PWD/.scratch/phonoshape-v10/Build/Products/Release/Squirrel.app"
    export NOVA_PS_BUNDLED=1
    python3 -B scripts/phonoshape/try.py --aux moqi --context '4、2015年1月8日凌晨，被告人华某窜至桐城市紫玉府小区，'

输入 dkzbvhmbdeuhhlkamopldmpyie。打到 pl 时「盗走」应保留，「卡摩牌」仍能按编号选中。打到 py 时首选应为「盗走张某的上海卡摩牌电瓶」，补 ie、退格、再补 e，空格确认「盗走张某的上海卡摩牌电瓶车」。原写法「喀摩」仍可手选。不要沿用 V9 的候选编号。

仅在 V9 有空余提议名额的完整纯双拼路径上，查看最多五个连续、原始编码匹配的完整音节端点。历史备选与本轮模型提议只差一个稳定字、词典支持旧字时，可沿用新右文补回备选。只有旧写法连续入围、该字至少三次稳定、另两条高位提议也支持旧字且同音字频更高，才有上限明确的加分。词典真词位于句末时，允许把本轮与前一轮都同意的前文接到同一真词上。候选仍由模型终排，真词保护不变。焦点、固定字、待定声母、显式辅助码不增加稳定度。无额外学习文件。

回放与统计（沿用上面的环境变量）：

    out="$(mktemp -d)"
    lua scripts/phonoshape/graph.lua "$NOVA_APP/Contents/SharedSupport"
    python3 -B scripts/phonoshape/check.py "$out/matrix"
    python3 -B scripts/phonoshape/paired.py "$out/paired" --split eval2 --stride 4

paired.json 的 stable_rewrites 按字位统计：连续三个完整音节端点显示相同字，下一完整端点改写时，区分改错、纠正、换成另一错字。四次显示长度都必须和音节数对齐；不同切分、单键过渡不计。此项不是整句准确率。保留报告后清理临时目录。

### V9 候选召回与按键耗时实验

在 nova-macos 目录指定隔离副本，不修改默认试打入口：

    NOVA_APP="$PWD/.scratch/phonoshape-v9/Build/Products/Release/Squirrel.app" NOVA_PS_BUNDLED=1 python3 -B scripts/phonoshape/try.py --aux moqi --context '4、2015年1月8日凌晨，被告人华某窜至桐城市紫玉府小区，'

输入 dkzbvhmbdeuhhlkamopldmpyie，检查备选中的「盗走张某的上海卡摩牌电瓶车」。退格后补 e，按面板编号选中。这里验证的是备选可选，不要求它成为首选。

只有完整纯音路径居首且没有竞争性混输提议时，才把两个空余提议名额用于补选（最多 16 字）。保留第四条模型提议，另一个位置优先留给模型与词典都召回的候选。如果两条次选和词典同时支持改首选中的同一个字，允许形成一个沿用原始读音、边界和学习凭证的新候选。仍最多八个快照，不放宽显式约束。

逐字 CPU 模型可将词典候选的少量前缀与最后一轮模型提议合批。只在有上文的纯音提议中对前六步按分差减少待展开的低分分支，原始缓存不剪短。不修改普通双拼、辅助码掩码或其他后端的搜索宽度。

按键耗时对照：以 corpus.py 格式的纯双拼子集为输入，使用两个已构建副本（绝对路径）和未创建的输出目录。保持线程、模型、词库及设备一致，避免同时跑其他回放。

    python3 -B scripts/phonoshape/cost.py plain.in "$before_app" "$after_app" "$out/cost"
    python3 -B scripts/phonoshape/cost.py plain.in "$after_app" "$after_app" "$out/stock" --stock

第一条比较版本，第二条比较同一副本的普通双拼与智能音形。四轮按前、后、后、前的顺序独立启动，使用各自包内资源。cost.json 合并逐键耗时计算分位数，另存单轮结果、末键首选差异编号、终排另起批次的次数和实际展开的纯音前缀数（旧版不提供的计数留空）。仅测引擎处理按键，不含空格上屏、系统事件和绘制。进程 CPU 时间包含多个工作线程，不等于用户等待时间。

### V8 上下文复核实验

使用本地单线程试打副本，不切换系统输入源，也不改变原试打入口：

    NOVA_APP="$PWD/.scratch/phonoshape-v8/Build/Products/Release/Squirrel.app" NOVA_PS_BUNDLED=1 python3 -B scripts/phonoshape/try.py --context 她上小学了，

先输入 tajnnmdodale，检查「她今年多大了」，按空格确认。再输入 uiys/ciys/，检查第二个斜线后仍能编辑，按空格才确认「诗词」。

仅在有上文、逐字主模型略微偏向改写、词典首选排第二时，复核两个同音且只有一字之差的完整纯双拼候选（3 至 16 字）。句中改一字要求左右两个字对都更支持词典写法；句尾要求左侧支持。句首允许右侧持平，但不撤销上文已明确出现的首字。满足条件时，短暂建立无上文的公共前缀，结合字对支持度调整词典候选，随后仍执行句末保护。没有可用容量就跳过，不清空原树。显式分隔、辅助码、用户固定字、BPE 模型和普通输入方案不参加复核。

在已设置 NOVA_APP 的终端中，用独立临时目录保存测试输出。plain.in 为 corpus.py 生成的纯双拼子集，必须保留原编号和上文：

    export NOVA_PS_BUNDLED=1
    out=$(mktemp -d)
    lua scripts/phonoshape/beam-trial.lua "$NOVA_APP/Contents/SharedSupport" --recall <plain.in >"$out/plain.beam"
    NOVA_PS_TRACE="$out/plain.trace" bash scripts/phonoshape/replay.sh <plain.in >"$out/plain.out" 2>"$out/plain.log"
    python3 -B scripts/phonoshape/recall.py plain.in "$out/plain"
    python3 -B scripts/phonoshape/soak.py "$out/soak" --seconds 1800

plain.recall.json 区分词典 32 条路径、词典初选 8 条、模型提议、融合快照和实际末键首选。未召回只表示在这些有限集合里没看到目标，不代表词库没有。追踪文件包含测试候选，只能用于离线测试语料。

soak.py 只使用 eval0–2，在一个禁学会话中连续上屏，交替执行纯双拼、随机混输和斜线退格重输。统计提前提交、空格与首选不一致及编辑错误；不以此代替整句准确率。脚本检查逐键计数，记录引擎耗时和进程 CPU 用时，macOS 另采样物理内存。含空格的压测分位数不是普通输入延迟门禁。

### 长词保护实验

纯双拼词典路径排第一时，如果新的模型提议只改动三字以上词的非首字，且两种写法都收录在同一读音下，按整词频次扣回部分借用的分数。新写法未收录时，仅保护四字以上、首尾不变、内部只改一字的词。词尾可能是下一个词的开头，例如「可以驱寒」不能因为词典有「可以去」就压低「驱寒」。每句只取最大一项且设上限，不锁字、不删除候选。带辅助码的路径、显式分隔或用户固定字不走这项调整。

在本地隔离副本中试打（单线程，原版和默认试打入口不变）：

    NOVA_APP="$PWD/.scratch/phonoshape-lexical/Build/Products/Release/Squirrel.app" NOVA_PS_BUNDLED=1 python3 -B scripts/phonoshape/try.py

跨方案连续回放，指定已构建的 NOVA_APP，输出目录须尚未创建：

    python3 -B scripts/phonoshape/continuity.py "$out/continuity" --rounds 6

两次回放使用独立临时用户目录。对照会话只打普通全拼与双拼，另一会话在其间轮换十二组音形配置，交替测试带斜线的退格重输后上屏、仍有锁定和焦点时清空组合再切换。对照普通输入每键首选、提交和词块树，差异写入 continuity.json。回放通过引擎会话属性切换，不代表系统输入源或设置窗口的原生验收。

### 多音词终排实验

只对智能音形的纯双拼候选校验多音词。每条候选按自己的标准双拼读音判断，不套用其他候选的切分。例如「否」可读 pǐ，但输入 shi pi 不应因模型偏好「是否」而选错。模型提议阶段已考虑单字读音，终排不再重复扣分，以免误伤「目的」中的「的」。带辅助码的候选不参与校验；纯双拼候选中跳过含用户固定字的词。此处的本地试打副本固定单线程，便于高负载下验证文字，不代表默认线程设置下的延迟。

本地另存的对照构建不改变默认试打入口。若有该构建，可在 nova-macos 目录试打：

    NOVA_APP="$PWD/.scratch/phonoshape-word/Build/Products/Release/Squirrel.app" NOVA_PS_BUNDLED=1 python3 -B scripts/phonoshape/try.py --context 这根神经

在英文键盘输入 uipiufjy，确认「是皮神经」。按空格后输入 uiys/ciys/，确认两次斜线均未提交，最后再按空格。

### 同键上屏对照

指定待测开发版的 NOVA_APP，在两个隔离会话内对同一批句子输入完整双拼并按空格。一句只测一种组合，按顺序轮换四种键位和三套辅助码。脚本拒绝提前提交、首选与提交不同、输入不配对等情况。输出目录必须不存在。

    python3 -B scripts/phonoshape/test_paired.py
    python3 -B scripts/phonoshape/paired.py "$out/paired" --split eval2 --stride 4

paired.json 分开统计新增正确（gain）与原先正确、现在错误（loss），changes 保留两端结果。different_prefix 只计最终均正确、但中间某个完整音节末的首选曾不同的句子，不表示该步一定有错。该对照用于定位开发分片的退步，不替代同句全组合门禁或延迟测量。

### V5 性能对照版

默认试打仍选择 V5。仅比较性能时，使用同一份 V5 的宿主、模型、词库和离线包。对照版在音形段不再创建普通整句、英文和单字组词三个仅转发候选的过滤协程；英文词库仍同步，切换方案后若有旧的全拼切分记录仍由原入口清理。不改打分、模型缓存或全局垃圾回收策略。

本地已准备性能版时，可在 nova-macos 目录临时指定副本，不修改默认输入法：

    NOVA_APP="$PWD/.scratch/phonoshape-v5-perf/Build/Products/Release/Squirrel.app" NOVA_PS_BUNDLED=1 python3 -B scripts/phonoshape/try.py

用下方生成的语料和各自的 NOVA_APP（同时设置 NOVA_PS_BUNDLED=1）分开回放。每次换一个输出目录，按基线、性能版、性能版、基线的顺序串行运行。合并分位数时用每键原始耗时，不取各轮分位数的平均。

    NOVA_PS_PERF=1 python3 -B scripts/phonoshape/benchmark.py "$out/corpus" "$out/continuous" --split eval2 --stride 4 --mixed-only
    python3 -B scripts/phonoshape/benchmark.py "$out/corpus" "$out/confirm" --split eval2 --stride 16 --mixed-space

第一项不按空格，统计末键首选和连续键延迟。第二项关闭学习，每句按空格，统计实际提交；字母键和空格键分开计时，空格单列在 random-space 的 space 下。两者不合并。性能改动必须另跑同句试打，并用 compare-prefix.py 的 --strict 核对所有模式的逐键状态，而不只是整句命中率。

### V5 行为

- 连续混输时，若只多出一个未完成键，保留上一键选出的文字，编码区仍显示新键。若新切分借用了上一音节的辅助码，且词典证据明显变弱，允许上一首选参与这一键的比较。下一键重新消歧，不锁字；显式辅助码和词块选择仍优先。
- 候选生成完毕后仅向面板传递文字，暂停翻页不再保留每次计算的切分图。只复用被淘汰且尚未被其他路径引用的临时节点，不改变宿主的垃圾回收策略。
- 生成下方语料后，可单独复测随机混输。延迟只覆盖引擎处理按键，不含系统事件和绘制。独立 Lua 脚本报告每键分配量，不是宿主常驻内存；比较两个版本时保持输入相同，并用 cmp 核对两份路径输出。

      NOVA_PS_PERF=1 python3 -B scripts/phonoshape/benchmark.py "$out/corpus" "$out/mixed" --split eval2 --stride 4 --mixed-only
      awk 'NR%10==1 && NR<=500' "$out/corpus/zrm-zrm-random.in" | lua scripts/phonoshape/beam-trial.lua "$NOVA_APP/Contents/SharedSupport" > "$out/paths.txt"

### V4 行为

- 混输时，新输入的完整音节通常优先于旧首选。若旧首选与词典最优路径一致、以多字词结束，且新切分的词典分数明显更低，才允许旧词与新两键音节竞争。前后带有相同位数辅助码的歧义切分仍交给模型比较。自然码双拼配自然码辅助码试打 ybvduilmzihrwbzj，再退格重输 j，检查「又是连环赞」能否稳定上屏。
- 只有完整输入恰好对应一个随包名称时才追加整词证据。句中片段不追加，显式辅助码照常筛字。自然码输入 moqima，上文「我正在使用」与「我们俩配合得」应分别出现「墨奇码」和「默契吗」。
- V3 的按需索引、个人偏好隔离及试打方式不变。回看旧版请同时指定 NOVA_APP 和 NOVA_PS_BUNDLED=1。

### V3 行为

- 第一次按键不再为每条索引记录创建对象。音形解码器按需查词，普通双拼继续使用自己的词库与状态。
- 构建时，index.py 的 --metadata . 选项从产品标题和内置方案名称生成 nova_aux/phonoshape.names。仅有完整读音的名称参与音形排序，不强制置顶。缺此文件仍可使用基础词典。
- 连续混输时，若下一键改变末尾切分，保留上一条已完成的读音和辅助码路径参与比较。要明确筛字仍用 /。若末尾已组成词典多字词，不用这条待定路径与它竞争。显式边界、锁定和用户已选词块优先。

### V2 行为（保留）

- 输入 nih 时，编码区仍保留 h，但可保持前缀「你」。继续到 nihk 出「你好」。此时若直接按空格，会提交面板所示内容，不把待定键写入学习记录。需要明确按单辅筛选时可加 /。强单辅仍可直接胜出，如自然码 vfj。
- / 优先确认当前可见末字的合法辅助码范围，不锁汉字。若末字是纯音，优先尝试不跨越已有边界的解，再以双辅优先。自然码 qybawfjmfaa/gzwo 可连续输入「请把文件发给我」。退格删掉斜线即解除该处约束。
- 内置逐字模型为混输路径按读音和形码筛选候选。纯音与混输使用各自的前缀缓存。模型未就绪或不支持逐字提议时，保留词典路径；通用 BPE 模型仍可终排。
- 只在确认时更新独立选择文件。手动选字比默认确认权重高，默认确认达到上限后不再累积。改用旧开发版时显式指定旧 NOVA_APP 和 NOVA_PS_BUNDLED=1。

## 验证

    export NOVA_APP="$PWD/.scratch/phonoshape-v5/Build/Products/Release/Squirrel.app"
    out=$(mktemp -d)
    lua scripts/test-phonoshape.lua
    python3 -B scripts/phonoshape/test_index.py
    python3 -B scripts/phonoshape/test_long_mixed.py
    python3 -B scripts/phonoshape/test_benchmark.py
    lua scripts/phonoshape/graph.lua "$NOVA_APP/Contents/SharedSupport"
    export NOVA_PS_BUNDLED=1
    python3 -B scripts/phonoshape/check.py "$out"
    python3 -B scripts/phonoshape/test-isolation.py --stress
    python3 -B scripts/phonoshape/corpus.py "$out/corpus" --plugins "$NOVA_APP/Contents/SharedSupport/plugins" --matrix
    python3 -B scripts/phonoshape/benchmark.py "$out/corpus" "$out/control" --split eval2 --stride 3 --pair-only
    NOVA_PS_PERF=1 python3 -B scripts/phonoshape/benchmark.py "$out/corpus" "$out/bench" --split eval3 --stride 3

graph.lua 按四张双拼键表枚举音节，取首选字的第一组双辅，检查单辅加斜线、双辅加斜线、大写、反引号四条路径上的全部返回候选。每隔二十个音节检查连续强制消歧前缀的逐键输入和删除，对照无缓存的全量重算。此项不加载语言模型。check.py 走真实 librime 和主模型，检查候选、上屏、退格撤销和学习文件，并输出 matrix.xml 与可复用的 matrix.in、matrix.out。

评测输入由相邻 nova-eval 仓库生成。上文中的引号为原文，不按 CSV 引号解析。旧输入流若与语料 ID、上文或组合不符，须重新生成。随机混输固定以语料 id 为种子；调试用 eval0，纯拼对照用 eval2，五组对照用 eval3，评测分片每三句取一条。去掉 --stride 可测完整分片；--split all 包含调试样本，不能作为盲测。--layout 与 --shape 选择一种组合。必须串行跑，避免同时使用主模型的其他任务干扰。计时包含每次 process_key，不含进程启动、菜单读取和结果写盘。结束后保留所需报告并清理临时输出。

benchmark.py 在临时输出目录保留 report.json 和纯双拼的 0.trace。后者只在评测程序中产生，按数字语料 ID 保存末键的读音、模型提议、选择编号、词尾和各候选；不记录前文。proposed 是收到等长读音模型提议的句数；missing_top 是其中模型首提议在合并后消失的句数（不要求排第一）；in_candidates 是目标句在最多 8 条终选之内的句数。报告另列 P99、峰值和超过 50 毫秒的按键总数。计时不删除离群值。

test-isolation.py 使用临时生成的高频普通拼音记忆，对照其有无时音形的首选和整棵词块树；--stress 用一批不同读音、相同上文的句子填满逐字模型前缀树，要求至少发生一次重试且不丢模型首提议。该压力测试使用内置 Nova-1，模型或缓存容量变化时需重新核实覆盖。

NOVA_PS_PERF=1 时，评测进程为超过 50 ms 的按键在各组日志输出 slow_key、样本编号、键序、墙钟微秒、进程 CPU 微秒。多线程进程的 CPU 时间可高于墙钟时间。ps_tree_retries 只统计音形提议阶段的容量重试，不统计终排重建。两项诊断都只在评测中主动启用。

离线包校验脚本 verify-package.sh 接收归档路径、预先核对的整包 SHA-256。只解压通过哈希与格式校验的归档，使用当前双端校验器及旧版校验器。Windows 回放还需要在专用测试机编译本次的 rime.dll 和前端。源码资料中的 README.txt 说明了构建与对拍方法。

## 首键延迟对比

用 python3 -B scripts/phonoshape/first-key.py "$before_app" "$after_app" "$out/cold" 比较两份已构建的 app。默认做六对独立进程回放，轮流交换先后顺序。first.json 保留每次首次输入 n 的 process_key 毫秒数和中位数；不含进程启动、界面绘制，文件系统缓存可能已预热。两版都使用包内资源。该指标不替代 benchmark.py 的连续按键 P95。

## 扩展逐键试打

从 nova-macos 根目录运行。以下脚本默认读取上面的 .scratch 开发构建，始终使用包内 Lua、键表和模型。每个命令单独执行，输出目录沿用上面的临时目录。需要相邻的 nova-eval 仓库。

    python3 -B scripts/phonoshape/terminal-trial.py "$out/tty"
    python3 -B scripts/phonoshape/interaction-trial.py "$out/edit"
    python3 -B scripts/phonoshape/collision-trial.py "$out/hard"
    python3 -B scripts/phonoshape/position-trial.py "$out/pos"
    python3 -B scripts/phonoshape/position-trial.py --separated "$out/sep"
    python3 -B scripts/phonoshape/long-trial.py "$out/long"
    python3 -B scripts/phonoshape/long-mixed.py "$out/long-mixed"
    python3 -B scripts/phonoshape/trial.py "$out/field"
    python3 -B scripts/phonoshape/audit-trial.py "$out/field"
    python3 -B scripts/phonoshape/trial.py --coverage "$out/coverage"

- terminal-trial 通过伪终端驱动 try.py，每组连续输入，按键、首选与实际提交保存在 terminal.jsonl。记录文本命中率，不以进程退出码代表文字全部命中。
- interaction-trial 检查编号、聚焦、局部编辑、退格重打、标点、网址、上下文和专名。collision-trial 从包内词典选取每组 64 个可切为双音节或单字双辅的重码，检查显式消歧、边界与恢复。附带的上下文对照只断言提交行为，不把专名首选算作硬约束。两者输出 JUnit XML 与逐键 JSONL，断言不符时退出码为 1。
- position-trial 逐字移动唯一加辅的位置，对照单辅、双辅、是否加斜线和纯双拼。--separated 只测非首字的单辅加斜线，在该字之前补音节分隔符，以便区分跨音节双辅重切与选字错误。统计目标句是否命中；按键或提交行为异常时退出码为 1。
- long-mixed 使用 eval0 至 eval2 中全部不少于 25 字的句子，按长度和编号排序，轮流分配给 12 种组合。每句只测一次随机混输，不使用 eval3。两版分别回放后，运行 python3 -B scripts/phonoshape/long-mixed.py "$after" --compare "$before" 生成 paired.json。比较实际提交、所有音节末键、丢失已输入目标前缀的键数，以及两版两端均正确区间内的暂变次数。不是逐组合全量验收。
- long-trial 从 eval0 取 12 条长句，每种组合一条。分别测纯双拼、随机混输和逐字双辅加斜线，退格重输末两音节，并测试句中插入再删除。核对原键、首选、备选和提交；前缀暂变率的分母仅计两端均正确的音节间隔，版本之间可能不同。
- trial 默认在 eval1 每个领域按长度取两个分位点，另加四条长句。四套普通双拼与十二套音形使用同一批句子。每种音形组合测试纯双拼、逐字单辅、逐字双辅、按语料编号随机混输、逐字双辅加斜线。cases.jsonl 中 correct 比较实际提交全文，faults 记录按键与硬约束异常，jumps 记录两个音节末尾都正确、两者之间曾丢失正确前缀的情况。进程完成不代表上述指标达标。
- audit-trial 读取默认试打的逐键记录及同一构建的词典。只在普通与音形两边的前后两个音节末尾都正确时比较中间键；普通双拼记录按三种辅助码复用。强制模式中，从第一个斜线到空格，逐键检查首选、返回的备选和提交是否满足此前锁定的读音及辅助码，不要求锁定汉字。输出 audit.json，违反约束时退出码为 1。
- --coverage 将所有语料编号轮流分配给 12 种组合与 4 种非强制打法，每句只测一次。各组句子不同，不能据此比较方案优劣。包含开发分片，不作盲测或计时验收。请另用 benchmark.py 串行测延迟。

两份同句试打目录均跑过 audit-trial 后，运行 python3 -B scripts/phonoshape/quality-gate.py "$before" "$after"。脚本拒绝缺项、重复或输入不同的记录，逐组合检查纯音、双辅、混输和强制命中，并检查前缀暂变率及普通双拼提交是否变化。结果在新版目录 quality.json，失败退出码为 1。全语料逐组合对拍另用 benchmark.py --split all --layout 指定双拼、--shape 指定辅助码，分别串行运行，不能以轮转抽样替代。

用 python3 -B scripts/phonoshape/compare-prefix.py "$before" "$after" 对比两份同句试打记录。脚本按当前语料和码表复原音节边界，校验每次按键，只在两个版本的前后端点均正确时统计共同区间。输出 prefix.json，列出暂变消除数、引入数及仅单侧端点正确的区间数。普通双拼的任一逐键记录不同会以非零状态退出。

这些试打不更改系统输入源，不写真实用户词库。归档所需结果后删除临时输出。

## 约束

停用插件后仍保留原方案设置和独立的 nova_phonoshape_choices.tsv。模型不可用时保留字典排序。当前未实现全拼、自定义码表、简拼混输或词块增强钩子的组合。候选按字建立可编辑区间，词典匹配及学习按词保留。未完成输入和无法解析的尾部保留原键，不在普通拼音解码器中做纠错。
