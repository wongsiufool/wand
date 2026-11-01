# Wand 优化需求文档

| 项 | 内容 |
|---|---|
| 版本 | v0.2（已经 Codex 审计并回填） |
| 日期 | 2026-11-01 |
| 基线代码 | `e5bbbec`（Wand 0.2.0） |
| 状态 | 支持边界已决策（11.1）；第 0 步工程基础已完成（见 6.1）；其余待决问题见 11.2 |
| 路径说明 | 第 0 步起 App 源码移到 `Sources/Wand/`。本文行号以基线 `e5bbbec` 为准，文件名省略目录 |
| 审计报告 | [docs/audit/codex-audit-2026-11-01.md](audit/codex-audit-2026-11-01.md) |

## 1. 背景

Wand 是一个 macOS 菜单栏应用，把 Apple Siri Remote（A1513/A1962、A2540、A2854）变成 Mac 控制器：触控板驱动光标与滚动，实体按键映射为键盘键、组合键、文本输入或打开应用。实现依赖两个非公开机制：

- 私有 `MultitouchSupport.framework`（触控板触点）
- IOKit HID 独占（seize）+ `cghidEventTap` 媒体键截获 + 暂停 `com.apple.rcd`

代码规模约 4.2k 行 Swift，无第三方依赖，无测试，无 CI。分发走 Developer ID 签名 + 公证的 DMG。

## 2. 目标用户与核心场景

从历史映射表（`RemoteAction.legacyMap`）可见，主要用户场景：

| 场景 | 典型操作 |
|---|---|
| S1 终端里的 AI 编程工具（如 Claude Code） | Enter 提交、Ctrl+C 取消、Shift+Tab 切模式、Esc 返回、方向键选候选、按键触发语音输入 |
| S2 演示 / 观影 / 沙发操作 | 光标移动、点击、翻页、打开应用 |
| S3 日常辅助 | 自定义快捷键、输入固定文本 / 斜杠命令 |

## 3. 范围

**在范围内**：缺陷修复、发布流程、工程化（测试/CI/构建）、架构整理、第 7 节列出的新功能。

**不在范围内**：Siri Remote 麦克风/语音采集（音频走 BLE 私有 GATT，应用层不可达，已确认死路）；iOS/tvOS 端；Mac App Store 上架（私有框架不允许）。

## 4. 需求编号与优先级约定

- 编号：`BUG-` 缺陷、`SEC-` 安全、`REL-` 发布、`ENG-` 工程化、`ARCH-` 架构、`FEAT-` 新功能、`NFR-` 非功能。
- 优先级：**P0** 影响正确性/安全/发布，必须先做；**P1** 明显影响体验或稳定性；**P2** 可维护性与增强。
- 验证状态：**已确认**（代码层面确定）、**待实测**（需真机验证）、**审计待定**。

## 5. 缺陷修复与安全（P0 / P1）

### BUG-01 Mac 自带键盘的媒体键被劫持 · P0 · 已确认（逻辑）/ 待实测（现象）

- **现状**：`MediaKeyInterceptor` 在 `cghidEventTap` 截获六类已识别媒体键的 keyDown，不区分来源设备，遥控器未连接时同样生效（`MediaKeyInterceptor.swift:81-137`）。`AppDelegate.handleInterceptedMediaKey` 一律执行遥控器映射并消费事件（`SiriRemoteApp.swift:147-170`）。另外启动时 `RCDControl.suspend()` 暂停 `com.apple.rcd`（`SiriRemoteApp.swift:28`）。
- **影响**：Wand 运行时，按 Mac 键盘音量+ 实际触发遥控器 volumeUp 的映射（默认 ↑ 键）；键盘播放/暂停也失效。
- **需求**：只拦截遥控器来源的媒体键。键盘等其它来源的媒体键必须原样放行，系统行为不变。
- **验收**：
  1. Wand 运行时，内建键盘/外接键盘音量键调节系统音量，播放键控制 Music/Spotify；
  2. 遥控器音量/播放键仍只执行映射动作，不触发系统默认行为；
  3. 遥控器 HID 独占失败（降级为非独占打开）时，遥控器按键仍不重复触发；
  4. 补测：无遥控器连接、HID 与媒体键两种到达顺序、长按、释放事件、键盘与遥控器同时使用（审计补充）。
- **注意（审计）**：“短时间窗口”只能关联事件，不能证明来源；需与 NEW-05 统一输入事件模型一起设计。
- **方案方向**：仅在遥控器 HID 活动后的短窗口内（或独占失败标志置位时）消费媒体键；或通过事件来源字段区分设备。需评估 rcd 暂停是否可改为仅在遥控器连接时生效。

### BUG-02 外接 Magic Trackpad 被误当成遥控器触控板 · P0 · 已确认（逻辑）/ 待实测（现象）

- **现状**：`TouchHandler.findAndStartDevice()` 取第一个 `!MTDeviceIsBuiltIn` 的设备，否则兜底取列表第二个（`TouchHandler.swift:156-173`）。Magic Trackpad 同样不是内建设备。
- **影响**：接着 Magic Trackpad 的用户，光标双重移动、轻点误触发点击；Siri Remote 触控板反而可能接不上。
- **需求**：精确识别 Siri Remote 的多点触控设备，不得接管其它触控板。
- **验收**：同时连接 Magic Trackpad 与 Siri Remote 时，只有 Siri Remote 触点驱动 Wand 的光标逻辑；只连 Magic Trackpad 时 Wand 不接管任何触控设备。
- **方案方向**：`MTDeviceGetFamilyID` / `MTDeviceGetDeviceID` 与 HID 层已识别的遥控器做关联；去掉“取第二个”兜底。

### BUG-03 非 QWERTY 布局下组合键错位 · P0 · 已确认（逻辑）

- **现状**：组合键用 `kVK_ANSI_*` 物理键码合成（`MenuBarManager.swift:727-737`）。
- **影响**：AZERTY 下“Cmd+A”按到 Q 位 → Cmd+Q 退出前台应用；普通 Dvorak 下部分组合键错位（“Dvorak-QWERTY ⌘”布局不受影响，具体以实测为准）。
- **需求**：预设组合键按“字符”语义发送，与当前输入源无关。
- **验收**：在 ABC、AZERTY（法语）、Dvorak、Dvorak-QWERTY ⌘ 四种布局及中文输入法激活时，Cmd+C/V/X/Z/Shift+Z/A/S/W/F、Ctrl+C 行为与物理键盘按下对应字符一致。
- **注意（审计）**：按普通字符反查键码未必符合 Command 状态下的布局语义，反查时需考虑修饰键状态。
- **方案方向**：用 `TISCopyCurrentKeyboardLayoutInputSource` + `UCKeyTranslate` 反查字符对应键码，并缓存，输入源切换时刷新。学习得到的自定义快捷键保持按键码重放（用户按的就是物理键）。

