# OldPad 构建和测试

[中文首页](../README.zh-CN.md) · [English](../README.md) · [使用指南](Usage.md) · [隐私与权限](Privacy.md)

## 构建

在 Apple 芯片 Mac 上安装 Xcode 26 或更高版本（含 macOS 26 或更高版本的 SDK），从项目根目录运行命令。部署目标为 macOS 14，构建脚本使用 Swift 5 语言模式和 arm64 架构。首次构建通过 Swift Package Manager 获取锁定的 Sparkle 版本。打包及发布流程见[更新包与发布](Releases.md)。

```sh
./build.sh
codesign --verify --strict --verbose=2 outputs/OldPad.app
```

若想保留已有应用包，可以把 Release 构建到单独目录。

```sh
xcodebuild -project OldPad.xcodeproj -scheme OldPad -configuration Release \
  -derivedDataPath "$PWD/.build/Check" -destination 'platform=macOS,arch=arm64' \
  ONLY_ACTIVE_ARCH=YES -quiet build
codesign --verify --strict .build/Check/Build/Products/Release/OldPad.app
```

单独的构建目录只隔离产物。启动相同包标识的应用时仍可能读写同一份偏好设置。验证布局改动请使用测试数据。

### 构建号与数据兼容

分发新构建时，同步递增 `Resources/Info.plist` 的 `CFBundleVersion` 和工程的 `CURRENT_PROJECT_VERSION`，使用正整数。构建号独立于市场版本。布局格式不兼容时，提升 [LayoutStorage.swift](../OldPad/LayoutStorage.swift) 中的格式版本并补齐历史格式读取、迁移备份和高版本拦截测试。避免在校验之前启动扫描或写入布局。

[布局保护测试](../Tests/LayoutStorageTest.swift) 使用内存偏好。图形测试可执行 `.build/OldPadQA --internal --layout-recovery --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES`，验证临时布局确认、取消、重开和迟到回调。

### 彩蛋专项

正式版（Release）将 `#oldpad-time` 当作普通搜索。编译时排除调试页和模拟时钟，忽略旧版本留下的时间锁，照常按节日窗口校时。

手动调试时，在 Xcode 中以 Debug 运行 OldPad。在启动台主搜索框完整输入 `#oldpad-time` 并回车，进入设置中的「彩蛋调试」。选择本地日期和时间，查看命中节日，点击「锁定时间」。下次打开时按该时刻判断，直到点击「清除」。锁定跨重启保留，期间跳过联网校时，普通设置也提供该入口。清除后下次打开设置时隐藏。重新锁定会重置调试次数。Debug 将彩蛋时间锁和出现次数单独保存，其他偏好和布局仍与正式版共用。独立的 OldPadQA 测试程序每次运行使用临时偏好。

每次打开只选一次。主题节日独占，即使南瓜没有抽中也不补抽。仅改变导航点的节日可与日常图标共存，优先于满月。主网格翻页保留烟花、飘雪、搜索装饰和导航图案，清除图标装饰。搜索、分组和确认层会隐藏彩蛋，返回只恢复可跨页的部分，烟花沿用首次打开的时间线。进入设置时收起启动台。

以下用例使用独立偏好。日期测试覆盖 12 个节日、农历闰月、时区、优先级与调试隔离。窗口测试通过搜索口令切换日期，再验证主网格、搜索、翻页、分组、关闭重开和清除。运行期间保持桌面解锁，让测试窗口获得焦点。追加 `--force-ca` 可验证 Core Animation 翻页。可用 2027 年 2 月 6 日、2 月 14 日、10 月 31 日和 12 月 25 日分别查看春节、情人节、万圣节和圣诞节。

