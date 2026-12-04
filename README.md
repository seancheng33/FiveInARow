# 五子棋 Gomoku

<p align="center"><img src="icon.png" width="120" alt="icon"></p>

<p align="center">当前版本 <b>0.9.0（预览版）</b> · Godot 4.2.2 · Windows / Web</p>

Godot **4.2.2** 五子棋。人机对战（入门 / 简单 / 普通 / 困难 / 专家五档）、AI 观战、
五套可切换界面主题、对局计时与结算、程序化合成的音效。界面全部由容器布局驱动，窗口可自由缩放；
AI 在后台线程思考，不会卡住界面。支持局域网双人联机（主机权威同步，见文末）。

## 运行

用 Godot 4.2.x 打开本目录的 `project.godot`，按 F5 即可。

或用命令行：

```bash
godot --path <本目录> 
```

## 操作

| 操作 | 说明 |
|---|---|
| 鼠标左键 | 落子，悬停会显示半透明预览 |
| 右侧栏 | 用时、手数、AI 实际层数、悔棋/重开/外观/返回都在这里 |
| 「外观主题」按钮 | 主菜单和对局右侧栏都有，点开弹出主题选择框，立即生效并记住 |
| 「音效开启 / 关闭」 | 主菜单底部，一键静音，选择会记住 |
| `R` | 重新开始当前对局 |
| `U` | 悔棋（人机模式下会一次撤掉双方各一手） |
| `Esc` | 返回主菜单 |
| 结束面板 | 再来一局 / 悔棋 / 返回菜单 |

## 规则

- 15×15 棋盘，黑先，横竖斜任意方向**连续五子及以上**获胜（长连也算胜）。
- 棋盘下满且无人五连判平局。
- 采用无禁手规则：黑方不判三三、四四、长连禁手。若要做竞技连珠规则，只需在 `GameCore.place()`
  里增加禁手校验。

## 目录结构

```
project.godot            工程配置（1160x760，canvas_items 拉伸；Ui 自动加载）
main_scene.tscn          入口场景，只挂一个 MainMenu 实例
scenes/
  main_menu.tscn         主菜单（国画背景 + 行楷标题）+ 五档难度面板
  theme_picker.tscn      外观主题弹窗（菜单与对局共用）
  board.tscn             对局界面（顶栏 / 棋盘 / 底栏 / 结束面板）
scripts/
  main_menu.gd           菜单逻辑：选模式 → 选难度 → 创建对局
  board.gd               对局控制器：输入守卫、AI 调度（后台线程）、界面刷新
  board_canvas.gd        棋盘绘制与坐标换算（只画不判）
  game_core.gd           纯规则层：落子、五连、平局、悔棋、快照（无渲染无输入）
  ai_base.gd             AI 基类：棋盘转换、候选点生成、落点评分
  difficulty.gd          五档难度的唯一数据表（级别 → 层数 / 时间预算）
  random_ai.gd           随机（测试基准）
  defensive_ai.gd        一层启发（抢五连 / 堵五连 / 棋型评分，测试基准）
  advanced_ai.gd         五档共用的引擎：Minimax + Alpha-Beta + 迭代加深 + 时间预算
  pattern_detector.gd    棋型识别（支持跳三、跳四）
  ui_palette.gd          五套界面配色的数据表（唯一配色来源）
  ui_skin.gd             外观单例 Ui：Theme / 棋盘样式 / 渐变背景 / 行书标题 / 黑体按键
  sfx.gd                 音效单例 Sfx：懒加载 wav / 播放器轮转 / 开关持久化 / 按钮自动挂音
  theme_picker.gd        主题弹窗逻辑（颜色圆点 + 名称 + 描述 + 当前标记）
assets/
  fonts/MaShanZheng-Regular.ttf   行楷标题字体（SIL OFL 1.1，可商用）
  art/bg_shanshui.png             主菜单国画山水背景
tests/                   功能测试与 GUI 驱动（不参与导出）
```