### BUG-04 触控板回调线程竞争与潜在死锁 · P1（复现死锁则升 P0）· 竞争已确认 / 死锁待实测

- **现状**：MultitouchSupport 回调在其私有线程执行 `handleTouches`，修改 `lastTouchPosition` 等状态；同一状态也在主线程被 `stopDevice()`、唤醒重启等修改。`moveCursor` 在回调线程 `DispatchQueue.main.sync`（`TouchHandler.swift:373-379`）。若主线程此时在 `MTDeviceStop` 中等待回调结束，两者互相等待。
- **需求**：触控状态只在单一执行上下文访问；回调线程不得同步等待主线程。
- **验收**：Thread Sanitizer 下连续滑动 + 反复睡眠唤醒 / 遥控器断连重连 20 次，无数据竞争告警、无卡死；另需可控制“回调 / 停止”交错顺序的测试并带超时断言（压力测试通过不能证明无竞争）。停止路径见 `TouchHandler.swift:187-196`。

### BUG-05 空闲时触控板周期性重启 · P1 · 已确认

- **现状**：`checkAndReconnect` 在“已有设备且 15 秒无触点”时重启设备，`startDevice` 重置计时，形成约每 16 秒一次的 stop/start 循环（`TouchHandler.swift:209-228`）。
- **需求**：空闲不应触发重启；只在设备确实失效（未运行、从设备列表消失、唤醒后）时重连。
- **验收**：空闲 10 分钟内日志中无重启记录；遥控器睡眠后首次触摸能在 1 秒内恢复光标控制。
- **待定**：该逻辑可能是为“遥控器睡眠后无唤醒通知”而设的权宜之计，需先确认遥控器睡眠后的真实表现。

### BUG-06 慢速双指滚动丢失 · P1 · 已确认

- **现状**：每帧滚动量 `Int32(delta * scrollScale)` 直接截断，余数丢弃（`TouchHandler.swift:384-391`）。
- **需求**：累加小数余数，慢速滚动也能连续移动；同时尊重系统“自然滚动”方向设置。
- **验收**：单元测试注入每帧 0.3 像素的合成位移 100 帧，累计输出误差 < 1 像素；反向滑动时余数正确清零或抵消；真机极慢滑动 2 秒页面有连续位移；切换“自然滚动”后方向随之改变。

### BUG-07 合成点击不携带点击次数 · P1 · 待实测

- **现状**：`performClick` 发出的鼠标事件未设置 `mouseEventClickState`；点击实现有两份（`CursorController.swift:128`、`MenuBarManager.swift:769`）。
- **需求**：连续两次点击在系统双击间隔内应被应用识别为双击。合并为一份点击实现。
- **验收**：在 Finder 中轻点两下可打开文件夹；在文本编辑器中轻点两下可选中单词、三下选中整行；物理中心键与映射的“鼠标左键”同样适用；超出系统双击间隔或位移过大时计数重置；拖拽后计数重置。

### BUG-08 自定义文本可能被截断 · P1 · 待实测

- **现状**：`typeString` 用单个键盘事件携带整段 Unicode 字符串（`MenuBarManager.swift:650-665`），常见应用只接收前约 20 个 UTF-16 单元。
- **需求**：任意长度文本完整输入。
- **验收**：在终端、浏览器输入框、备忘录中各输入 200 字符中英混合文本，内容完整、顺序正确；覆盖 emoji / 代理对不被拆开、组合字符、换行、空文本、追加 Enter 在文本之后到达；规定单条文本长度上限（如 4000 字符）。
- **注意（审计）**：“约 20 个 UTF-16 单元”的界限仓库内无证据，以实测为准。

### BUG-09 Apple 厂商页 usage 一律识别为 Siri 键 · P1 · 已确认（逻辑）

- **现状**：`identifyButton` 中 `case (0xFF00, _): return "siri"`（`RemoteInputHandler.swift:273`）。
- **需求**：只识别已知 usage；未知 usage 记录日志但不触发动作。
- **验收**：单元测试对未知 usage 与不同取值注入，均不触发动作；真机长时间使用（含触摸、充电插拔）期间不出现未按 Siri 键却触发 Siri 映射的情况。

### BUG-10 权限缺失时静默失败 · P1 · 已确认

- **现状**：`MediaKeyInterceptor.start()` 在 `tapCreate` 失败时直接 return（`MediaKeyInterceptor.swift:27-40`），唤醒只重新启用已有 tap（`:76-78`），授权后不重试；面板只查询辅助功能（`RemotePanelController.swift:331-336`），不显示输入监控状态。
- **需求**：两项权限状态都可见；授权后无需重启即可生效；HID manager 打开失败同样可见并重试。
- **验收**：先拒绝输入监控启动 → 面板显示未授权 → 在系统设置中授权 → 10 秒内媒体键拦截生效；补测权限运行中被撤销、AX 缺失、tap 实际运行状态。不能把所有 tap 失败都归因于输入监控。

### SEC-01 收紧 entitlements · P1（下次发布前必须完成；发现可利用加载路径则升 P0）· 待实测

- **现状**：`Wand.entitlements:7-10` 开启 `com.apple.security.cs.disable-library-validation` 和 `com.apple.security.cs.allow-dyld-environment-variables`，放宽了 hardened runtime 对代码注入的防护。该应用持有辅助功能 + 输入监控权限，被注入后可成为键盘记录载体（仓库内未发现具体攻击链）。
- **需求**：删除这两项；若确有必要，记录原因。
- **验收**：删除后公证通过；`codesign -d --entitlements -` 检查最终产物的实际 entitlements 与 hardened runtime 标志；在支持的最低与最新 macOS 上，触控板、按键、媒体键拦截全部正常。

### SEC-02 日志位置与内容 · P1 · 已确认

