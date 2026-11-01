[English](README.md)

# Wand

把 Apple Siri Remote 变成 Mac 的控制器。

Wand 是一个 macOS 菜单栏应用，配合你手上已有的 Siri Remote 使用：触控板用来移动光标和滚动，每个按键都可以映射成 Mac 上真正用得到的操作，比如键盘快捷键、按住修饰键听写、输入命令、打开应用。

> **实验性质。**Wand 依赖两个逆向得来的私有接口（运行时加载的 `MultitouchSupport` 框架，以及 HID 层事件截获），Apple 随时可能改动，请对小问题有心理准备。

## 功能

**触控板**
- 单指滑动移动光标，双指滑动滚动（速度在「通用」里设置）
- 轻触点击，可以关闭；关闭后只有实际按下才算点击
- 中心按压就是鼠标点击，按住可以拖拽。它是唯一的点击来源，所以固定不可改
- 触控板边缘的方向点击默认朝对应方向移动光标（距离在「通用 → 每次移动距离」里设置），也可以改成任何动作
- 三指及以上捏合打开面板

**按键**
- 其余每个按键都可以分别设置单击和双击
- 可选动作：Enter、Tab、Space、Esc、方向键、Page Up/Down、左右修饰键、Fn、F1–F12、常用快捷键（⌘C、⌘V、⌘Z、⌘W、⌃C、⇧⇥ 等）、鼠标点击、移动光标；也可以**学习**任意快捷键，包括只按一个修饰键（比如右 ⌘）
- **输入文本**：输入任意文本或斜杠命令，可选在末尾追加空格或 Enter；文本里的换行可以用 Return 或 Shift+Return 输入
- **打开应用**：启动某个应用，或切换到它

**点按、按住与连发**
- 每个映射可以是点按，也可以是**按住**：按住遥控器按键期间，目标键一直按着，比如用右 ⌘ 或 Fn 按住说话
- 方向和翻页类动作按住时会**连发**，速度跟随系统键盘设置
- 设成按住的键按下就生效，所以这个键不能再设双击

**面板**
- 侧边栏、随窗口缩放的遥控器示意图、编辑当前按键的检查器；也可以切换成列出所有按键的列表视图
- 动作选择器带分类，可以按名称或用途搜索（比如「语音」「听写」），全程可以用键盘操作
- 界面支持简体中文和英文，跟随系统语言；适配浅色和深色模式

**按应用配置**
- 可以给某个应用单独设一套映射。应用配置按单个按键覆盖（单击或双击，连同点按/按住设置和相关数据），其余全部继承「全局」
- 应用切到前台后生效，下一次按键就会用上；Wand 自己的面板在前台，或者前台应用没有配置时，使用「全局」

**音量键**
- 在「通用 → 遥控器音量键」里选择：执行映射（默认，Mac 音量保持不变），或者直接调节 Mac 音量

**系统**
- 菜单里可以打开**登录时启动**（macOS 11 及以上；Wand 需要放在「应用程序」文件夹里）
- **首次引导**：第一次启动时，以及从菜单的「配对与检查…」进入，可以检查权限，检查遥控器的按键、触控板和电量（遥控器提供时），并查看配对指南
- **同时连接多台遥控器**：每台单独识别。同一时间只有一台的触控板能移动光标，面板里会标出是哪一台
- Wand 运行时，遥控器的媒体键不会再被 macOS 重复响应；遥控器经蓝牙改动的系统音量会被还原（音量键设成「调节 Mac 音量」时除外）；系统的 Remote Control 服务会被暂停，按播放键不会打开「音乐」。键盘上的媒体键、妙控板和鼠标都不受影响
- 同一时间只运行一个 Wand；如果某项权限被撤销，菜单栏图标会出现橙点

## 系统要求

- macOS 11 Big Sur 或更高版本，Apple 芯片和 Intel 都支持（通用应用）
- Siri Remote 第一代（A1513 / A1962）、第二代（A2540）或第三代（A2854），通过蓝牙配对

## 安装

1. 从 [Releases](https://github.com/wongsiufool/wand/releases) 下载公证版 DMG，把 **Wand.app** 拖进「应用程序」（也可以自行构建，见下文）
2. 启动 Wand：菜单栏会出现遥控器形状的图标，同时打开首次引导
3. 按引导的提示授予权限（「系统设置 → 隐私与安全性」）：
   - **辅助功能**：用来发送按键、移动光标
   - **输入监控**：用来读取遥控器按键、截获它的媒体键
4. 通过蓝牙配对 Siri Remote，引导里的「配对指南…」有详细步骤
5. 从**菜单栏图标 → 打开遥控器面板…**修改映射

诊断日志写在 `~/Library/Logs/Wand/wand.log`（只有当前用户能读，单个文件上限 5 MB，另保留 1 个旧文件）。逐个事件的详细记录默认不写，可以在菜单里打开「调试日志」；如果要连启动过程一起记录，用 `defaults write com.wand.app debugLogging -bool true`。

## 构建

```bash
./build.sh                # 经 SwiftPM 发布构建：在 ./Wand 产出 arm64 + x86_64 通用二进制
./create_app_bundle.sh    # 打包 + ad-hoc 签名 Wand.app
ALLOW_ADHOC=1 ./create_dmg.sh              # 本地开发用 DMG：dist/Wand-<版本>-adhoc.dmg
DEVID_TEST=1 ./create_dmg.sh               # 测试用 DMG：Developer ID 签名、不公证（重新打包后权限不丢）
NOTARY_PROFILE=<profile> ./create_dmg.sh   # 正式发布：Developer ID 签名 + 公证 + 钉票据
swift test                # 单元测试（纯逻辑，位于 Sources/WandCore）
```

版本号只在 `VERSION` 文件中定义，`CFBundleVersion` 取提交数。`create_dmg.sh` 每次都在临时目录从头编译，并检查最终 DMG 里的 App（通用二进制、hardened runtime、entitlements、版本号）。正式发布要求工作区干净、有 Developer ID Application 证书和 `NOTARY_PROFILE`，缺一即失败，不会降级为 ad-hoc 签名。产物输出到 `dist/`，附 `.sha256` 文件和构建记录（源码提交、校验和）。公证凭据的一次性配置见脚本头部注释。

> 提示:ad-hoc 签名将 TCC 权限绑定到二进制哈希,重新编译后需在系统设置中重新授权。

## 渊源

Wand 的前身是 **Mavrick**——本项目的旧名,也是核心思路的来源:在 HID 层抢占 Siri Remote、通过私有多点触控接口驱动光标、把遥控器输入映射为桌面操作。

Mavrick 本身基于 [Jinsoo An (machinarii)](https://github.com/machinarii) 的 [HyperVibe](https://github.com/machinarii/hypervibe)(MIT License)二次开发,HyperVibe 又基于 [@lauschue](https://github.com/lauschue) 的 [Remotastic](https://github.com/lauschue/Remotastic)。Remotastic 提供了 Siri Remote HID 处理、MultitouchSupport 集成和菜单栏框架;HyperVibe 在此基础上增加了可配置工作流、键盘快捷键与手势支持。光标边缘贴合与拖拽优化合并自 HyperVibe PR #1,感谢 [@ChestnutLUO](https://github.com/ChestnutLUO)。

## 许可

MIT —— 见 [LICENSE](LICENSE)。
