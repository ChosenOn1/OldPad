import Foundation

// Run from the project root, optionally passing a built OldPad.app to check packaging.
typealias Record = [String: Any]
func fail(_ message: String) -> Never {
    fputs("Icon assets: \(message)\n", stderr)
    exit(1)
}

let app = CommandLine.arguments.dropFirst().first
let contents = URL(fileURLWithPath: app.map { $0 + "/Contents" } ?? "Resources")
let resources = app == nil ? contents : contents.appendingPathComponent("Resources")
let plist = try Data(contentsOf: contents.appendingPathComponent("Info.plist"))
let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? Record
guard info?["CFBundleIconName"] as? String == "OldPad",
      info?["CFBundleIconFile"] as? String == "OldPad.icns" else { fail("incorrect Info.plist icon keys") }
let dark = app == nil ? "OldPad.icon/Assets/OldPadDark.png" : "OldPadDark.png"
for file in ["OldPad.icns", dark] {
    let path = resources.appendingPathComponent(file).path
    guard FileManager.default.isReadableFile(atPath: path) else { fail("missing \(file)") }
}

let tool = Process()
let pipe = Pipe()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
tool.arguments = ["assetutil", "--info", resources.appendingPathComponent("Assets.car").path]
tool.standardOutput = pipe
try tool.run()
let data = pipe.fileHandleForReading.readDataToEndOfFile()
tool.waitUntilExit()
guard tool.terminationStatus == 0, let assets = try JSONSerialization.jsonObject(with: data) as? [Record]
else { fail("could not inspect Assets.car") }

// Each stack can list several appearances of the same group. Follow the matching one.
func digest(_ appearance: String, _ image: String) -> String {
    let records = assets.filter { $0["Appearance"] as? String == appearance }
    func layers(of type: String, named name: String) -> [Record]? {
        let entry = records.first { $0["AssetType"] as? String == type && $0["Name"] as? String == name }
        return entry?["Layers"] as? [Record]
    }
    guard let stack = layers(of: "IconImageStack", named: "OldPad"),
          let group = stack.first(where: {
              $0["AssetType"] as? String == "IconGroup" && $0["Appearance"] as? String == appearance
          }),
          let name = group["Name"] as? String,
          let images = layers(of: "IconGroup", named: name), images.count == 1,
          images[0]["AssetType"] as? String == "Image",
          images[0]["Name"] as? String == "OldPad_Assets/" + image,
          let digest = images[0]["SHA1Digest"] as? String, !digest.isEmpty
    else { fail("expected \(image) in the \(appearance) OldPad stack") }
    return digest
}

let lightIcon = digest("NSAppearanceNameAqua", "OldPadLight")
let darkIcon = digest("NSAppearanceNameDarkAqua", "OldPadDark")
guard lightIcon != darkIcon else { fail("light and dark layers are identical") }
print("OldPad default and dark icon stacks, settings artwork and fallback icon passed")