```sh
mkdir -p .build
xcrun swiftc -swift-version 5 -warnings-as-errors -D DEBUG -module-cache-path "$TMPDIR/OldPadModuleCache" OldPad/EventTime.swift OldPad/EggSchedule.swift OldPad/Festival.swift Tests/FestivalTest.swift -o .build/FestivalTest
.build/FestivalTest
./Tests/build-qa.sh
.build/OldPadQA --internal --festivals --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

离屏检查口令时，按[应用分身专项](#应用分身专项)中的命令编译 `PageInteractionTest`，只运行 `.build/PageInteractionTest --egg-isolation`。默认验证正式版的搜索和旧时间锁处理。编译时加 `-D DEBUG` 可验证开发版的调试入口。

双击 [PreviewEggs.command](../Tests/PreviewEggs.command) 打开测试菜单。输入编号预览单个效果或组合。输入 `5 1 6` 可在第一行第六列预览小猫与月相，按 Esc 收起，回到菜单后输入 `q` 退出。测试程序使用内存布局，绕过时间和概率判断，不写入正式版的出现次数。指定位置时可强制查看净空不足的格子，须选有普通应用的位置。日常彩蛋的强制预览参数只编译进 OldPadQA。

从项目根目录运行以下专项。窗口用例期间请保持面板焦点。仅指定 `--eggs` 时自动检查组合、翻页中断、搜索、分组、布局变化、空闲释放和收起。添加效果参数后进入手动预览。

```sh
xcrun swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$TMPDIR/OldPadModuleCache" OldPad/EggSchedule.swift Tests/EggScheduleTest.swift -o .build/EggScheduleTest
.build/EggScheduleTest
./Tests/build-qa.sh
.build/OldPadQA --eggs --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

例如，分别执行以下命令预览效果。可用 `--internal` 或 `--external` 指定显示器。行列从 1 开始，`-LastPage` 从 0 开始。

```sh
.build/OldPadQA --eggs --nap -EggRow 2 -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --eggs --moon -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --eggs --kitten --moon -EggRow 1 -EggColumn 6 -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

[EggSchedule.swift](../OldPad/EggSchedule.swift) 内置 2026 至 2031 年的满月时刻。发版时按[美国海军天文台的月相年表](https://aa.usno.navy.mil/api/moon/phases/year?year=2031)补充后续年份的 Full Moon 时刻，按 UTC 存储并同步更新年度数量测试。运行时按电脑当前时区确定当地满月日。三个彩蛋都不会触发网络取时。

### 网络时间专项

[EventTime](../OldPad/EventTime.swift) 在面板完成打开时根据 [Festival.periods](../OldPad/Festival.swift) 检查是否需要取时。正式版只用打开时已有的可用时间判断节日。没有可用时间时，本次不显示节日，取时成功后下次打开生效。以下测试使用临时偏好，默认用模拟时间和响应验证请求范围、过期、重试、取消及离线重启。

```sh
mkdir -p .build
xcrun swiftc -swift-version 5 -warnings-as-errors -target arm64-apple-macosx14.0 -module-cache-path "$TMPDIR/OldPadModuleCache" OldPad/EventTime.swift Tests/EventTimeTest.swift -o .build/EventTimeTest
.build/EventTimeTest
```

需要验证[真实接口](Privacy.md#按需获取网络时间)时，单独运行 `.build/EventTimeTest --live`。测试临时提供一个覆盖当前时间的活动区间，检查 HTTPS 取时和第二次打开时复用结果，不修改正式版配置。

### 新应用自动收录专项

窗口测试在临时目录中复制独立的测试应用，验证一次复制完成、分阶段安装、搜索期间完成安装、面板收起后安装以及手动重扫去重。重叠扫描会检查目录不变时保留确认和拖动、目录变化时取消确认，以及手动重扫的优先级。测试使用独立的扫描来源和内存布局，不向日常使用的应用目录写入文件。

```sh
./Tests/build-qa.sh
.build/OldPadQA --internal --install-scan --no-capture -LastPage 0 -ShowInDock YES -DisablePinch YES -DisableFiveFingerPinch YES
```

### 分组一键启动专项

调度测试使用虚拟时钟，模拟慢盘、超时、校验失败、校验期间应用启动或移除，以及重复和迟到的回调。窗口专项使用内存布局，拦截系统启动请求。它会在内屏打开测试面板，请在测试期间保持窗口焦点。

```sh
mkdir -p .build
xcrun swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$TMPDIR/OldPadModuleCache" -D OLDPAD_QA OldPad/AppCatalog.swift OldPad/GroupLauncher.swift Tests/GroupLauncherTest.swift -o .build/GroupLauncherTest
.build/GroupLauncherTest
./Tests/build-qa.sh
.build/OldPadQA --internal --group-launch --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

