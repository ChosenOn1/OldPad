// Draw the installation guide behind Finder's two draggable items.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let note = CommandLine.arguments[2]
let width = 736
// Finder counts its title bar and optional path bar in the saved bounds.
let contentHeight = note.isEmpty ? 248 : 448
let height = contentHeight + 60
let iconY = 85

func draw(_ scale: Int) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()

    // Use top-left coordinates to match Finder's icon locations.
    func paragraph(_ text: String, top: Int, size: CGFloat, weight: NSFont.Weight = .regular,
                   centered: Bool = false, maxLines: Int = 1, lineWidth: CGFloat = CGFloat(width - 88)) {
        let style = NSMutableParagraphStyle()
        style.alignment = centered ? .center : .left
        style.lineSpacing = 8
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(white: weight == .regular ? 0.14 : 0.04, alpha: 1),
            .paragraphStyle: style
        ])
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let bounds = label.boundingRect(with: NSSize(width: lineWidth, height: .greatestFiniteMagnitude),
                                        options: options)
        let textHeight = ceil(bounds.height)
        guard textHeight <= CGFloat(maxLines) * (size + 10),
              CGFloat(top) + textHeight <= CGFloat(contentHeight - 16) else {
            fputs("安装说明超出预留区域，请调整文案或排版。\n", stderr)
            exit(1)
        }
        let rect = NSRect(x: 44, y: CGFloat(height - top) - textHeight, width: lineWidth, height: textHeight)
        label.draw(with: rect, options: options)
    }

    paragraph("将 OldPad 拖入「应用程序」文件夹即可安装", top: 193, size: 16, centered: true)
    if !note.isEmpty {
        let paragraphs = note.components(separatedBy: "\n\n")
        guard paragraphs.count == 2 else {
            fputs("请用空行分隔简介和操作指引。\n", stderr)
            exit(1)
        }
        paragraph("首次打开", top: 255, size: 18, weight: .bold)
        paragraph(paragraphs[0], top: 289, size: 15)
        paragraph(paragraphs[1], top: 331, size: 15, weight: .bold, maxLines: 2, lineWidth: 480)
    }

    bitmap.size = NSSize(width: width, height: height)
    let name = scale == 1 ? "Install.png" : "Install@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}

try draw(1)
try draw(2)
let layout: [String: Any] = [
    "window_rect": [[130, 110], [width, height]],
    "icon_locations": ["OldPad.app": [200, iconY], "Applications": [width - 200, iconY]],
    "icon_size": 108, "text_size": 14
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: layout))