- **现状**：`rmDebug` 写固定路径 `/tmp/wand.log`（`RemoteDetector.swift:29-38`），不设权限（实际权限取决于 umask 与已有文件）、无大小上限、无符号链接防护；每个 HID 事件都在主线程打开/关闭一次文件（`RemoteInputHandler.swift:170-172`）。
- **需求**：日志写入 `~/Library/Logs/Wand/`，权限 0600，单文件上限（如 5MB）滚动；安全创建文件，拒绝符号链接（合并 NEW-24）；高频事件日志默认关闭，可在菜单中打开“调试日志”。调试日志开关不跨启动保留（每次启动恢复关闭）；打开后菜单多出“在访达中显示日志文件”（设计稿 v2 ⑨ 菜单）。
- **验收**：默认配置下按“每分钟 30 次按键 + 持续触摸”的负载使用 1 小时，日志 < 1MB；主线程无同步文件 I/O；预置符号链接时不写入目标文件；磁盘满时不崩溃。

### SEC-03 异常退出后 rcd 未恢复 · P1（审计上调）· 已确认

- **现状**：`RCDControl.restore()` 只在正常退出时调用，“已暂停”状态只存在内存中（`SiriRemoteApp.swift:186-216`）。崩溃或被强杀后，rcd 要到下次登录才恢复；更糟的是，再次启动 Wand 时 rcd 未加载会跳过暂停，`suspended` 仍为 false，正常退出也不会恢复（审计发现）。
- **需求**：启动时检测上次异常退出并恢复；或改用对系统影响更小的方案。
- **验收**：`kill -9` Wand 后再次启动并正常退出，键盘播放键恢复正常（当前逻辑不能通过）；补测强杀后不再启动 Wand、多实例、用户原本就停用 rcd（不得被 Wand 擅自启用）、恢复失败重试。

### 5.1 审计新增问题（NEW-xx）

来源：Codex 审计（编号与审计报告一致，详细失败场景见报告 B 节）。“复核”列为 Claude 对照源码的复核结果。

| 编号 | 优先级 | 问题 | 证据 | 复核 |
|---|---|---|---|---|
| NEW-01 | P1 | 物理设备与 HID 接口生命周期混淆：按 `vendor:product` 计数，任一接口移除即可能判定整个遥控器断开；同型号两台遥控器共用一个键。按决策 D3 需支持多台：以物理设备分组接口（默认顺序 `kIOHIDPhysicalDeviceUniqueIDKey` > 序列号 > `kIOHIDLocationIDKey`；2026-11-01 真机证实 Siri Remote 3 代 A2854 经蓝牙 LE 的 4 个接口 LocationID 各不相同、PhysicalDeviceUniqueID 与序列号相同，LocationID 不能作首选键），菜单与面板列出每台的型号与状态 | `RemoteDetector.swift:158-179,202-219` | 已确认 |
| NEW-02 | P1 | 停止检测与排队回调之间无失效屏障：stop 在主线程清状态，processingQueue 上的任务仍会改状态并回调“已连接” | `RemoteDetector.swift:100-109,164-189` | 已确认 |
| NEW-03 | P1 | seize 的 generation 防护不完整：打开后、attach 前断连仍会登记设备；pending 队列不去重；旧 drain 链可能与新链并行 | `RemoteInputHandler.swift:62-151` | 已确认 |
| NEW-04 | P1 | 连接后第一次真实按键被无条件吞掉（“跳过握手”假设未经证实） | `RemoteInputHandler.swift:150-152,191-195` | 逻辑已确认，是否存在握手报告待实测 |
| NEW-05 | **P0** | 媒体键路径与 HID 路径去重不对称：媒体键先到会执行两次；交错按键绕过单条历史；媒体路径绕过双击判定 | `SiriRemoteApp.swift:158-166`；`RemoteInputHandler.swift:207-215` | 已确认；与 BUG-01 一起解决：统一为带来源、时间、down/up/repeat 的输入事件 |
| NEW-06 | P1 | 每个按钮只维护一个 Bool，无法处理多接口乱序镜像报告（A↓A↑B↓B↑ 被识别为两次按下，可能误触双击） | `RemoteInputHandler.swift:164-182` | 已确认（逻辑），乱序是否真实出现待实测 |
| NEW-07 | P1 | 双击等待 320ms 期间改映射/重置/切前台应用，旧单击任务仍按旧 action + 新 payload 执行 | `RemoteInputHandler.swift:285-301` | 已确认 |
| NEW-08 | P1 | 音量监听不跟随默认输出设备切换；旧设备迟到回调可能用旧基线改写新设备音量 | `SystemVolume.swift:103-136` | 已确认 |
| NEW-09 | P1 | 音量回到基线时未取消待提交值，基线漂移，之后“恢复”到错误音量 | `SystemVolume.swift:128-131,141-149` | 已确认 |
| NEW-10 | P1 | 500ms 保护窗口不随长按续期；窗口内用户合法调音会被撤销 | `SystemVolume.swift:71-99` | 已确认（逻辑） |
| NEW-11 | P1 | 学习快捷键时，按下第一个修饰键（如 Cmd）就立即保存，学不到 Cmd+K 这类组合 | `RemotePanelController.swift:471-482,578-581` | **已确认，影响面大，建议并入第一批** |
| NEW-12 | P1 | 映射迁移与加载缺少版本与损坏隔离：side table 一条坏数据导致整表丢失，动作仍显示已配置却静默无效 | `MenuBarManager.swift:361-414` | 已确认 |
| NEW-13 | P1 | 退出时 mouseUp 与 HID 关闭依赖异步任务，拖拽中退出可能留下按住的鼠标键 | `SiriRemoteApp.swift:114-127` | 已确认 |
| NEW-14 | P1 | 轻点判定：首帧多指标志被随即重置；只看首尾净位移，往返滑动被当成轻点 | `TouchHandler.swift:264-282,339-362` | 已确认 |
| NEW-15 | P1 | 上次松开中心键的 100ms 延迟任务会清除新一次按压的 `isClickActive` | `RemoteInputHandler.swift:218-232` | 已确认 |
| NEW-16 | P2 | event tap 放行原事件时用 `passRetained`，每次多一次引用，持续泄漏 | `MediaKeyInterceptor.swift:33,90,95,100,111,137` | 已确认，应改 `passUnretained` |
| NEW-17 | **P0** | 正式发布没有强制门槛：无证书自动降级 ad-hoc、无公证 profile 也“成功”；`spctl … && echo` 失败不触发 `set -e` | `create_dmg.sh:30-40,102-115` | 已确认 |
| NEW-18 | P1 | App bundle 复用旧目录，已删除的旧资源会被带入新发布 | `create_app_bundle.sh:20-39` | 已确认，并入 REL-01 |
| NEW-19 | P2 | 学习快捷键的显示标签被持久化（中文环境学的切到英文仍是中文）；部分键名硬编码 | `MenuBarManager.swift:16-19`；`RemotePanelController.swift:587-601` | 已确认 |
| NEW-20 | P2 | “恢复默认”后滑块、数值、复选框仍显示旧值 | `RemotePanelController.swift:459-463` | 已确认 |
| NEW-21 | P2 | 光标到屏幕边缘后触点参考位置停止推进，反向移动要先“还债” | `TouchHandler.swift:315-324` | 已确认（逻辑） |
| NEW-22 | P1 | 应用扫描在主线程同步执行（打开选择器、绘制 openApp 标签时），阻塞输入；缓存不刷新 | `MenuBarManager.swift:190-213` | 已确认 |
| NEW-23 | P2 | README 仍宣称已删除的“四方向滑动手势映射”与可映射的中心键 | `README.md:18,22`、`README_CN.md:18,22` | 已确认 |
| NEW-24 | P1 | `/tmp` 固定日志路径无符号链接防护 | `RemoteDetector.swift:32-38` | 已确认，并入 SEC-02 |
| NEW-25 | P1 | 型号识别认 0x0315（A2854），但设备匹配表 `knownProductIDs` 没有 0x0315，这类遥控器不会被识别为已连接 | `WandCore/AppleRemoteModel.swift`（原 `RemoteDetector.swift:18-25,56-59`） | 第 0 步发现；测试已记录现状，待真机确认 0x0315 是否真实存在后修 |
| NEW-26 | P2 | `findAndStartDevice` 直接调用 weak_import 的 `MTDeviceIsBuiltIn`，未判空；某系统缺该符号时会崩溃 | `TouchHandler.swift:160` | 第 0 步发现；随 BUG-02 一起改 |