修改确认层时另跑下文的 `--prompts`。验证系统启动请求时，用独立包标识的临时应用记录启动顺序，避免批量打开个人应用。

### 应用分身专项

在项目根目录使用 zsh 执行。模型测试使用内存偏好，离屏测试使用合成目录和本地事件。窗口测试请单独使用下文的 `--prompts`，覆盖改名、隐藏和模拟卸载时的取消、重复回调和收起重开。

```sh
mkdir -p .build
flags=(-swift-version 5 -warnings-as-errors -module-cache-path "$TMPDIR/OldPadModuleCache")
xcrun swiftc "${flags[@]}" OldPad/AppCatalog.swift OldPad/LayoutStorage.swift OldPad/Collections.swift Tests/ShortcutsTest.swift -o .build/ShortcutsTest
.build/ShortcutsTest
sources=(OldPad/*.swift)
xcrun swiftc "${flags[@]}" -whole-module-optimization -target arm64-apple-macosx14.0 -parse-as-library "${(@)sources:#OldPad/App.swift}" Tests/PageInteractionTest.swift -o .build/PageInteractionTest
.build/PageInteractionTest --shortcuts
```

大分组拖动、成员改名和辅助功能名称可单独运行 `.build/PageInteractionTest --large-groups` 验证。检查普通图标左右插入和让位时，运行 `.build/PageInteractionTest --grid-insertion`。

### 应用图标

用 Icon Composer 编辑 [OldPad.icon](../Resources/OldPad.icon)。其中 [浅色](../Resources/OldPad.icon/Assets/OldPadLight.png)和[深色](../Resources/OldPad.icon/Assets/OldPadDark.png)两张 1024 × 1024 源图使用相同的透明边距。更换素材时保留文件名和边距，避免系统裁切改变图标大小。

修改图标后，在已登录图形桌面并安装 Xcode 26 或更高版本的 Mac 上运行 `./Tools/MakeIcon.sh`。脚本用 `actool` 生成含两套外观的 `Resources/Assets.car`，再用 [MakeIcon.swift](../Tools/MakeIcon.swift) 生成十种规格的 [OldPad.icns](../Resources/OldPad.icns)。源图和生成文件一起更新。普通构建直接复制这两份资源和深色 PNG。若将来增加其他资源目录，需将图标一并交由 Xcode 编译，避免同时生成两份 `Assets.car`。

运行 `xcrun swift Tests/IconAssetsTest.swift outputs/OldPad.app` 检查成品的图标键、浅色和深色图层及兼容资源。窗口内的图标跟随 SwiftUI 的 `colorScheme`。在「关于」页保持窗口打开，依次切换浅色、深色、浅色，检查侧栏和主图同步更新。菜单栏仍使用系统单色九宫格。

## 启动方式

在 OldPad 已退出时运行以下命令，检查后台启动。当前窗口应能继续输入，图标按已保存的偏好显示。默认仅显示程序坞图标。再双击同一个应用，面板应打开并聚焦搜索框。

```sh
open -g "$PWD/outputs/OldPad.app" --args --background
```

[启动判断](../OldPad/LaunchPolicy.swift)读取本次进程参数和 macOS 的启动事件。登录项、服务、系统恢复和明确的非默认启动不显示面板。后续打开请求独立判断，不沿用进程启动参数。