### 分层约定

- **规则**只写在 `game_core.gd`。它不依赖场景树，可以 `GameCore.new()` 直接构造来写单测。
- **绘制**只写在 `board_canvas.gd`，它拿 `GameCore` 引用读数据，不改数据。
- **流程**（谁该走、AI 什么时候动、面板什么时候弹）只写在 `board.gd`。
- AI 通过 `get_next_move(board_state: Array, player_type: int) -> Vector2i` 接收一份**快照**，
  不持有真实棋盘，因此可以在子线程里安全运行。

## 结算表现

分出胜负后，棋盘区会依次叠上三层（自下而上）：

```
棋盘（最后一手红点 + 获胜五子高亮环）
Dim      遮罩，按主题给色（浅色主题只压 10%，莓夜压 14%）
BigChar  毛笔行书大字：胜 / 负 / 平，字面约 6.2 格高 7 格宽，落在棋盘上半部分
Result   结果卡片，水平居中于棋盘区（不是窗口），贴底
```

大字是**从玩家角度**给的：人机对战里你赢就写「胜」、AI 赢就写「负」、满盘无五连写「平」；
观战和双人局没有"我方"，出现胜负时写「胜」。

## 音效

全部由代码合成（`numpy` 生成正弦 + 噪声 + 包络，导出 16bit/44.1k 单声道 wav），
没有任何外部素材，也就不存在版权问题。生成脚本在会话目录的 `audio/gen_sfx.py`。

| 音效 | 触发 | 做法 |
|---|---|---|
| 落子（黑 / 白） | 每次落子 | 噪声 attack + 快速衰减的实音，黑 880 Hz、白 1180 Hz，闭眼听得出谁下的 |
| 胜利 | 你赢了 | 四音上行琶音 C5-E5-G5-C6，带泛音、留余韵 |
| 失败 | 你输了 | 两音下行 G4-E♭4 |
| 平局 | 满盘无五连 | A4 单音两落，平静收尾 |
| 按键 | 任意按钮 | 0.05 秒的高频「嗒」，音量压到 -13 dB |

实现：`scripts/sfx.gd`（自动加载单例 `Sfx`）管懒加载、4 个播放器轮转、开关与持久化。
按键音不用逐个连——它监听 `get_tree().node_added`，任何 `BaseButton` 进树就自动挂上，
动态创建的按钮（主题弹窗的行按钮）也一样。

开关存在 `user://settings.cfg` 的 `[audio]` 段，和主题共用同一个文件但各写各的键。

## 外观主题

主菜单和对局右侧栏都有「外观主题」按钮，点开是一个居中弹窗，5 套主题各一行（颜色圆点 + 名称 + 描述 +
当前标记），点一下立即换肤且不用关弹窗就能对比。选择存在 `user://settings.cfg`，下次启动沿用。

| 主题 | 界面 | 棋盘 | 气质 |
|---|---|---|---|
| 樱雾 Sakura Mist | 米白偏粉 · 桃粉强调 | 浅樱木色 · 大圆角 | 最柔最粉，长时间看不累 |
| 暖木 Warm Wood | 奶油底 · 珊瑚红 | 焦糖木面 + 胡桃木外框 | 像真实棋具，最耐看 |
| 莓夜 Berry Night | 深莓紫底 · 霓虹粉 | 暖米色「纸」 | 反差最大，适合做封面 |
| 和纸 Washi Beni | 米纸底 · 朱红 · 宋体 | 米黄纸感 · 直角细边 | 像装帧考究的棋谱 |
| 樱木 Sakura Wood | 樱雾的粉色界面 | 暖木的木质棋盘 | 粉色氛围 + 木质质感 |

### 主菜单外观

主菜单是三层叠出来的，全部跟着主题走：

```
Bg   (ColorRect)   主题底色
Art  (TextureRect) 国画山水，按主题染色（莓夜会乘成暗紫"夜山"）
Veil (ColorRect)   一层主题色薄膜，保证文字永远读得清
```

