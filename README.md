# Mini 用量条 — Codex / Antigravity 剩余用量菜单栏工具

一个使用 Swift 和 AppKit 编写的 macOS 菜单栏小工具，用于快速查看 **GPT（Codex）** 与 **Gemini（Antigravity）** 的剩余用量。此项目为非官方工具，与 OpenAI、Google 无隶属关系。

## 菜单栏显示效果

运行后，Mini 用量条会显示在 macOS 顶部菜单栏中：默认左右并排展示（左侧 GPT，右侧 Gemini），也可在「关于 Mini 用量条」中自由切换为仅显示其中一项。`5h` 表示 5 小时周期的剩余用量，`1w` 表示每周剩余用量；下图中 GPT 为 100% / 87%，Gemini 为 88% / 96%。

![Mini 用量条菜单栏截图：左侧 GPT（5h 100%，1w 87%），右侧 Gemini（5h 88%，1w 96%）](docs/images/menu-bar.png)

点击菜单栏图标可分组查看当前账号可用限额的重置时间，也可手动刷新、打开「关于」进行显示配置或退出应用。

![展开菜单：GPT 与 Gemini 分组剩余用量与重置时间、立即刷新、关于和退出](docs/images/menu-expanded.png)

## 功能

- 同时支持 **GPT（Codex）** 与 **Gemini（Antigravity）** 剩余用量查询，默认在菜单栏左右并排显示（左 GPT，右 Gemini）。
- 在「关于 Mini 用量条」中支持自定义菜单栏显示项：可选择**仅显示 GPT**、**仅显示 Gemini** 或**同时显示两者**（二选一或二选二），配置自动持久化并实时生效。
- 在菜单栏显示 5 小时（`5h`）和每周（`1w`）的剩余百分比；支持只有单周期限额的账号（仅显示可用周期）。
- Codex 按 `100% − 已用百分比` 计算剩余比例，Antigravity 直接使用接口返回的 `remaining_fraction` 换算为剩余百分比。
- 两个数据源并行独立刷新，互不阻塞；关闭某一项显示后不会再触发对应后台拉取。
- 点击菜单栏图标查看各分组剩余用量和重置时间。
- 每 60 秒自动刷新，也可在菜单中选择“立即刷新”（快捷键 `⌘R`）。
- 通过菜单中的“退出”（快捷键 `⌘Q`）关闭应用。

## 运行要求

- macOS 14.0 或更高版本（当前构建的最低版本）。
- 可用于目标 macOS 版本的 Xcode 和 macOS SDK，项目使用 Swift 5 语言模式。
- **使用 GPT（Codex）显示时**：本机安装可用的 `codex` 命令行组件并完成登录。程序也会尝试查找 ChatGPT/Codex 应用内附带的组件，具体可用性取决于所安装的版本。
- **使用 Gemini（Antigravity）显示时**：本机安装可用的 `agy` 命令行组件（自动查找 `~/.gemini/bin/agy`、Homebrew 及 `PATH`）并完成登录。
- 如仅使用其中一种工具，可在「关于 Mini 用量条」中仅勾选对应的显示项。

## 构建与运行

1. 下载源码，用 Xcode 打开 `MiniUsageBar.xcodeproj`。
2. 选择 **MiniUsageBar > My Mac**。
3. 在目标的 **Signing & Capabilities** 中选择自己的开发团队；如有需要，将 Bundle Identifier 改为自己的唯一标识符。
4. 点击运行，菜单栏中会出现用量图标。

构建产物输出到项目根目录的 `.build/`，该目录已由 `.gitignore` 排除。项目当前使用自动签名和 `Apple Development` 签名身份，并已开启 Hardened Runtime；这些开发配置不代表应用已经完成分发签名或公证。

目标的最低系统版本使用 `$(RECOMMENDED_MACOSX_DEPLOYMENT_TARGET)`，当前环境解析为 macOS 14.0；`Info.plist` 的 `LSMinimumSystemVersion` 跟随该部署目标。升级 Xcode 后推荐值可能变化，请在构建前确认目标的 **macOS Deployment Target**。

## 数据与隐私

- **Codex（GPT）**：程序启动本机的 `codex app-server`，通过标准输入和输出调用 `account/rateLimits/read` 获取用量，使用的是运行者本机的登录状态。
- **Antigravity（Gemini）**：程序调用本机的 `agy usage --json` 读取当前登录账号的配额数据（Antigravity 返回的 `Claude and GPT models` 分组数据目前已同步解析保留在内存中，暂未在界面展示）。

源码不需要填写 API Key，也不包含开发者的账号、密码或登录令牌。应用代码没有实现自建服务器上传或遥测；本地 CLI 组件自身会连接其官方服务获取账号数据。

请勿提交登录凭据、环境文件、签名私钥或包含敏感信息的日志。`.gitignore` 已排除常见本地环境文件、签名文件、构建产物和 Xcode 个人配置，但无法代替发布前的人工检查，也不会移除已经被 Git 跟踪的文件。

## 已知限制

- 依赖本机 `codex` 与 `agy` 可执行文件的位置及接口响应格式，相关组件更新后可能需要适配。
- 支持 5 小时和每周两种限额周期，并根据账号实际可用的限额显示；其他周期暂不支持。
- 程序会从本机应用目录和常见安装路径查找 `codex` 和 `agy`，目前仅检查文件是否可执行，未验证其签名。请确保使用可信来源安装的组件。
- 用量刷新失败时显示错误信息；重置时间按系统本地时区显示。

如果提示找不到组件，请确认已安装对应的 `codex` 或 `agy` 命令行组件；如果读取失败，请确认对应组件的登录状态、网络连接和账号用量接口是否可用。

## 自定义

主要代码位于 `MiniUsageBar/main.swift`：

- 字体大小：搜索 `monospacedDigitSystemFont(ofSize: 9`。
- 两行间距和垂直位置：调整 `MenuBarMeter.drawSlot` 中两行文字的绘制坐标。
- 状态栏宽度：状态栏使用 `NSStatusItem.variableLength`，可在 `MenuBarMeter.render` 中调整单显（`70pt`）和双显（`146pt`）画布尺寸。
- 自动刷新间隔：搜索 `withTimeInterval: 60`，菜单栏逻辑位于 `AppDelegate` 中。
- 菜单栏图标：GPT 图标位于 `MiniUsageBar/MenuBarKnot.png`，Gemini 图标位于 `MiniUsageBar/Assets.xcassets/MenuBarGemini.imageset/`，均建议使用透明背景，按模板图像自动适配系统外观与选中状态。

## 开发者

[carlzhang（Carl Zhang）](https://github.com/carlzhang123)

Copyright (c) 2026 carlzhang (Carl Zhang)。

项目源码：[carlzhang123/MiniUsageBar](https://github.com/carlzhang123/MiniUsageBar)。作者信息见 [AUTHORS.md](AUTHORS.md)。

也可从应用菜单中的“关于 Mini 用量条”查看开发者信息、GitHub 链接并配置菜单栏显示项。

## 许可与素材

本项目源码采用 GNU Affero General Public License v3.0（AGPL-3.0-only）许可，完整条款见 [LICENSE](LICENSE)。

第三方商标和图标的权利归各自权利人所有，不因本项目的源码许可证而获得额外授权。
