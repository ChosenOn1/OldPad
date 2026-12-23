#!/usr/bin/env python3
"""Package locally by default. Only draft and publish may write to GitHub."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / ".build/SparkleTools/bin"
REPO = "ChosenOn1/OldPad"
SITE = f"https://github.com/{REPO}"
FEED = f"{SITE}/releases/latest/download/appcast.xml"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def digest(file):
    return "sha256:" + hashlib.sha256(file.read_bytes()).hexdigest()


def sparkle_pin():
    path = ROOT / "OldPad.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    pins = json.loads(path.read_text())["pins"]
    pin, = [p["state"] for p in pins if p["identity"] == "sparkle"]
    return pin


def changes(version, build):
    log = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    section = log.partition(f"## {version}（构建 {build}）\n")[2]
    return section.partition("\n## ")[0].strip()


def check_app(app, test_url, *, check_release_key=True):
    require(app.name == "OldPad.app", "请提供 OldPad.app。")
    contents = app / "Contents"
    plist = plistlib.loads((contents / "Info.plist").read_bytes())
    version, build = plist["CFBundleShortVersionString"], plist["CFBundleVersion"]
    require(re.fullmatch(r"\d+\.\d+\.\d+", version) and re.fullmatch(r"[1-9]\d*", build),
            "版本格式应为 x.y.z，构建号应为正整数。")
    require(all(plist.get(k) is True for k in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier",
                                                "SUVerifyUpdateBeforeExtraction")),
            "缺少 Sparkle 更新校验设置。")
    framework = contents / "Frameworks/Sparkle.framework"
    require((framework / "Sparkle").is_file(), "应用没有嵌入 Sparkle。")
    info = plistlib.loads((framework / "Resources/Info.plist").read_bytes())
    require(info["CFBundleShortVersionString"] == sparkle_pin()["version"], "Sparkle 版本与工程不一致。")
    require((contents / "Resources/Sparkle-LICENSE.txt").read_bytes() ==
            (ROOT / "Resources/Sparkle-LICENSE.txt").read_bytes(), "Sparkle 许可文件缺失或不匹配。")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    if test_url:
        require(re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", test_url)
                and plist["CFBundleIdentifier"].startswith("local.oldpad.updatetest.")
                and plist["SUFeedURL"] == test_url + "/appcast.xml",
                "测试仅接受隔离的包标识和对应的回环地址。")
    else:
        source = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString", "SUPublicEDKey"):
            require(plist[key] == source[key], f"应用与源码的 {key} 不一致。")
        require(plist["SUFeedURL"] == source["SUFeedURL"] == FEED, "正式更新地址不匹配。")
        project = (ROOT / "OldPad.xcodeproj/project.pbxproj").read_text()
        for field, value in (("CURRENT_PROJECT_VERSION", build), ("MARKETING_VERSION", version)):
            require(set(re.findall(rf"\b{field} = ([^;]+);", project)) == {value},
                    f"请同步工程的 {field}。")
        if check_release_key:
            key = output(BIN / "generate_keys", "--account", "OldPad", "-p")
            require(key == plist["SUPublicEDKey"], "钥匙串 OldPad 公钥和应用不一致。")
    return version, build, plist["CFBundleIdentifier"]


def install_note(app, *, markdown=False):
    signature = subprocess.check_output(["codesign", "-dvv", app], stderr=subprocess.STDOUT, text=True)
    if "Signature=adhoc" in signature:
        notice = (ROOT / "Tools/install-note.txt").read_text(encoding="utf-8").strip()
        intro, _, instruction = notice.partition("\n\n")
        require(intro and instruction and "\n" not in instruction,
                "请在 Tools/install-note.txt 中用空行分隔简介和操作指引。")
        return f"{intro}\n\n**{instruction}**" if markdown else notice
    require("Authority=Developer ID Application:" in signature, "请使用 Developer ID Application 签名。")
    subprocess.run(["xcrun", "stapler", "validate", app], check=True)
    return ""


def make_dmg(app, image):
    try:
        from dmgbuild import build_dmg
    except ImportError as error:
        raise SystemExit("请先在 Python 3.11+ 虚拟环境安装 Tools/dmg-requirements.txt。") from error

    with tempfile.TemporaryDirectory(dir=image.parent) as tmp:
        settings = json.loads(output("xcrun", "swift", ROOT / "Tools/InstallerBackground.swift",
                                     tmp, install_note(app)))
        settings.update({
            "files": [str(app)],
            "symlinks": {"Applications": "/Applications"},
            "background": str(Path(tmp) / "Install.png"),
            "icon": str(ROOT / "Resources/OldPad.icns"),
            "format": "UDZO",
        })
        staged = Path(tmp) / image.name
        build_dmg(str(staged), "OldPad", settings=settings)
        subprocess.run(["hdiutil", "verify", "-quiet", staged], check=True)
        staged.replace(image)


def verify_feed(folder, archive, prefix, bundle, version, build, key):
    feed = folder / "appcast.xml"
    verify = [BIN / "sign_update", "--verify", *key]
    subprocess.run([*verify, feed], check=True)
    channel = ET.parse(feed).find("channel")
    require(channel is not None and channel.findtext(SPARKLE + "bundleIdentifier") == bundle,
            "更新清单的应用标识不匹配。")
    item, = channel.findall("item")
    require(item.findtext(SPARKLE + "version") == build and
            item.findtext(SPARKLE + "shortVersionString") == version, "更新清单的版本不匹配。")
    enclosure = item.find("enclosure")
    require(enclosure is not None and enclosure.get("url") == prefix + archive.name and
            int(enclosure.get("length", 0)) == archive.stat().st_size, "更新包地址或长度不匹配。")
    subprocess.run([*verify, archive, enclosure.attrib[SPARKLE + "edSignature"]], check=True)


def package(args):
    require(bool(args.test_url) == bool(args.test_key), "--test-url 和 --test-key 必须一起使用。")
    app = args.app.resolve()
    version, build, bundle = check_app(app, args.test_url)
    tag = "v" + version
    folder = (args.output or ROOT / ".build" / ("TestFeed" if args.test_url else "Releases") / tag).resolve()
    key = ["--ed-key-file", args.test_key.resolve()] if args.test_url else ["--account", "OldPad"]
    prefix = (args.test_url or f"{SITE}/releases/download/{tag}") + "/"
    notes = changes(version, build)
    if args.test_url:
        require(folder not in args.test_key.resolve().parents, "测试密钥不能放入提供下载的目录。")
        notes = notes or f"OldPad {version}（构建 {build}）隔离升级测试。"
    require(notes, "请先在 CHANGELOG.md 中填写本次版本的更新说明。")
    folder.mkdir(parents=True, exist_ok=True)
    # Never feed previous releases or unrelated archives to generate_appcast.
    with tempfile.TemporaryDirectory(dir=folder.parent) as tmp:
        archive = Path(tmp) / f"OldPad-{version}-{build}.zip"
        subprocess.run(["ditto", "-c", "-k", "--keepParent", "--sequesterRsrc", app, archive], check=True)
        archive.with_suffix(".txt").write_text(notes, encoding="utf-8")
        feed = Path(tmp) / "appcast.xml"
        subprocess.run([BIN / "generate_appcast", *key, "--download-url-prefix", prefix,
                        "--embed-release-notes", "--maximum-deltas", "0", "-o", feed, tmp], check=True)
        verify_feed(Path(tmp), archive, prefix, bundle, version, build, key)
        artifacts = [archive, feed]
        if not args.test_url:
            # Build the manual installer after Sparkle has selected its ZIP.
            image = archive.with_suffix(".dmg")
            make_dmg(app, image)
            artifacts.append(image)
        for file in artifacts:
            file.replace(folder / file.name)
            print(folder / file.name)
    if not args.test_url:
        assets = {file.name: digest(folder / file.name) for file in artifacts}
        source = output("git", "rev-parse", "HEAD") if not output("git", "status", "--porcelain") else None
        record = {"commit": source, "assets": assets}
        (folder / "package.json").write_text(json.dumps(record, indent=2) + "\n")
        if not source:
            print("工作区有改动，此包仅供本地验证。发布前请从已提交的源码重新构建并打包。")


def release(args):
    plist = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    version, build = plist["CFBundleShortVersionString"], plist["CFBundleVersion"]
    tag = args.tag
    require(tag == f"v{version}" and re.fullmatch(r"v\d+\.\d+\.\d+", tag), "指定的标签和版本不一致。")
    require(output("git", "branch", "--show-current") == "main" and
            not output("git", "status", "--porcelain"), "请在干净的 main 分支打包并发布。")
    sha = output("git", "rev-parse", "HEAD")
    folder = ROOT / ".build/Releases" / tag
    archive = folder / f"OldPad-{version}-{build}.zip"
    image = archive.with_suffix(".dmg")
    feed = folder / "appcast.xml"
    files = {file.name: digest(file) for file in (image, archive, feed)}
    record = json.loads((folder / "package.json").read_text())
    require(record == {"commit": sha, "assets": files}, "本地源码或附件已变动，请重新打包。")
    verify_feed(folder, archive, f"{SITE}/releases/download/{tag}/", plist["CFBundleIdentifier"],
                version, build, ["--account", "OldPad"])
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["ditto", "-x", "-k", archive, tmp], check=True)
        app = Path(tmp) / "OldPad.app"
        check_app(app, None)
        notice = install_note(app, markdown=True) or "OldPad.app 已使用 Developer ID 签名并完成 Apple 公证。"
    download = f"{SITE}/releases/download/{tag}/{image.name}"
    print(f"{REPO}  {tag}（构建 {build}）  {sha}\n{notice}", flush=True)
    tag_ref = "refs/tags/" + tag
    peeled = tag_ref + "^{}"
    refs = output("git", "ls-remote", SITE + ".git", "refs/heads/main", tag_ref, peeled)
    remote = {ref: commit for commit, ref in (line.split() for line in refs.splitlines())}
    require(remote.get("refs/heads/main") == remote.get(peeled, remote.get(tag_ref)) == sha,
            "远程 main、发布标签和本地提交必须一致。")
    pages = json.loads(output("gh", "api", "--paginate", "--slurp", f"repos/{REPO}/releases?per_page=100"))
    drafts = []
    for page in pages:
        for item in page:
            if item["tag_name"] == tag:
                require(item["draft"] and not item["prerelease"], "同名 Release 已发布或为预发布版。")
                drafts.append(item)
            if not item["draft"] and not item["prerelease"]:
                for asset in item["assets"]:
                    match = re.fullmatch(r"OldPad-.*-(\d+)\.zip", asset["name"])
                    require(not match or int(match[1]) < int(build), "构建号必须高于已发布的稳定版。")
    if args.command == "draft":
        require(not drafts, "已有同名草稿，请检查附件和发布说明。")
        notes = (f"## 首次安装\n\n下载 [{image.name}]({download})，打开后将 OldPad 拖入「应用程序」文件夹。\n\n"
                 f"{notice}\n\n## 更新内容\n\n{changes(version, build)}\n\n"
                 f"[对应源码]({SITE}/archive/{sha}.zip) · [GPL-3.0-only]({SITE}/blob/{sha}/LICENSE) · "
                 f"[Sparkle 许可]({SITE}/blob/{sha}/Resources/Sparkle-LICENSE.txt) · "
                 f"[Sparkle 源码](https://github.com/sparkle-project/Sparkle/tree/{sparkle_pin()['revision']})")
        subprocess.run(["gh", "release", "create", tag, image, archive, feed, "--repo", REPO, "--draft",
                        "--verify-tag", "--target", sha, "--title", f"OldPad {version}", "--notes", notes],
                       check=True)
        return
    require(len(drafts) == 1, "找不到唯一的待发布草稿。")
    draft = drafts[0]
    assets = draft["assets"]
    require(len(assets) == len(files) and
            all(a["state"] == "uploaded" for a in assets) and
            {a["name"]: a.get("digest") for a in assets} == files,
            "草稿附件不完整或 SHA-256 与本地不一致。")
    body = (draft.get("body") or "").replace("\r\n", "\n")
    require(download in body and f"{SITE}/archive/{sha}.zip" in body and notice in body,
            "请核对草稿中的 DMG 下载链接、源码链接和签名说明。")
    subprocess.run(["gh", "release", "edit", tag, "--repo", REPO, "--draft=false",
                    "--verify-tag", "--latest"], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command")
    dmg = sub.add_parser("dmg", help="仅制作首次安装 DMG，不访问 Sparkle 密钥")
    dmg.add_argument("--app", type=Path, default=ROOT / "outputs/OldPad.app")
    pack = sub.add_parser("package", help="仅在本机打包")
    pack.add_argument("--app", type=Path, default=ROOT / "outputs/OldPad.app")
    pack.add_argument("--output", type=Path)
    pack.add_argument("--test-url", help="http://127.0.0.1:端口")
    pack.add_argument("--test-key", type=Path, help="测试用 Sparkle 密钥文件")
    sub.add_parser("draft", help="上传 DMG、ZIP 和更新清单并保存 GitHub 草稿").add_argument("tag")
    sub.add_parser("publish", help="验证草稿后对外发布并设为最新版").add_argument("tag")
    args = parser.parse_args()
    if args.command is None:
        args = parser.parse_args(["package"])
    if args.command == "dmg":
        app = args.app.resolve()
        version, build, _ = check_app(app, None, check_release_key=False)
        image = app.parent / f"OldPad-{version}-{build}.dmg"
        make_dmg(app, image)
        print(image)
    elif args.command == "package":
        package(args)
    else:
        release(args)


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError, KeyError, ValueError, ET.ParseError) as error:
        raise SystemExit(f"操作中止，{error}") from error