标题「五子棋」用**马善政毛笔行楷**（`assets/fonts/MaShanZheng-Regular.ttf`，SIL OFL 1.1，
可免费商用），字号 92 并加一层反向柔影，压在云雾上也立得住；
**所有按键统一黑体**（`SystemFont` → SimHei 优先，回退到其它无衬线黑体族），
在 `ui_skin.gd` 里显式挂在 `Button / OptionButton / PopupMenu` 上。

实现方式：`ui_palette.gd` 只存颜色字符串，`ui_skin.gd`（自动加载单例 `Ui`）把它们编译成
`Theme` + `StyleBoxFlat`，并广播 `changed` 给棋盘画布和背景。加一套新主题只需要往
`ui_palette.gd` 的数组里加一条字典，不用改任何界面代码。

> 注意：外观脚本故意不写 `class_name` —— `Skin` 是 Godot 内置类名，会与原生类冲突。

## AI 五档

五个难度就是五层搜索，同一套引擎、同一个评估函数，只改搜索深度：

| 难度 | 层数 | 时间预算 | 实测每步 | 玩家感受 |
|---|---|---|---|---|
| 入门 | 1 层 | 120 ms | 秒回 | 只看眼前一手，会堵五连但不太会做杀 |
| 简单 | 2 层 | 220 ms | < 0.2 s | 会算两步，常见陷阱能躲 |
| **普通（默认）** | 3 层 | 700 ms | ≈ 0.5 s | 会做杀棋，节奏舒服 |
| 困难 | 4 层 | 7 s | ≈ 6 s | 明显更强，每步要等几秒 |
| 专家 | 5 层 | 17 s | ≈ 15 s | 极限档，慎用 |

档位表只有一份：`scripts/difficulty.gd` 的 `LEVELS`。菜单按钮、对局侧栏、测试全部读它，
加档改档只动这一处。

为什么最高只到 5 层：`tests/depth_probe` 实测每多一层耗时约 ×6~8，6 层≈2 分钟、
7 层≈12 分钟、8 层≈1.5 小时。纯 GDScript 的天花板就在这里，所以专家档定为 5 层。

侧栏的「AI 深度」显示的是**这一手实际算到第几层**（`AdvancedAI.last_depth`），
不是设置值——选了 5 层却因为超时只算到 4 层，界面上会如实显示 4 层。

搜索跑在子线程里，再慢也不会卡住界面（帧间隔稳定 17~18 ms）。

搜索的几个要点（也是它不会卡死的原因）：

- 直接在扁平棋盘上 make/unmake，不再每个节点深拷贝整盘；
- 每个节点都检查时间预算，到点回退到上一层已完成的结果（半层结果整层丢弃）；
- 根节点与内部节点共用同一套棋型评分排序后截断宽度——早期内部节点用"邻接密度"排序，
  导致搜索里模拟的对手比真实对手弱，深度越深反而越容易被反杀；
- 叶子评估把棋盘预先切成 88 条直线，单遍扫描计分。

## 导出与分发

### 前置：导出模板

模板放在 `%APPDATA%\Godot\export_templates\4.2.2.stable\`，四个文件：

```
windows_debug_x86_64.exe      Windows 调试
windows_release_x86_64.exe    Windows 发布
web_debug.zip                 Web 调试
web_release.zip               Web 发布
```

目录名必须是 `4.2.2.stable`（版本号 + 状态），否则编辑器找不到。

### Windows

```bash
godot --headless --path . --export-release "Windows Desktop" \
  "E:/godot/GomokuFiveInARow/dist/gomokufive.exe"
