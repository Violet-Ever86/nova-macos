# NOVASTAGE 1 · v2-pre

插件根目录可放一份 `stage.novafx`。清单的 `files` 登记该附件和所有引用文件的 SHA-256。附件只描述绘图和参数，不执行脚本。共享解析器在 [nova_stage.h](../include/nova_stage.h)，用例在 [test_stage.cc](../tests/test_stage.cc)。

下面的示例需要带外框的 `skin.yaml`，其 `frame_padding` 顶部至少为 80 个逻辑像素。

```text
NOVASTAGE 1
height 80
wave 12 12 42 6 32
pulse 24 32 16 450
emit 8 8 70 3 1 8 20
meter 0 72 96 6 16 1
```

使用无 BOM 的 ASCII，最多 16 KiB，换行用 LF 或 CRLF，末尾换行可省略。首行严格匹配，第二行为 `height N`。高度为 1–512，不能大于静态框体顶部留白。当前框体留白上限为 256。之后按绘制顺序放 1–32 条指令。每行以一个或多个半角空格分隔，参数为不带正号的十进制整数。拒绝首尾空格、注释、空行、重复的发射器、未知指令和额外参数。

| 指令 | 参数顺序 | 行为 |
| --- | --- | --- |
| image | layer align x y w h | 以目标宽高绘制图片，可横向平铺 |
| blink | layer align x y w h periodMs durationMs | 周期性显示一张叠图，时长不超过周期 |
| gather | layer align x y w h threshold durationMs count | 首次达到阈值聚合为目标图，本次输入持续保留 |
| wave | left right y amplitude speed [notes size perNote] | 自适应宽度的连续波形，可随键入让粒子逐个聚合成音符 |
| sparkle | left right y h count | 区域闪光 |
| ripple | left right y h count | 水平波纹 |
| emit | left right y rate extra cap speed | 每秒常驻数量 0–20，逐键增加 0 或 1，滚动一秒上限 1–32 且不低于常驻数量 |
| pulse | x y radius durationMs | 键入触发径向脉冲 |
| halo | x y radius releaseMs basePercent peakPercent | 常驻光晕，连续键入时逐渐增亮，停键后回落 |
| meter | x y width height steps style [anchor] | 样式 0 为条形，1 为琴键。可选 anchor 取 0 或 1 |
| wake | dx dy widthPercent height durationMs count colorA colorB | 键入时在正在输入的主词块下方扩散粒子涟漪，每份附件最多一条 |

除 wake 外，坐标以外框左上角为原点。x、y 为 −512 至 512，left、right 为 0–512，w、h 为 1–512。align 的 0、1、2 表示左对齐、居中、右对齐，3 仅用于 image 平铺。layer 为 1–16，精确引用已在静态皮肤和清单登记的 `layer-N.png`。时长和周期为 50–60000 毫秒。threshold、steps、radius、amplitude 为 1–128，speed 为 1–256。gather、sparkle、ripple 的 count 为 1–1024，整份附件所有指令的 count 合计最多 2048。

### 常驻光晕

`halo 61 45 25 1400 32 92` 在中心点 (61, 45) 周围绘制半径为 25 个逻辑像素的动态光晕。曲线围成的光带发光，内圈透明，保留底图。空闲时轮廓仍会浮动，基础亮度为 32%。连续键入时亮度逐渐累积，最高为 92%。停键后用 1400 毫秒回落到基础亮度。

`halo` 要求恰好六个整数。x、y 为 −512 至 512，radius 为 1–128，releaseMs 为 50–60000 毫秒。亮度须满足 `1 ≤ basePercent < peakPercent ≤ 100`。每份附件可使用多条 `halo`，不占用粒子预算。原有 `pulse` 仍按四参数格式触发单次脉冲。旧版解析器会拒绝含 `halo` 的整份声明。

### 波形上的音符

`wave 84 86 51 7 32` 只绘制波形。可选的 `notes size perNote` 必须同时提供。`notes` 指定总进度份数，每累计 `perNote` 次键入完成一份，粒子用约 450 毫秒聚合成形。两个参数的取值范围均为 1–128。音符期望高度 `size` 为 4–32 个逻辑像素。旧版解析器只接受五个参数。

每次输入开始时，渲染器预先随机生成一组总权重为 `notes` 的排列。权重 1 表示单音符，权重 2 表示连梁双音符。初始窗口越窄，越倾向于生成双音符。单音符随机采用四分、八分或十六分音符。双音符始终占两份，第一份显示左侧符头，第二份补上右侧符头和连梁。连梁可以上扬或下倾，采用单梁或双梁，搭配空心或实心符头。

例如 `wave 84 86 51 7 13 8 11 2` 每两次键入完成一份。若随机排列为 `112121`，六组音符合计八份，依次在第 2、4、8、10、14、16 键完成。其中两组双音符分别在第 6、12 键先出现左侧符头。

音符从左向右出现，随波形起伏并独立浮动。窗口宽度变化只调整布局，分组和进度保持不变。达到 `notes × perNote` 次键入后保留全部音符，直到输入窗口隐藏才重置。

### 进度指示位置

`meter` 的 x 始终相对主框水平中心。省略 anchor 或设为 0 时，y 从上沿顶部量至进度指示顶部，沿用原有布局。设为 1 时，宿主提供编码行与主词块行的实际间隙，y 表示进度指示中心相对于间隙中线的偏移，向下为正。高度超过间隙时压缩至可用高度，没有间隙则不绘制。

例如 `meter 0 0 68 7 16 1 1` 在行间居中绘制 16 格琴键。x、y 范围仍为 −512 至 512，width、height 为 1–512，steps 为 1–128。旧版解析器只接受六个参数，兼容旧版时请省略 anchor。

### 主词块涟漪

`wake 0 1 140 12 750 22 52479 16763904` 将涟漪中心放在键入时主词块底边中点下方 1 个逻辑像素，最大宽度为词块宽度的 140%。涟漪在框体内绘制，可超出上沿区域。参数范围如下。

| 参数 | 取值 |
| --- | --- |
| dx、dy | −512 至 512 个逻辑像素，向右、向下为正 |
| widthPercent、height | 最大宽度为词块宽度的 10% 至 300%，高度为 1 至 64 个逻辑像素 |
| durationMs、count | 持续 100 至 3000 毫秒，每次 1 至 96 个粒子 |
| colorA、colorB | 不透明 RGB，按 0 至 16777215 的十进制整数填写，示例对应 `#00CCFF` 和 `#FFCC00` |

宿主传递会话编号、累计键入数和单调时间。wake 还需要正在输入的主词块矩形。每次键入按当时的位置生成涟漪，缺少该矩形时跳过这次涟漪。重绘、重复快照和变更选项均不加数。跳过中间帧仍能触发跨过的阈值。隐藏或切换会话即清零。不同附件独立调度，取最小的非零重绘间隔。缺少必要组件、附件非法或系统关闭动画时保留静态前景。Windows 已实现播放，共享层只解析声明。旧版解析器会拒绝含未知指令的整份附件，兼容旧版时请移除 wake。
