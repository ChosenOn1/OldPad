# OldPad — A Launchpad alternative for macOS

[**简体中文**](README.zh-CN.md) · 四指捏合打开 Mac 启动台，输入拼音首字母 `rl` 就能找到「日历」。

OldPad is a free, open-source Mac app launcher built with Swift and AppKit. It brings the classic Launchpad experience to **macOS Tahoe (macOS 26)**. Pinch with four fingers to open a full-screen grid, swipe between pages and drag apps into folders.

**Apple silicon · macOS 14 or later · Interface mainly in Simplified Chinese**

[GitHub Releases](https://github.com/ChosenOn1/OldPad/releases) · [Build from source](#build-from-source) · [User guide in Chinese](Docs/Usage.md)

![OldPad opens the Daily folder, returns to the app grid and finds Calendar by typing cal](Docs/OldPad-demo-en.webp)

*In this demo with sample apps, typing `cal` finds Calendar inside the Daily folder.* [Static preview](Docs/OldPad.jpg)

## Try OldPad

1. Download the `.dmg` file under **Assets** on [GitHub Releases](https://github.com/ChosenOn1/OldPad/releases). OldPad uses the `.zip` and `appcast.xml` files for automatic updates.
2. Open the disk image, drag OldPad into **Applications**, then open it from there.
3. By default, **double-tap the left or right Option (⌥) key** to open or close OldPad on the display under your pointer. Type an app name and press **Return** to launch it.

OldPad uses an ad hoc signature and hasn’t been notarized by Apple. If macOS can’t verify the developer, check the download source and follow [Apple’s instructions for opening apps safely](https://support.apple.com/en-us/102445). Stop if macOS reports malware or a damaged app.

## Find and organize apps

| What you want to do | How it works |
| --- | --- |
| Browse by page | Swipe left or right with two fingers. Each page has 5 rows and 7 columns. Moving or hiding an app only closes the gap on that page. |
| Search in Chinese | For an app named 日历 (Calendar), type `日历`, `rili` or the Pinyin initials `rl`. Press **Esc** to return to your page. |
| Find an icon in a folder | Right-click a search result and choose **在启动台中定位**. OldPad takes you to the icon and highlights it. |
| Move an app to another page | Hold the icon briefly, then drag it over the page dots. Drop it on a page preview or wait for the page to open and choose a spot. |
| Launch apps directly from a folder | Drag one app onto another. Right-click the folder and choose **改为大分组** to show up to nine clickable icons in a 2 × 2 space. |
| Start a whole workspace | Right-click a folder and choose **全部启动**. OldPad skips running apps and asks before starting five or more. |

## Trackpad gestures and shortcuts

Pinch with **four or five fingers** to open OldPad and spread them to close it. Press **⌘ ,** to open Settings. Under **快捷键与手势**, you can change the shortcut or turn each gesture on or off. To start OldPad in the background at login, enable **登录时启动** under **通用**.

If another app also responds to a double tap, record a custom shortcut in **快捷键与手势**. It replaces the double tap. Choose **恢复默认** to switch back.

### Why does pinching open two launchers?

OldPad runs as a separate Launchpad replacement and leaves system gestures unchanged. If a pinch opens both launchers, turn off four-finger pinch in OldPad and use five fingers instead. You can also [change the system gesture](Docs/Usage.md#四指捏合冲突). Pinch detection uses a private macOS interface and may change with system updates.

## Privacy and updates

Search, layout and gesture recognition stay on your Mac. OldPad has no built-in analytics. It checks GitHub daily for updates via Sparkle and may request network time around seasonal events. Automatic updates download in the background and install when you quit. Turning off **自动更新** under **通用** keeps daily checks enabled.

Hiding an app keeps it searchable. **卸载…** asks Finder to move the app to the Trash.

## Build from source

To build from source, use an Apple silicon Mac with Xcode 26 or later and the macOS 26 SDK or later. Run these commands from the repository root. The first build uses Swift Package Manager to fetch the pinned version of Sparkle.

```sh
./build.sh
open outputs/OldPad.app
```

The script updates `outputs/OldPad.app`. If OldPad is already running, choose **… → 退出 OldPad** beside the search field before opening the new build. You can also open [OldPad.xcodeproj](OldPad.xcodeproj) in Xcode.

## Documentation and license

**Guides in Chinese** · [User guide](Docs/Usage.md) · [Privacy and permissions](Docs/Privacy.md) · [Development](Docs/Development.md) · [Changelog](CHANGELOG.md)

OldPad is licensed under [GPL-3.0-only](LICENSE). [Sparkle license](Resources/Sparkle-LICENSE.txt) · [Report an issue](https://github.com/ChosenOn1/OldPad/issues)