```

**输出路径要写绝对路径**。写相对路径（`dist/gomokufive.exe`）时，Godot 传给 rcedit 的也是
相对路径，rcedit 找不到文件 → 报 `Could not create child process: rcedit` →
随后 `无法以读写模式打开 gomokufive.tmp` → 导出失败。

写图标和版本信息要用 **rcedit**，它是外部程序，需要在编辑器设置里填路径：

```
编辑器设置 → 导出 → Windows → Rcedit
或直接改 %APPDATA%\Godot\editor_settings-4.tres：
export/windows/rcedit = "D:/program files/Godot_v3.5.2/rcedit-x64.exe"
```

没配 rcedit 也能导出成功，但 exe 会是 Godot 默认图标、没有版本信息。
配好之后验证：`(Get-Item dist/gomokufive.exe).VersionInfo` 应能看到产品名与 0.9.0.0。

### Web

```bash
godot --headless --path . --export-release "Web" "dist/web/index.html"
```

产物 9 个文件：`index.html` / `index.js` / `index.wasm` / `index.pck` / `index.worker.js` /
`index.audio.worklet.js` / 三个图标 PNG。

**部署时必须让服务器发这两个头**，否则游戏停在
「The following features required to run Godot projects on the Web are missing」：

```
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

原因：Godot **4.2** 的 Web 模板只有线程构建，wasm 里直接引用 `SharedArrayBuffer`，
而浏览器只在「跨源隔离」页面上放开它。导出预设里的 `variant/thread_support=false`
在 4.2 不起作用（4.3 之后才有真正的无线程模板）。

`python -m http.server` 不带这两个头，**不能**用来测 Web 版。用项目里的脚本：

```bash
python tools/serve_web.py            # 默认 dist/web，端口 8060
python tools/serve_web.py --port 9000
```

然后浏览器打开 http://127.0.0.1:8060/ 。

## 测试

测试全部在 `tests/` 下，不参与导出。

```bash
# 功能测试（195 项断言：规则 / AI / 流程 / 计时 / 主题 / 字体 / 音效 / 界面结构 / 联机入口）
godot --headless --path . res://tests/test_runner.tscn
# 退出码 0 = 全绿

# 连接层回环测试（37 项：建服 / 握手 / 昵称交换 / 双向消息 / 心跳 / BYE 断开 / 超时 / 端口冲突 / 坏包免疫）
# 同进程造 host+guest 两个实例走真实 ENet，不需要第二台机器
godot --headless --path . res://tests/net_probe.tscn

# 联机对局回环测试（56 项：权威落子 / 回合守卫 / 连点 / 悔棋 / 重开 / 认输 / 结算视角 / 断线）
# 同进程造两个真实 Board + 两个 NetPeer，下完整局验证两端一致
godot --headless --path . res://tests/net_match_probe.tscn

# 联机大厅 GUI 截图（真窗口，写到 tests/shots/l1~l3）
godot --path . res://tests/lobby_shot.tscn

# 联机对局 GUI 截图（真窗口，写到 tests/shots/m1_online_board / m2_online_result）
godot --path . res://tests/net_match_shot.tscn

# 真窗口交互 + 截图（截图写到 tests/shots/）
godot --path . res://tests/gui_driver.tscn

# 人机对战卡顿检测（记录帧间隔）
godot --path . res://tests/gui_ai_driver.tscn

# 逐主题截图（5 套各拍主菜单 / 对局 / 结束面板，写到 tests/shots/）
godot --path . res://tests/theme_shots.tscn

# 搜索深度极限实测（不同时间预算下能算到第几层）
godot --headless --path . res://tests/depth_probe.tscn

# 棋力对拼（可改 tests/match_probe.gd 里的局数与预算）
godot --headless --path . res://tests/match_probe.tscn

# 困难档根节点候选诊断（打印静态分 / 搜索值对照表）
godot --headless --path . res://tests/ai_debug.tscn
```

## 预览版状态

这一版是给试玩和收集反馈用的，功能是完整的，但离正式发布还有几处需要补：

