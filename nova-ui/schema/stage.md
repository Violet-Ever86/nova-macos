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
| wave | left right y amplitude speed | 自适应宽度的连续波形 |
| sparkle | left right y h count | 区域闪光 |
| ripple | left right y h count | 水平波纹 |
| emit | left right y rate extra cap speed | 每秒常驻数量 0–20，逐键增加 0 或 1，滚动一秒上限 1–32 且不低于常驻数量 |
| pulse | x y radius durationMs | 键入触发径向脉冲 |
| meter | x y w h steps style | 居中偏移 x，样式 0 为条形，1 为琴键 |

坐标以外框左上角为原点。x、y 为 −512 至 512，left、right 为 0–512，w、h 为 1–512。align 的 0、1、2 表示左对齐、居中、右对齐，3 仅用于 image 平铺。layer 为 1–16，精确引用已在静态皮肤和清单登记的 `layer-N.png`。时长和周期为 50–60000 毫秒。threshold、steps、radius、amplitude 为 1–128，speed 为 1–256。每条指令的 count 为 1–1024，整份附件合计最多 2048。

宿主仅传会话编号、累计键入数和单调时间。重绘、重复快照和变更选项均不加数。跳过中间帧仍能触发跨过的阈值。隐藏或切换会话即清零。不同附件独立调度，取最小的非零重绘间隔。缺少必要组件、附件非法或系统关闭动画时保留静态前景。Windows 已实现播放，共享层只解析声明。