## 6. 发布与工程化

### REL-01 发布脚本可能打包旧二进制 · P0 · 已确认

- **现状**：`create_dmg.sh` 仅在 `Wand` 二进制不存在时编译（`create_dmg.sh:50-53`）。
- **需求**：发布构建始终从干净状态重新编译。
- **验收**：修改任一源文件后直接执行 `create_dmg.sh`，产物包含该修改；从干净 checkout 构建；编译失败时脚本以非零退出且不产出 DMG；记录源码提交哈希与产物哈希；在隔离的构建目录组装（合并 NEW-18）。

### REL-02 版本号单一来源 · P0 · 已确认

- **现状**：Info.plist 版本写死 `0.2.0`（`create_app_bundle.sh:62-65`）；`create_dmg.sh` 默认 `VERSION=0.1`，两者无关联。
- **需求**：版本号只在一处定义（如 `VERSION` 文件），App、DMG 文件名、卷名都从这里读取；`CFBundleVersion` 可用构建号单调递增。
- **验收**：改一处版本号，三处产物一致；`CFBundleVersion` 单调递增；非法版本号被拒绝；发布 tag 与包内版本一致。

### ENG-01 修复或移除 Package.swift · P1 · 已确认

- **现状**：`swift build` 失败（缺 `defaultLocalization`）；源文件列表缺 `PairingGuideController.swift`；未链接私有框架；与 `build.sh` 维护两份源文件清单。
- **需求**：二选一：修好并让 `build.sh` 复用；或删除并在 README 说明只用脚本构建。
- **验收**：仓库中只存在一份源文件清单，且所选构建方式在干净环境可用。

### ENG-02 Universal 二进制 · P1 · 已确认 · 决策 D2：支持 Intel

- **现状**：`build.sh` 只编译本机架构（`build.sh:35-41`）。
- **需求**：发布产物必须同时包含 arm64 与 x86_64（分别以 `arm64-apple-macosx11.0` / `x86_64-apple-macosx11.0` 编译后 `lipo` 合并）；私有框架 MultitouchSupport 在两种架构下的符号可用性需验证。
- **验收**：`lipo -archs` 输出 `x86_64 arm64`；在 Intel Mac 上从 DMG 安装后，触控板、按键、媒体键拦截全部正常；签名与公证覆盖两个切片。

### ENG-03 单元测试 · P1（与第一批缺陷修复同步进行）

- **需求**：把纯逻辑抽出并测试：映射解析与旧值迁移、旧 bundle id 迁移、单击/双击判定、轻点判定、捏合判定、音量回退状态机、型号识别、输入去重。时间相关逻辑通过可注入的虚拟时钟测试。
- **验收**：`swift test`（或等价命令）对上述模块有行为断言（含乱序事件、断连取消、损坏数据），在 M 系列 Mac 热构建下 < 10 秒。

### ENG-04 CI · P1（审计上调）

- **需求**：GitHub Actions 在 macOS runner 上执行编译 + 测试；设为 required check，未通过不得合并。
- **验收**：故意提交一个失败测试的 PR，确认无法合并。

### ENG-05 目录结构 · P2 · 源码部分已完成（第 0 步）

- **需求**：源码移到 `Sources/Wand/`，脚本移到 `scripts/`，资源移到 `Resources/`。

### 6.1 第 0 步完成记录（2026-11-01）

| 需求 | 状态 | 说明 |
|---|---|---|
| ENG-01 | **完成** | `Package.swift` 为唯一源文件清单：`Sources/Wand`（App）、`Sources/WandCore`（纯逻辑库）、`Sources/CMultitouchSupport`（私有框架头的 Clang 模块，取代 bridging header）、`Tests/WandCoreTests`。`swift build` 无警告 |
| ENG-02 | **构建完成，真机待验** | `build.sh` 改为 `swift build -c release --arch arm64 --arch x86_64`，用 `lipo -archs` 校验两个切片，缺一即失败；两个切片均链接 MultitouchSupport，`minos 11.0`。Intel 真机回归、签名与公证覆盖两个切片待发布时验证 |
| ENG-03 | **起步** | 29 个 XCTest 用例，覆盖 RemoteAction 解析与迁移、型号识别、HID 按键表、映射解析；热构建约 0.7 秒。其余模块（单击/双击、轻点、音量状态机、输入去重）随第一批修复抽出并补测试 |
| ENG-04 | **workflow 已加，未启用为必过检查** | `.github/workflows/ci.yml`：macos-latest，构建 universal 并跑 `swift test`。推送后需在 GitHub 分支保护里设为 required check，并用一个故意失败的 PR 验收 |
| ENG-05 | 部分 | 源码已移入 `Sources/`；脚本、资源未移动 |