| 启动来源 | 传给新进程的参数 | 显示面板 |
| --- | --- | --- |
| 用户首次或再次手动打开 | 无 | 是 |
| 后台启动 | `--background` | 否 |
| 更新完成后，由更新器立即重启 | Sparkle 一次性标记或 `--after-update` | 否 |
| 异常退出后，由恢复程序自动重启 | `--recovery` | 否 |

Sparkle 使用系统接口重启，无法直接传入启动参数。[更新控制器](../OldPad/Updater.swift)在确认安装并立即重启后，仅在退出时记录目标构建。下一次启动消费标记，应用路径与目标构建都匹配且不足 30 秒时保持静默。重开请求独立处理。异常恢复参数仍为预留约定。

## 更新验证

先按[发布指南](Releases.md)准备匹配版本的 Sparkle 命令行工具，并构建 Release。在本机运行 `python3 Tests/test-update.py`。该脚本使用独立标识、临时密钥、回环服务器和单独的测试入口，实际调用更新控制器与 Sparkle 安装器。检查同版本、缺少发布、无效签名、取消、跳过、安装重启和测试偏好保留。测试不访问正式签名密钥，也不替换日常应用。

使用带完整设置界面的独立测试包补查以下路径。

- 「通用 → 软件更新」中的「自动更新」默认开启。确认后台下载和验证不会打断搜索或收起启动台。更新就绪后，收起面板不应触发安装。分别验证正常退出时安装、在「关于」立即安装并重启和跳过此版本。
- 在发现新版本前关闭「自动更新」，核对重启后仍关闭，后台照常检查清单，但不自动下载。确认「关于」仍可手动检查、下载和安装。
- 分别在后台下载时和准备就绪后关闭「自动更新」，核对自动安装已撤销。若下载仍在进行，等准备完成后检查取消结果。在隔离包中验证正常退出后再次打开时仍为原版本，手动更新仍可用。
- 两种状态下都要检查「关于」旁的圆点、切换页面和关窗后的行为。启动台不得显示更新文字或弹窗，也不应收到系统通知。

## 代码入口

| 模块 | 主要文件 |
| --- | --- |
| 生命周期、菜单栏、快捷键与手势 | [App.swift](../OldPad/App.swift)、[PinchMonitor.swift](../OldPad/PinchMonitor.swift) |
| 设置与手势冲突指引 | [SettingsWindow.swift](../OldPad/SettingsWindow.swift)、[GestureDetection.swift](../OldPad/GestureDetection.swift)、[GestureBanner.swift](../OldPad/GestureBanner.swift)、[GestureGuide.swift](../OldPad/GestureGuide.swift) |
| 更新设置、后台检查与安装 | [UpdateView.swift](../OldPad/UpdateView.swift)、[Updater.swift](../OldPad/Updater.swift)、[LaunchPolicy.swift](../OldPad/LaunchPolicy.swift) |
| 扫描、搜索与图标缓存 | [AppCatalog.swift](../OldPad/AppCatalog.swift)、[Artwork.swift](../OldPad/Artwork.swift) |
| 布局存储和分组 | [Collections.swift](../OldPad/Collections.swift)、[LargeFolder.swift](../OldPad/LargeFolder.swift)、[FolderInteraction.swift](../OldPad/FolderInteraction.swift) |
| 页面、翻页与缩略图 | [Geometry.swift](../OldPad/Geometry.swift)、[Paging.swift](../OldPad/Paging.swift)、[MetalPaging.swift](../OldPad/MetalPaging.swift)、[PageThumbnails.swift](../OldPad/PageThumbnails.swift) |
| 应用管理与系统交互 | [AppMenu.swift](../OldPad/AppMenu.swift)、[ApplicationActions.swift](../OldPad/ApplicationActions.swift)、[FinderTrash.swift](../OldPad/FinderTrash.swift)、[DockDrag.swift](../OldPad/DockDrag.swift) |

新增 Swift 文件时，请把它加入 Xcode 的 OldPad 目标。测试脚本按文件名匹配源码，单独通过测试不能证明正式目标已包含新文件。

## 常规测试

