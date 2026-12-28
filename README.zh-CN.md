# OldPad — 免费开源的 Mac 启动台替代工具

[English](README.md) · **简体中文** · [版本下载](https://github.com/ChosenOn1/OldPad/releases) · [从源码运行](#从源码运行)

升级到 **macOS Tahoe（macOS 26）** 后，想继续用熟悉的 Launchpad？四指捏合打开 OldPad，双指左右翻页，把两个应用拖到一起就能创建分组。也可以直接输入拼音首字母，按回车启动应用。

OldPad 是用 Swift 和 AppKit 开发的原生 Mac 应用启动器，永久免费、完全开源。支持搭载 **Apple 芯片** 且运行 **macOS 14 或更高版本** 的 Mac。

![OldPad 展开日常分组，回到启动台后输入拼音首字母 rl 找到分组里的日历](Docs/OldPad-demo-zh.webp)

*演示使用模拟应用。即使「日历」放在分组里，输入 `rl` 也能找到它。* [查看静态大图](Docs/OldPad.jpg)

## 安装与首次打开

1. 从 [GitHub Releases](https://github.com/ChosenOn1/OldPad/releases) 的 **Assets** 中下载 `.dmg`。首次安装只需要这个文件，`.zip` 和 `appcast.xml` 供 OldPad 自动更新使用。
2. 双击打开磁盘映像，把 OldPad 拖入「应用程序」文件夹，再从那里打开。
3. 默认 **双击同一侧的 Option（⌥）键** 即可在指针所在的屏幕上打开或收起启动台。输入应用名，按回车启动。

OldPad 当前采用本地临时签名，尚未经过 Apple 公证。如果 macOS 提示无法验证开发者，请先确认安装包来自官方仓库，再参考[首次打开说明](Docs/Usage.md#安装与启动)。如果系统明确提示有恶意软件或文件已损坏，请停止安装。详见 [Apple 安全提示](https://support.apple.com/zh-cn/102445)。

## 搜索和整理应用

| 想做什么 | 操作 |
| --- | --- |
| 按页浏览 | 双指左右滑动翻页。每页固定 5 行 × 7 列，移动或隐藏图标后只在当前页补位。 |
| 用拼音搜索 | 输入「日历」、全拼 `rili` 或首字母 `rl` 都能找到「日历」。按 Esc 清空搜索，回到原来的页面。 |
| 找回图标位置 | 右击搜索结果，选择「在启动台中定位」。OldPad 会跳到对应页面并高亮图标，放在分组里的应用也能定位。 |
| 跨页拖动 | 长按图标，拖到页码圆点上停留约 0.3 秒。可以直接放到目标页缩略图上，也可以等翻页后再选位置。 |
| 直接打开分组里的应用 | 把一个应用拖到另一个应用上，右击分组，选择「改为大分组」。大分组占 2 × 2 格，最多可直接点击 9 个应用图标。 |
| 一键启动整组应用 | 右击分组，选择「全部启动」。OldPad 会跳过已运行的应用，实际要启动 5 个或更多应用时先请你确认。 |

## 触控板手势与快捷键

**四指或五指捏合打开，张开收起。** 在启动台按 **⌘ ,** 进入设置，可在「快捷键与手势」中[自定义快捷键](Docs/Usage.md#自定义快捷键)，也可单独开关两种捏合手势。在「通用」中开启「登录时启动」后，OldPad 会在登录时进入后台。

如果双击 Option 同时唤起了其他应用，可以录制自定义组合键来替换它。点「恢复默认」可重新启用双击 Option。

### 四指捏合同时打开了系统的「App」怎么办？

OldPad 是独立的启动台，保留 macOS 原有的手势和快捷键设置。想保留系统手势，可以关闭 OldPad 的四指捏合，改用五指或快捷键。想用四指打开 OldPad，可按[四指捏合冲突指引](Docs/Usage.md#四指捏合冲突)调整系统手势。捏合识别使用 macOS 非公开接口，兼容性可能随系统更新变化。

## 隐私与更新

应用搜索、布局和手势识别都在本机完成，OldPad 没有内置统计。运行时每天通过 Sparkle 从 GitHub 检查更新，部分节日前后可能联网校时。默认在后台下载更新，正常退出时安装。关闭「设置 → 通用 → 自动更新」后仍会每天检查。详见[隐私与权限](Docs/Privacy.md)。

「隐藏应用」只改变启动台里的显示，仍可通过搜索找到。**「卸载…」会请求访达将应用包移到废纸篓。**

## 从源码运行

从源码构建需要 Apple 芯片 Mac、Xcode 26 或更高版本，以及 macOS 26 或更高版本的 SDK。首次构建需要联网，Swift Package Manager 会获取锁定版本的 Sparkle。在项目根目录执行以下命令。

```sh
./build.sh
open outputs/OldPad.app
```

脚本会更新 `outputs/OldPad.app`。如果已有实例在运行，请先在启动台点搜索框右侧的「…」，选择「退出 OldPad」，再打开新版。也可以用 Xcode 打开 [OldPad.xcodeproj](OldPad.xcodeproj) 运行。

## 文档与许可证

[使用指南](Docs/Usage.md) · [隐私与权限](Docs/Privacy.md) · [构建和测试](Docs/Development.md) · [版本记录](CHANGELOG.md) · [提交反馈](https://github.com/ChosenOn1/OldPad/issues)

OldPad 源码采用 [GNU 通用公共许可证第 3 版](LICENSE)（`GPL-3.0-only`）。更新组件使用 [Sparkle 及其随附许可](Resources/Sparkle-LICENSE.txt)。