**注意：编译优化级别变了。** 旧 `build.sh` 直接调 `swiftc` 不带 `-O`（相当于 debug），现在是 release（`-O`）。逻辑不变，但触控、双击窗口、seize 延迟等时序敏感路径需真机回归一次。

**硬件探测日志**（只记录、不改逻辑，日志前缀统一为 `🔬 probe`，查看：`grep '🔬 probe' ~/Library/Logs/Wand/wand.log`）：

- BUG-02：每个多点触控设备的 isBuiltIn、isOpaqueSurface、familyID、driverType、传感器尺寸、deviceID，以及最终选中了哪台、为什么。
- NEW-04：连接后被吞掉的第一次按键（按钮名、page、usage）。
- FEAT-07 / NEW-01：每个 HID 接口连接时的 Product、VendorID、ProductID、LocationID、SerialNumber、Transport、UniqueID、PhysicalDeviceUniqueID、BatteryPercent，以及向上 12 层父节点里所有含 battery 的键。

真机探测步骤：连接遥控器（有 Magic Trackpad 的话同时连上）→ 断开再连一次 → 连接后按一次任意键 → 导出上面的 grep 结果。

### 6.2 第一批完成与真机验证记录（2026-11-01）

第一批已合并到 `claude/requirements-analysis-agent-optimization-2fbfec`：输入管线（BUG-01、NEW-05/06/07/15/16、ARCH-06）、音量状态机（NEW-08/09/10）、设备生命周期（NEW-01/02/03/13、SEC-03）、发布门槛（REL-01/02、NEW-17/18、SEC-01/02、NEW-24）。WandCore 181 个测试。

**真机环境**：Mac mini（Mac16,10），macOS 27.0.1，单台 Siri Remote 3 代 A2854（ProductID 0x314，BLE），无 Magic Trackpad。

| 项 | 结果 |
|---|---|
| NEW-01 分组键 | LocationID **每个接口不同**（0xABCECBA8/A9/AC/AE），PhysicalDeviceUniqueID 与序列号相同。默认分组改为 PDU > 序列号 > LocationID（f544eae），真机显示 1 台 |
| BUG-02 识别依据 | MultitouchSupport 设备 deviceID = digitizer 接口（page 0xD）的 LocationID（0xABCECBA8）。据此精确匹配遥控器触控板，已安排实现 |
| BUG-01 / NEW-05 | 遥控器音量键 HID 先到，媒体键晚 11–13ms，被正确判为遥控器并消费；按键去重正常 |
| SEC-03 | SIGTERM 正常退出恢复 rcd；`kill -9` 后再启动检测到遗留暂停，先恢复再暂停 |
| FEAT-07 电量 | HID 接口属性及向上 12 层父节点均无 BatteryPercent / battery 键，此路径不可行，需另找途径 |
| NEW-04 握手 | 未观察到连接握手报告（连接后首键出现在 46s、124s 后，均未被吞）；结论仍待专门测试 |
| 触控板 | 每秒约 66 帧，state 多为 4；指针移动正常。曾误判为"不动"，原因是用户经屏幕共享查看，看不到被控端合成的指针移动——**真机验收指针移动须在本机屏幕或截图确认** |
| BUG-05 | 空闲约 16 秒一次 stop/start 重启，已在日志中确认 |
| 0.2.0 遗留 | 0.2.0 收到 SIGTERM 不恢复 rcd（SEC-03 旧问题，新版本已修） |

**发布门槛实现中发现的问题（未修）**：

1. 默认开启的 BUG-01 探测日志每次媒体键约 4 行，可能超出 SEC-02 的"1 小时 < 1MB"预算；真机参数确定后应关闭或降为 trace。
2. CFBundleVersion 取 `git rev-list --count HEAD`，换分支、rebase、浅克隆会变小；正式包须在 main 完整克隆上构建，CI 打包需 `fetch-depth: 0`。
3. macOS 27 上 `hdiutil create/attach` 报 deprecated，后续评估 `diskutil image`（需版本判断）。
4. 钥匙串有多个 Developer ID 时取第一个；正式发布建议显式 `SIGN_IDENTITY`。
5. 非沙箱 + hardened runtime 下 `com.apple.security.device.bluetooth` 是否必需未验证。
6. 老用户残留的 `/tmp/wand.log` 不会清理。
7. CI 未校验发布脚本（至少 `bash -n`）。

**多遥控器下的已知限制（设备层开发时发现，未修）**：两台同时按中心键，先松开的一台会松开鼠标；一台断开会解除另一台按住的音量守卫；只有一台的触控板驱动光标（见 11.2 第 13 条）。

## 7. 架构整理

原则（审计建议）：小步抽取，服务于测试和功能，不做一次性大重写；ENG-05 与 ARCH-01 不应成为功能开发的前置门槛。

