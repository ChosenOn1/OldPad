#!/usr/bin/env python3
"""Exercise the real Sparkle installer on two isolated bundles over loopback."""
import argparse
import base64
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

root = Path(__file__).resolve().parents[1]
os.chdir(root)
source = root / ".build/Xcode/Build/Products/Release/OldPad.app"
frameworks = source / "Contents/Frameworks"


def run(*args):
    subprocess.run(args, check=True)


def make_app(folder, number, address, public_key, identifier):
    work = folder.parent
    bundle = folder / "OldPad.app"
    run("ditto", source, bundle)
    info = bundle / "Contents/Info.plist"
    values = plistlib.loads(info.read_bytes())
    for key in ("SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates", "SUAutomaticallyUpdate"):
        values[key] = settings[key]
    values.update(CFBundleIdentifier=identifier, CFBundleVersion=str(number),
                  CFBundleShortVersionString=f"0.1.{number - 11}",
                  SUPublicEDKey=public_key,
                  SUFeedURL=address + "/appcast.xml")
    info.write_bytes(plistlib.dumps(values))
    run("cp", work.parent / "probe", bundle / "Contents/MacOS/OldPad")
    run("codesign", "--force", "--sign", "-", bundle)
    if number == 12 and work.name != "manual":
        return bundle
    run("python3", "Tools/release.py", "package", "--app", bundle, "--test-url", address,
        "--test-key", work / "key", "--output", folder / "feed")
    return bundle


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        work = self.server.work
        status = work / "base/status"
        mode = status.read_text() if status.exists() else "background"
        folder = work / ("base" if mode == "current" else "next") / "feed"
        name = self.path.split("?")[0]
        if mode == "no-release" or name not in ("/appcast.xml", "/OldPad-0.1.2-13.zip"):
            self.send_error(404)
            return
        data = (folder / name[1:]).read_bytes()
        is_feed = name.endswith(".xml")
        if mode == "invalid-feed" and is_feed:
            data = data.replace(b"0.1.2", b"0.1.9")
        if not is_feed and mode == "background" and work.name == "manual":
            self.server.unexpected_download = True
        if not is_feed and (mode == "invalid-package" or work.name == "invalid-automatic"):
            data = bytes([data[0] ^ 1]) + data[1:]
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "application/xml" if is_feed else "application/zip")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if not is_feed and work.name == "disable-downloading":
            time.sleep(0.5)
        self.wfile.write(data)


if not (frameworks / "Sparkle.framework").exists():
    raise SystemExit("请先构建包含 Sparkle 的 Release 版本。")
settings = plistlib.loads((root / "Resources/Info.plist").read_bytes())
cases = ("manual", "restart", "quit", "disable-ready", "disable-downloading", "disable-quit",
         "skip-ready", "invalid-automatic")
parser = argparse.ArgumentParser()
parser.add_argument("--scenario", choices=cases)
args = parser.parse_args()


def exercise(work):
    identifier = "local.oldpad.updatetest." + uuid.uuid4().hex
    work.mkdir()
    status = work / "base/status"
    key = work / "key"
    key.write_bytes(base64.b64encode(os.urandom(32)))
    key.chmod(0o600)
    public = subprocess.check_output(["xcrun", "swift", "-e", """
        import Foundation
        import CryptoKit
        let seed = Data(base64Encoded: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!
        print(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation.base64EncodedString())
    """, str(key)], text=True).strip()
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.work = work
        server.unexpected_download = False
        url = f"http://127.0.0.1:{server.server_port}"
        app = make_app(work / "base", 12, url, public, identifier)
        make_app(work / "next", 13, url, public, identifier)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        run("open", "-g", "-n", app)
        last = None
        reopened = False
        for _ in range(900):
            time.sleep(0.1)
            if status.exists():
                state = status.read_text()
                if state != last:
                    print(state, flush=True)
                    last = state
                if state.startswith("FAIL"):
                    raise SystemExit(1)
                if state == "quit" and not reopened:
                    info = app / "Contents/Info.plist"
                    if info.exists() and plistlib.loads(info.read_bytes())["CFBundleVersion"] == "13":
                        run("codesign", "--verify", "--deep", "--strict", app)
                        run("open", "-g", "-n", app)
                        reopened = True
                if state == "PASS":
                    if server.unexpected_download:
                        raise SystemExit("自动更新关闭时不应下载更新包")
                    if work.name == "disable-quit":
                        time.sleep(3)
                    expected = "13" if work.name in ("manual", "restart", "quit") else "12"
                    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"] != expected:
                        raise SystemExit("更新后的版本不符合预期")
                    run("codesign", "--verify", "--deep", "--strict", app)
                    break
        else:
            raise SystemExit(f"安装测试超时，最后状态为 {last}")
        server.shutdown()


with tempfile.TemporaryDirectory(dir=root / ".build", prefix="UpdateTest.") as tmp:
    run("xcrun", "swiftc", "-swift-version", "5", "-warnings-as-errors", "-parse-as-library",
        "-F", ".build/SparkleTools", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        "OldPad/Updater.swift", "OldPad/LaunchPolicy.swift", "Tests/UpdateProbe.swift", "-o", Path(tmp) / "probe")
    for scenario in ([args.scenario] if args.scenario else cases):
        print("Testing", scenario, flush=True)
        exercise(Path(tmp) / scenario)