日常修改只验证本次改动及直接受影响的功能。以下脚本会运行全部常规用例，须先取得用户对本次全量验证的明确同意。

```sh
./Tests/run.sh --all
```

脚本执行类型检查、阻塞式弹窗检查、启动来源、应用目录和布局等单元测试，以及使用模拟数据的离屏交互测试。[捏合测试](../Tests/PinchTest.swift)用模拟触点验证四指和五指开合。[手势检测测试](../Tests/GestureDetectionTest.swift)使用模拟偏好区分四指捏合、张开和状态不明的情形，不修改系统开关。离屏测试不会验证真实桌面的输入焦点、触控板手感或程序坞拖放。修改应用管理功能时，只使用临时应用包和模拟回收操作。

## 窗口测试

先退出正在运行的 OldPad，避免快捷键冲突。以下命令需要已登录的图形桌面。日常验证时，在项目根目录执行第一条构建命令，再从下方选择相关专项用例。第二条命令运行完整窗口测试，须先取得用户本次明确同意。

```sh
./Tests/build-qa.sh
.build/OldPadQA --all --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

窗口和离屏测试每次只选一个测试模式。缺少模式、拼错模式或混用互斥模式时，进程会在打开测试窗口前以状态码 64 退出。完整流程均须显式使用 `--all`。手势、内存、空闲和压力专项独立运行。只检查窗口参数解析可执行以下命令。

```sh
mkdir -p .build
xcrun swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$TMPDIR/OldPadModuleCache" Tests/WindowTestMode.swift Tests/WindowTestModeTest.swift -o .build/WindowTestModeTest
.build/WindowTestModeTest
```

`OldPadQA` 使用内存布局，搜索测试采用模拟应用「卫星」「卫星地图」。完整用例还会读取本机应用目录、检查翻页，并启动脚本生成的 `.build/OldPadLaunchProbe.app` 来验证启动后收起面板。测试构建不执行真实回收操作。

**默认不保存截图。** 显式传入 `--capture` 才会把启动台视图写入 `.build/`。同时指定 `--no-capture` 时禁止导出。截图可能包含应用名称、图标和桌面背景。分享测试日志或截图前，请先检查内容。

### 启动与再次打开

第一条命令检查普通启动和搜索焦点。后三条检查后台启动不创建面板，用户再次打开时可直接搜索。这里模拟不同的启动参数，不会实际安装更新或触发崩溃。

```sh
.build/OldPadQA --startup -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --startup --background --expect-silent -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --startup --after-update --expect-silent -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --startup --recovery --expect-silent -DisablePinch YES -DisableFiveFingerPinch YES
```

### 设置与手势提醒

登录项模型使用模拟服务，覆盖状态刷新、启停、审批、失败、慢响应及重开。快捷键模型用独立偏好和模拟注册器检查冲突、保留键、恢复默认和重启。启动方式专项检查登录事件静默和手动打开。可单独运行对应测试。

```sh
mkdir -p .build
xcrun swiftc -swift-version 5 OldPad/LoginItem.swift Tests/LoginItemTest.swift -o .build/LoginItemTest && .build/LoginItemTest
xcrun swiftc -swift-version 5 OldPad/LauncherHotKey.swift Tests/LauncherHotKeyTest.swift -o .build/LauncherHotKeyTest && .build/LauncherHotKeyTest
xcrun swiftc -swift-version 5 OldPad/LaunchPolicy.swift Tests/LaunchPolicyTest.swift -o .build/LaunchPolicyTest && .build/LaunchPolicyTest
```

设置窗口专项在单独的偏好域中录制快捷键，验证 Esc、切页、关窗、过期事件及恢复默认。通用页只读取登录项状态，不注册或注销。

```sh
.build/OldPadQA --settings --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