| 项 | 状态 | 说明 |
|---|---|---|
| Windows 可执行文件 | ✅ 已产出 | `dist/gomokufive.exe`（71 MB，pck 已内嵌成单文件）；已含局域网联机，图标 7 档、版本 0.9.0.0 均已写入 |
| 人工测试包 | ✅ 已产出 | `dist/release/gomoku-0.9.0-windows-x86_64.zip`（30.9 MB，exe + 运行说明 + 联机测试指引）；发布到 GitHub Release |
| Web 版 | ✅ 已产出 | `dist/web/`（41 MB，其中 wasm 35.7 MB）；部署端**必须**发 COOP/COEP 头，见下 |
| 应用图标 | ✅ 已补 | `icon.png`（窗口）+ `icon.ico`（7 档尺寸，打进 exe） |
| 版本信息 | ✅ 已补 | `project.godot` 的 `config/version` + 导出预设的 file/product version |
| 第三方许可 | ✅ 已补 | `THIRD-PARTY-NOTICES.md` + `assets/fonts/OFL.txt`（行书字体为 SIL OFL 1.1） |
| 音效 | ✅ 已补 | 落子 / 胜负 / 按键五类，程序化合成，可一键静音并记忆 |
| 全屏切换 | ❌ 无 | 只能拉伸窗口，没有 Alt+Enter 或全屏按钮 |
| 中局退出确认 | ❌ 无 | 误按 Esc 会直接弃局回菜单 |
| 战绩 / 存档 | ❌ 无 | 只持久化主题（`user://settings.cfg`），难度不记、战绩不存 |
| 键盘落子 | ❌ 无 | 只有 R 重开 / U 悔棋 / Esc 返回，棋盘不能用方向键操作 |
| 禁手规则 | ❌ 无 | 无黑棋三三 / 四四 / 长连禁手，属休闲规则 |
| 移动端触摸 | ⚠️ 未验证 | 代码里没有 `InputEventScreenTouch`，理论靠引擎的鼠标模拟，未实测 |
| 字体体积 | ⚠️ 偏大 | 行书字体 4.0 MB 全量打包，只用于标题与结算大字，可子集化到几百 KB |

## 局域网联机（分阶段推进）

| 阶段 | 内容 | 状态 |
|---|---|---|
| P1 连接层 | ENet 建服 / 入服、握手、心跳、双向消息、断线检测、联机大厅 UI | ✅ 已实现（37 项回环测试 + GUI 验收全绿） |
| P2 对局层 | 主机权威落子同步、回合守卫、悔棋 / 重开协商、认输、结算与计时同步 | ✅ 已实现（56 项回环测试 + GUI 验收全绿） |

**当前能做什么**：主菜单点「联机对战（局域网）」进大厅。一方填端口（默认 7654）点「创建房间」，
另一方填房主 IP 点「加入房间」。握手成功后自动进入对局——房主执黑先手，客人执白后手。
所有落子由房主裁定后广播，两端按同一顺序重放；序号由房主统一分配，连点与重复包不会打乱棋盘。
侧栏「悔棋」「重新开始」需对方确认，「认输」直接判负；胜负大字按本机视角显示，
用时以房主时钟为准同步。对方断线时状态栏给出提示，点「返回菜单」即可退出。

实现细节：`scripts/net_peer.gd` 是纯连接层（RefCounted，可在同进程造两个实例回环测试），
`scripts/net_messages.gd` 是 JSON 消息协议，`scripts/net.gd` 是 autoload 门面，
`scripts/board.gd` 通过 `configure_online(net, is_host, my_color)` 注入连接实例与本机颜色。
房主发包统一走 broadcast（房间只有唯一 client，避开 Godot 4.2 `get_packet_peer()` 返回自身 id 的坑）。
防火墙需放行 UDP 7654（ENet 走 UDP，或你自设的端口）。

不打算做（预览版范围外）：复盘回放、棋盘尺寸设置、AI 思考层的更多档位、
公网联机（当前仅局域网，无 NAT 穿透与房间服务器）。