| 编号 | 优先级 | 需求 | 现状证据 |
|---|---|---|---|
| ARCH-01 | P2 | 拆分 `MenuBarManager`（类体约 580 行，文件 835 行）为映射存储 `MappingStore`、动作执行 `ActionExecutor`、菜单栏 `StatusMenuController`；存量偏好兼容 | 持久化 `:327-425`、菜单 `:458-501`、执行 `:648-827` |
| ARCH-02 | P2 | 按键名改为 `enum RemoteButton`，消除散落在 4 个文件中的字符串；持久化字符串保持兼容 | `"playPause"`、`"volumeUp"` 等 |
| ARCH-03 | P2 | 默认映射只定义一次；首次安装与“恢复默认”结果一致 | `MenuBarManager.swift:344` 与 `:616` 重复 |
| ARCH-04 | 白名单修复 P1，公共表 P2 | 遥控器产品 ID 表只定义一次 | `RemoteDetector.swift:22` 含 `0x0315`，`:56-59` 白名单不含，只靠名称兜底 |
| ARCH-05 | P1（审计上调） | 合成事件移出主线程（专用串行队列），去掉主线程 `usleep`；保证动作顺序与按下/松开成对 | `sendKey` 等每次阻塞主线程 10ms，同时阻塞 event tap 与 HID 回调 |
| ARCH-06 | 组件 P2，去重正确性见 NEW-05 | 去掉 `RemoteInputHandler.lastProcessedButton/Time` 静态全局，改为注入的去重组件 | `RemoteInputHandler.swift:39-40` |
| ARCH-07 | P2 | 合并重复的 mach 时间换算工具；先统一对起始值 0 的契约（两份实现返回值不同） | `SiriRemoteApp.swift:132-144`、`TouchHandler.swift:26-40` |
| ARCH-08 | 显示不全 P1，其余 P2 | 配置面板改为自适应布局，按屏幕 `visibleFrame` 适配 13 英寸屏；自绘遥控器图支持 VoiceOver 与纯键盘操作。设计稿见 [Wand 面板重设计](https://claude.ai/artifact/HYSdmqFdM8pazEFhgAf6g8)（13 个画板 + 设计说明；macOS 11–13 上检查器栏需自行实现，`NSSplitViewItem(inspectorWithViewController:)` 要 macOS 14） | 最小 1080×700（`RemotePanelController.swift:56-62`），坐标写死（`:635`），只支持鼠标命中（`:709-711`） |

## 8. 新功能

### FEAT-01 按住语义 · P1

- **场景**：按住说话的语音输入（S1）、长按方向键连续移动。
- **需求**：每个映射可选“点按”或“按住”。按住模式下，遥控器键按下 → 目标键按下，松开 → 目标键松开；方向/翻页类动作支持按住连发（初始延迟与频率跟随系统键盘设置）。
- **验收**：映射“按住 Right Command”后，按住遥控器 Siri 键期间第三方听写持续录音，松开结束。
- **约束（审计）**：
  1. 与双击冲突：双击判定会把首次按下延迟 320ms，无法与“立即按下”兼容。同一按键的“按住”与“双击”先设为互斥，面板中二选一。
  2. 维护“已按下目标键”账本：松开时释放按下时记录的目标，而不是当前映射；断连、睡眠、退出、权限变化时释放全部；两个遥控器键映射到同一修饰键时，一个松开不得提前释放。
  3. 连发需显式调度，不能假定合成 keyDown 后系统会自动连发。
  4. 第三方听写软件是否接受合成的 Right Command 需逐个实测。
  5. 依赖 NEW-05 的统一输入事件模型（媒体键路径目前只有 keyDown）。

### FEAT-02 按前台应用切换映射 · P1

- **需求**：可为指定应用建立映射配置；前台应用切换时自动生效，未配置的应用使用全局映射。
- **验收**：为“终端”和“Keynote”分别配置 playPause 键，切换前台后行为随之改变，切换延迟 < 200ms。
- **约束（审计）**：学习快捷键、文本、应用这三张附属表也必须按配置隔离；一次按下取得完整绑定快照，配置或焦点切换时待决双击与按住键的处理规则要明确；Wand 面板自身成为前台、应用退出、无 bundle ID 时回退全局；依赖 NEW-12 的版本化配置模型。

### FEAT-03 开机自启 · P1

- **需求**：菜单中提供“登录时启动”开关。按决策 D1 保持 macOS 11 兼容：macOS 13+ 用 `SMAppService.mainApp`；macOS 11–12 用内置登录项 helper（`Contents/Library/LoginItems/` + `SMLoginItemSetEnabled`）。从 12 升级到 13 后，开关状态需能迁移到新机制，不出现重复启动。
- **验收**：在 macOS 11、12、13 及最新版本上，开启后注销重登，Wand 自动启动且只启动一个实例；开关显示取实际状态，处理“待批准 / 在系统设置中被禁用 / 注册失败”。
- **约束（审计）**：`SMAppService` 需要 macOS 13；helper 方案需对 helper 单独签名并纳入公证与 universal 构建（ENG-02）。
- **菜单显示规则（设计走查 N2）**：已注册 → 勾选、可点，点击取消注册；待批准 → 标题后加“（待批准）”，点击跳转系统设置登录项；Wand 不在 /Applications → 灰显并提示“将 Wand 移到“应用程序”文件夹后可用”；macOS 11–12 与 13+ 行为一致（经 helper 实现）。当前版本在 FEAT-03 实现前暂以只读方式显示注册状态。

### FEAT-04 首次启动引导 · P1

- **需求**：首次启动展示检查清单：辅助功能、输入监控、遥控器配对，各项实时显示状态并提供跳转。合并 BUG-10。
- **验收**：新用户在不阅读 README 的情况下完成全部授权与配对。
- **约束（审计）**：当前“已连接”在接口真正打开前就会显示，不等于可用。引导应分开呈现：发现设备、接口可读、权限、event tap 正常、触控板可用。
- **设计（[设计稿 v2](https://claude.ai/artifact/HYSdmqFdM8pazEFhgAf6g8) ⑫ OnboardingDiag）**：引导窗口 640×600（设计走查 O7，原 640×680），不可缩放，内容顶部对齐；菜单入口名为“配对与检查…”（Pairing & Setup…），从菜单打开时标题为“配对与检查”，底栏只留右侧默认按钮“完成”（设计稿 v2.1 ⑫+ OnboardingMenu），首次启动时为“欢迎使用 Wand”；必需项（辅助功能、输入监控权限）未完成时“开始使用”不可点；Siri Remote 一行的“配对指南…”按钮在所有状态下都显示，是详细配对步骤的唯一入口；遥控器检查拆为发现设备、按键可读、触控板、电量四步；~~引导页提示“连接后 2 秒内的第一次按键会被忽略”~~（D5 已默认不吞键，此句删除）；运行中权限被撤销不弹窗，只在菜单栏图标加橙点、显示提示条并发一次通知。
- **补充验收**：权限已授予但 event tap 未运行（BUG-10）时显示“已授权但拦截未运行”，提供重试按钮并每 5 秒自动重试；授权恢复后状态自动转为正常。

### FEAT-05 配置导入导出 · P2

- **需求**：映射（含学习快捷键、文本、应用、各应用配置）导出为 JSON，可导入；导入前校验版本。

### FEAT-06 示意图显示双击映射 · P2

- **现状**：遥控器示意图只显示单击映射。
- **需求**：有双击映射的按键在标签上同时显示两者。

### FEAT-07 遥控器电量 · P2 · 待验证可行性

- **需求**：菜单与面板显示遥控器电量，低于 20% 时提醒。需先确认 HID 设备属性中能否读到电量。
- **约束（审计）**：先做只读硬件探测：枚举各代遥控器各接口的设备属性和 HID 元素（含 Generic Device Controls 的 BatteryStrength、Digitizer 电量 usage），Feature 元素读取放后台线程。读不到时显示“不可用”而不是 0%；低电提醒去重并设回差。
- **设计约定**：低于 20% 显示橙色“电量低”并发一次通知，回到 25% 以上才重新允许提醒；已断开的设备不显示电量（设计稿 v2 ⑨）。

### FEAT-08 自动更新 · P2

- **需求**：集成 Sparkle，支持签名校验的增量更新。

### FEAT-09 光标手感 · P2

- **需求**：用平滑加速曲线替代当前阶跃式加速（`|delta| > 5` 时 ×1.2）；滚动支持惯性和滚动阶段，使 Safari 等应用按触控板滚动处理。

### FEAT-11 自定义文本换行方式选项 · P1 · 决策 D4

- **背景**：BUG-08 修复后，自定义文本里的换行以 Return 键发出。在 Slack、微信等“回车即发送”的应用里，多行文本会被拆成多条消息。
- **需求**：每条自定义文本增加“换行方式”：回车（默认，与现状一致）/ Shift+回车。持久化在 `TextActionSpec` 中，旧数据缺省视为“回车”，保持向后兼容。
- **验收**：选“Shift+回车”后，在微信 / Slack 输入框中多行文本作为一条消息出现；选“回车”时行为与现状一致；旧配置升级后默认“回车”；面板中可设置（随面板 UI 一起交付）。

### FEAT-10 遥控器音量键行为选项 · P2 · 待负责人决策（11.2 第 14 条）

- **背景**：第一批开发中发现，遥控器音量键无论映射成什么，蓝牙 AVRCP 直接改的系统音量都会被撤销（`VolumeRevertGuard`），用户无法让遥控器音量键直接调系统音量。
- **设计提案（[设计稿 v2](https://claude.ai/artifact/HYSdmqFdM8pazEFhgAf6g8)，标“待负责人决策”）**：通用设置新增分组“遥控器音量键”，单选“执行映射”（默认，与现状一致）/“调节 Mac 音量”。选后者时不撤销 AVRCP 音量变化、不拦截音量键，示意图上音量键显示锁定的“系统音量”。全局生效，按应用区分放到 FEAT-02 之后。
- **验收（如采纳）**：切到“调节 Mac 音量”后，遥控器音量键改变系统音量且不触发映射；切回后行为与现状一致；设置跨启动保留。

## 9. 非功能需求

| 编号 | 需求 |
|---|---|
| NFR-01 | 输入延迟：遥控器触点到光标移动 < 16ms（一帧），按键到合成事件 < 30ms（无双击映射时） |
| NFR-02 | 资源占用：空闲 CPU < 1%，内存 < 60MB |
| NFR-03 | 稳定性：睡眠唤醒、蓝牙断连重连、遥控器睡眠后，无需重启 Wand 即可恢复 |
| NFR-04 | 兼容性（决策 D1/D2）：最低 macOS 11，Apple Silicon 与 Intel 均支持；新 API 一律 `#available` 分支并提供 11 上的替代；每次发布在 macOS 11 与最新版、两种架构上回归 |
| NFR-07 | 多设备（决策 D3）：同时连接多台 Siri Remote（含同型号、不同代）时，每台独立识别、独立断连；任一台断开不影响其余；输入去重按物理设备进行。多台连接时只有一台驱动光标（MultitouchSupport 只跟随一个设备），界面须如实标出是哪一台（设计稿 v2：设备行尾 cursorarrow 图标 + tooltip）；由哪台驱动见 11.2 第 13 条 |
| NFR-05 | 不影响其它外设：运行 Wand 不改变键盘、鼠标、Magic Trackpad 的任何行为（BUG-01、BUG-02 是本条的具体违例） |
| NFR-06 | 本地化：所有用户可见文本走 `Localizable.strings`，中英文键集一致 |

## 10. 建议实施顺序（按审计意见调整）

v0.1 把设备生命周期、音量状态机、测试与 CI 放得偏晚，且让 FEAT-01 等待全部架构整理。调整为：

0. **先定边界，搭最小测试与 CI**：支持边界已决策（11.1：macOS 11+、含 Intel、多遥控器）；ENG-02 universal 构建提前到这一步，让后续所有修复都在两种架构上验证；ENG-01、ENG-03、ENG-04 做到能编译并运行纯逻辑测试（不必先搬目录）。并行做三项短期硬件探测：BUG-02 的设备身份、BUG-03 的布局表现、FEAT-07 的电量。
1. **第一批 · 输入正确性与系统副作用**：BUG-01、BUG-02、NEW-01 ~ NEW-06、NEW-08 ~ NEW-10、NEW-13、SEC-03、BUG-04；外加影响面大的 NEW-11（学习快捷键）。目标：一次物理操作只执行一次；设备断开后不会“复活”；退出能释放所有状态；不误改其它设备和系统音量。
2. **发布门槛（与第一批并行，下次发布前必须完成）**：REL-01、REL-02、NEW-17、NEW-18、SEC-01、SEC-02（含 NEW-24）。验收以最终 DMG 安装后的 App 为准，不看脚本输出。
3. **第二批 · 交互与配置可靠性**：BUG-03、BUG-05 ~ BUG-10、NEW-07、NEW-12、NEW-14、NEW-15、NEW-22、ARCH-05；FEAT-04 在这一批交付。
4. **第三批 · 按依赖做局部架构，再做功能**：FEAT-01（依赖统一输入事件、按键账本、双击规则）、FEAT-02（依赖版本化配置）、FEAT-03（依赖最低系统版本决策）、ARCH-08 面板重设计；ARCH-03/04/07 顺手小步完成。
5. **其余**：FEAT-05/06（配置模型稳定后）、FEAT-07（探测结论后）、FEAT-08（发布链稳定后）、FEAT-09（触控正确性与延迟基线稳定后）、ARCH-01/02/06、ENG-05、NEW-16、NEW-19 ~ NEW-21、NEW-23。

## 11. 决策与待决问题

### 11.1 已决策（2026-11-01，负责人确认）

| # | 问题 | 决策 | 影响的需求 |
|---|---|---|---|
| D1 | 最低支持的 macOS 版本 | **保持 macOS 11，尽量向下兼容**，不因新功能上调 | FEAT-03 需为 11–12 提供替代方案；所有新 API 需 `#available` 分支；NFR-04 |
| D2 | 是否支持 Intel Mac | **支持** | ENG-02 必须出 universal 二进制，Intel 真机或 Rosetta 外的 x86_64 环境回归 |
| D3 | 是否支持同时连接多个遥控器 | **支持** | NEW-01 按物理设备建模；面板与菜单需显示多台设备；映射是否按设备区分见 11.2 第 1 条 |
| D4 | 自定义文本中的换行如何发送（2026-11-01） | **做成选项由用户选择**：每条自定义文本可选“回车”或“Shift+回车”，默认“回车”（与现状一致） | FEAT-11；BUG-08 |
| D5 | NEW-04 连接后是否吞第一次按键（2026-11-01） | **默认关闭**：真机日志未观察到握手报告；保留可配置的策略和 probe，日后若抓到具体握手报告，只过滤那一条 | NEW-04（CX-02）；FEAT-04 删除引导页“第一次按键会被忽略”提示 |

### 11.2 待决问题

1. 多台遥控器同时连接时，映射是全部共用一套，还是可按设备单独配置？（建议：默认共用，后续可按设备覆盖，与 FEAT-02 的配置层叠共用一套机制。设计稿 v2 同意：按设备覆盖留作预留层，本期不做界面。）
2. BUG-05 的周期重启是否为遥控器睡眠的必要权宜？需真机观察遥控器睡眠后 MultitouchSupport 的表现。
3. ~~NEW-04：连接时是否真的存在“握手按键”报告？~~ 已决策，见 D5（默认不吞）。
4. bundle id `com.wand.app` 不属于自有域名，是否趁用户少改为反向域名？改动会导致 TCC 权限需重新授予，偏好已有迁移机制可复用。
5. rcd 暂停是否可只在遥控器连接期间生效？

来自面板设计稿（设计说明第 10 节）：

6. 按应用配置的覆盖粒度：逐项覆盖（按键 × 单击/双击，设计稿采用）还是整套映射？决定导出 JSON 结构。（v2 推荐：逐项覆盖，JSON 只存覆盖项。）
7. 是否接受“同一按键的按住与双击互斥”（与 FEAT-01 审计约束一致，设计稿采用；v2 确认）。
8. 若启用“按设备单独设置”，与“按应用配置”叠加时谁优先？（v2 推荐：应用 > 设备 > 全局，不做“设备 × 应用”组合。）
9. 按下任一遥控器的键时，示意图是否自动切到那台的型号？（设计稿：是；用户手动选择后锁定。v2 补充：正在显示的那台断开时，自动切到仍连着、最近用过的那台。）
10. 一代遥控器的语音键不在侧面，按键名称是否按型号区分？（v2 推荐：按型号区分。）
11. 中心按压目前固定为鼠标点击，以后是否开放映射？（v2 推荐：暂不开放。）

来自设计稿 v2 与第一批开发：

12. 调试日志开关是否跨启动保留？（v2 推荐：不保留，已写入 SEC-02。）
13. 多台连接时由哪台驱动光标？（v2 推荐：最近触摸触控板的那台；需真机确认 MultitouchSupport 能否按设备切换。）
14. 是否提供“遥控器音量键直接调 Mac 音量”的选项（FEAT-10）？默认值？（v2 推荐：提供，默认“执行映射”。）

## 12. 审计记录

### 2026-11-01 · Codex CLI 审计 v0.1

- **工具**：Codex CLI 0.164.0，read-only 沙箱，reasoning effort high。原始报告：[docs/audit/codex-audit-2026-11-01.md](audit/codex-audit-2026-11-01.md)。
- **审计限制**：沙箱内 `./build.sh` 无法写工具缓存，未得到编译结论（Claude 在沙箱外编译通过，无警告）；未做真机验证；IORegistry 探测被拒绝。
- **总体结论（Codex）**：文档抓住了多数明显问题，但低估了设备生命周期、双路径去重、音量回退状态机的风险；大部分行号准确；若干真机表现被写成了已确认事实。
- **Claude 复核**：对 NEW-09、NEW-11、NEW-14、NEW-16、NEW-17、NEW-20 及 REL-02 行号逐一对照源码，结论成立；其余新增问题按代码阅读复核，标注见 5.1 节。
- **本版修改**：
  - 更正：REL-02 行号（`:62-65`）、BUG-05 周期（约 16 秒）、ARCH-01 类体行数、BUG-03 对 Dvorak 的影响范围、SEC-02 对文件权限的断言。
  - 优先级调整：SEC-01 P0→P1（下次发布前必须完成）；SEC-03 P2→P1；ENG-04 P2→P1；ARCH-05 P2→P1；ARCH-04 白名单修复→P1；ARCH-08 显示不全部分→P1；BUG-04 标为“死锁复现则升 P0”。
  - 新增 24 条问题（5.1 节），其中 NEW-05、NEW-17 为 P0。
  - 补强验收标准：BUG-01/03/04/06/07/08/09/10、SEC-01/02/03、REL-01/02、ENG-03/04。
  - FEAT-01/02/03/04/07 增加实现约束；第 10 节实施顺序重排；第 11 节新增待决问题 1、3、5。
- **未采纳**：无。审计建议均已采纳或转为待决问题。

### 2026-11-01 · Codex CLI 审计 v0.2（第一、二批代码）

- **范围**：`e5bbbec..34751e5`（33 个提交）。工具：Codex CLI 0.164.0，read-only 沙箱。原始报告：[docs/audit/codex-audit-batch2-2026-11-01.md](audit/codex-audit-batch2-2026-11-01.md)。
- **审计限制**：沙箱内 `swift test` 无法写工具缓存，未得到测试结论（Claude 在沙箱外 308 项通过）；未做真机验证。
- **总体结论（Codex）**：暂不建议进入面向用户的发布候选；最先修 rcd 持久化与恢复确认、同键并发下的媒体键误归因、共享按住状态的持有者管理。
- **结果**：16 条（CX-01～16），P1 11 条、P2 5 条，无 P0。Claude 抽查 CX-08、CX-12、CX-13 属实。
- **处理**：
  - CX-02 → 决策 D5（NEW-04 默认不吞首键）。
  - 其余 15 条交开发工程师（分支 `batch2-audit`），要求逐条复核后再修。
  - CX-01 经开发核实：Wand 独占遥控器（seize）后，系统仍会产生媒体键镜像事件，与硬件键盘的事件字段相同，无法凭字段区分来源。采用“计数归因 + 按实例归属，证据窗口 50ms”。**已知限制**：遥控器只有 HID、没有镜像，且键盘同名媒体键恰好落在 50ms 内时，键盘那一下仍可能被吞。另加一次性字段 probe（仅调试日志开启时记录），待真机采样寻找可区分设备的字段。
- **同期界面测试**：Codex 交互模式 + computer use 测菜单、引导、面板；遥控器实体输入不在其能力范围。