下列用例让[独立测试应用](../Tests/FullScreenHost.swift)先取得焦点，再从启动台的「… → 设置」打开窗口。两者都检查键盘焦点和窗口中心的点击归属。普通桌面用例还会切回原应用，再次打开设置，检查窗口和页面能否复用。全屏用例还会用 ⌘ , 重新打开设置，检查「添加应用」和「添加文件夹」两行菜单及系统选择器，取消后自动退出全屏，不添加扫描来源。外接屏使用 `--external`。

```sh
.build/OldPadQA --internal --desktop-menu --no-capture -ShowInDock YES -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --fullscreen-menu --no-capture -ShowInDock YES -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

从启动台「…」和 ⌘ , 打开设置，确认窗口不会被全屏面板遮挡。开启菜单栏图标后，右击九宫格也能打开设置。两个菜单都不直接列出捏合开关。新建设置窗口默认进入「通用」，依次检查「快捷键与手势」「反馈与支持」「关于」。在浅色和深色外观下检查侧栏选中态、分组、按钮、开关、禁用状态和文字对比度。

在「通用 → 图标显示」检查两个开关的四种组合。默认显示程序坞图标，隐藏菜单栏图标。核对修改即时生效、设置窗口仍可操作、重启后保留选择。两项都关闭时，从访达再次打开 OldPad，确认仍能通过启动台进入设置。在「通用 → 应用管理」核对隐藏应用管理和重新扫描入口。

实机检查时，使用不带手势禁用参数的测试实例。确认首次安装时两个开关均开启，升级时保留四指设置。分别测试仅四指、仅五指、两项全开和全关，检查启用的手势能捏合打开、张开收起，重启后各自保留选择。

模拟四指捏合冲突，确认「快捷键与手势」显示冲突行，点击「查看指引」再展开。启动台的「如何解决」可直接打开指引。点「×」后重开面板，提醒应保持隐藏。退出并重启测试程序后，同样的冲突应再次触发提醒。从系统设置返回后，确认已解除的冲突行和指引一起消失。仅开启五指、无冲突或系统状态不明时均不显示冲突行。开启手势但未连接触控板时仍可重试连接。无需更改系统手势。

### 常用单项检查

```sh
.build/OldPadQA --internal --prompts --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --folders --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --hidden-apps --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --app-actions --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --dock-paging --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --menu-cover --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

`--dock-paging` 在测试窗口内模拟左右固定的程序坞，检查同一个图标能来回翻页并移交给程序坞。需至少两页应用，拖放在进程内截获，不改系统程序坞。

`--internal` 指定内置屏幕，连接外接显示器后可换成 `--external`。省略屏幕参数时按鼠标所在位置选择。`-DisablePinch YES -DisableFiveFingerPinch YES` 关闭测试进程的全局手势监听。

### 确认、权限和错误提示

- 在全屏面板中使用 [Surface.confirm](../OldPad/Surface.swift) 异步确认。按 Esc、回车、点击遮罩或关闭面板时应安全取消。避免同步等待独立弹窗。
- 请求系统授权前先收起可能遮挡提示的窗口。检查拒绝、取消、超时、面板重开和重复回调。
- 普通错误使用 [AppDelegate.reportFailure](../OldPad/App.swift) 提示。面板关闭时，后台回调不应抢焦点或重新打开面板。
- 修改交互后，结合 `--prompts`、`--app-actions` 与实际屏幕上的焦点和键盘操作验证。

### 性能和渲染

在支持高刷的内置屏上关闭低电量模式后，可检查 5 秒空闲释放、图标复用和 Metal 翻页。最后一条命令验证 Core Animation 回退路径。

```sh
.build/OldPadQA --internal --panel-refresh --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --folders --icon-reuse --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --gestures --require-metal --check-textures --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
.build/OldPadQA --internal --gestures --force-ca --no-capture -LastPage 0 -DisablePinch YES -DisableFiveFingerPinch YES
```

`--memory` 用于观察收起后的内存。`--stress` 会反复重建网格和缓存，请与内存采样分开运行。更多场景见 [Integration.swift](../Tests/Integration.swift) 和 [PagingBenchmark.swift](../Tests/PagingBenchmark.swift)。
