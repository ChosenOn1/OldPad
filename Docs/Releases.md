# OldPad 更新包与发布

[构建和测试](Development.md) · [版本记录](../CHANGELOG.md) · [打包脚本](../Tools/release.py)

应用从 [GitHub 最新稳定版](https://github.com/ChosenOn1/OldPad/releases/latest/download/appcast.xml) 读取签名清单，清单中的 ZIP 地址固定到具体版本标签。只推送源码或保存草稿不会向用户推送更新。第一次使用更新器需要先手动安装含 Sparkle 的版本。

## 准备发布环境

从项目根目录执行命令。构建应用时 Xcode 会解析已锁定的 Swift Package。生成 DMG 需要 Python 3.11 或更新版本，请在虚拟环境中安装打包依赖，后续命令也在该环境中运行。

```sh
python3 -m venv .build/InstallDMG/venv
source .build/InstallDMG/venv/bin/activate
python3 -m pip install -r Tools/dmg-requirements.txt
```

仅体验首次安装时，按[构建说明](Development.md)生成应用，再运行 `python3 Tools/release.py dmg`。脚本在应用旁生成 `OldPad-版本号-构建号.dmg`，不需要 Sparkle 命令行工具或更新密钥。

在访达中打开镜像，检查白色背景上左侧的 OldPad、右侧的「应用程序」快捷方式和图标下方居中的拖放提示。临时签名版的安装窗口和发布草稿都使用[首次打开说明](../Tools/install-note.txt)。确认窗口底部的操作指引整段加粗，开启访达路径栏后仍完整可见。验证通过的 Developer ID 签名及公证版会自动省略首次打开说明。

制作更新包和发布时还需准备与工程版本一致的 [Sparkle 2.11.1 命令行工具](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1)。

```sh
(
  set -eu
  mkdir -p .build/SparkleTools
  cd .build/SparkleTools
  curl -fL https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz -o archive.tar.xz
  echo 'd1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98  archive.tar.xz' | shasum -a 256 -c -
  tar -xf archive.tar.xz
)
```

项目专用的 EdDSA 私钥保存在发布者的 macOS 钥匙串。用 `.build/SparkleTools/bin/generate_keys --account OldPad -p` 检查公钥是否与 [Info.plist](../Resources/Info.plist) 的 `SUPublicEDKey` 相同。更换发布机器时需要恢复原密钥。妥善保管离线备份，私钥不得放进仓库、下载目录或发布附件。独立维护的分支如要提供自己的更新，应先使用独立的包标识、密钥、下载地址和仓库。

Sparkle 对清单和 ZIP 的签名与 Apple 代码签名分别验证。当前工程的临时签名可用于本地升级测试，外部用户初次下载时可能无法直接打开。面向公众分发建议使用 Developer ID Application，启用 Hardened Runtime，在 Xcode 的 Archive 和 Distribute App 流程中为应用及嵌套组件签名，完成 [Apple 公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) 并将票据装订到应用，再把最终的 `OldPad.app` 传给打包脚本。

## 本地打包

1. 递增 [工程](../OldPad.xcodeproj/project.pbxproj) 与 Info.plist 中的构建号，同步版本号。每个稳定版使用独立版本标签。
2. 在 [CHANGELOG.md](../CHANGELOG.md) 中按 `## 0.1.1（构建 13）` 格式填写本次更新说明。每次对外发布只保留一条记录，内部测试构建不单独列出。脚本会将该段以纯文本嵌入更新清单。
3. 从准备发布的干净提交重新构建，按 [构建和测试](Development.md) 验证本次变更。脚本会核对版本和签名，但无法单凭版本号判断二进制的来源。

```sh
python3 Tools/release.py package --app outputs/OldPad.app
```

默认命令 `python3 Tools/release.py` 等价于上述操作。它在 `.build/Releases/v0.1.1/` 下生成三个附件。Sparkle 的 [generate_appcast](https://sparkle-project.org/documentation/publishing/) 负责更新清单 `appcast.xml` 和升级包 `OldPad-0.1.1-13.zip` 的签名，脚本复验后再制作供手动安装的 `OldPad-0.1.1-13.dmg`。自动更新仅使用 ZIP。另存的 `package.json` 记录本地提交及附件摘要，只供脚本比对。修改已签名文件会使验证失败。工作区有未提交改动时生成的包只供本地检查。

## 隔离升级

使用同一独立包标识（以 `local.oldpad.updatetest.` 开头）、同一临时测试公钥及 `http://127.0.0.1:8741/appcast.xml` 构建两个测试包，后者的构建号更大。保留更新校验设置及 Sparkle 许可文件。使用独立偏好和临时布局，避免触发日常版本的降级保护。测试私钥文件应采用 Sparkle 支持的密钥格式，且在提供下载的目录之外。

```sh
python3 Tools/release.py package --app .build/UpdateTest/new/OldPad.app \
  --test-url http://127.0.0.1:8741 --test-key .build/UpdateTest/test.key \
  --output .build/UpdateTest/feed
python3 -m http.server 8741 --bind 127.0.0.1 --directory .build/UpdateTest/feed
```

从旧测试包检查更新，核对更新说明、取消、安装和重启。确认重启后保持静默，主动打开时布局保留。分别测试断网、篡改过的清单和 ZIP，确认应用拒绝异常更新且可以重试。测试结束后停止本地服务器。

## 对外发布

下列命令会写入 GitHub。请将示例中的 `v0.1.1` 换成本次版本号。使用已登录且对 `ChosenOn1/OldPad` 有发布权限的 GitHub CLI（`gh`）。发布前确保与安装包对应的完整源码、工程、构建脚本、[GPL-3.0-only 许可证](../LICENSE) 和 [Sparkle 许可](../Resources/Sparkle-LICENSE.txt) 均已公开在该提交。保持对应源码及依赖可获取。

1. 确认当前是干净的 `main`，本地与远端提交一致，已从该提交重新构建并在默认目录打包。核对签名方式、更新内容和构建号。
2. 如尚无标签，创建并推送本次版本标签。已存在的标签须指向同一提交。

```sh
git tag -a v0.1.1 -m "OldPad 0.1.1"
git push origin refs/tags/v0.1.1
```

使用 HTTPS 时，如果普通 Git 尚未配置凭据，可将上面的推送命令换成 `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push origin refs/tags/v0.1.1`。该凭据设置只对这条命令生效。

3. 上传 DMG、ZIP 和更新清单并生成[草稿](https://cli.github.com/manual/gh_release_create)。脚本在说明中写入 DMG 下载链接、首次安装步骤、签名状态、源码与许可链接。若上传中断，检查 GitHub 上已有草稿，补齐缺失附件，保持文件与本地相同。

```sh
python3 Tools/release.py draft v0.1.1
```

4. 在 GitHub 复核草稿。以下命令会比对附件数量、上传状态及 SHA-256，重新核对源码、标签、签名和构建号，然后将草稿[发布为最新稳定版](https://cli.github.com/manual/gh_release_edit)。开启不可变发布后，正式发布的附件和标签会被锁定。修复问题时请递增版本号与构建号。

```sh
python3 Tools/release.py publish v0.1.1
```

发布后检查首次安装链接、最新稳定版的清单和其中的 ZIP 均可下载，并在隔离环境验证从上一稳定版升级。
