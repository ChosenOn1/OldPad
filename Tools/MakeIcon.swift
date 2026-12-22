// Build the legacy ICNS. Run Tools/MakeIcon.sh to refresh both icon formats.
import AppKit
import Accelerate

func render(_ source: CGImage, pixels: Int) throws -> CGImage {
    if pixels == source.width { return source }
    // Match OldPad's compact 14/16 and 28/32 pixel bounds for the 824px plate.
    let inset = pixels <= 32 ? 41 : 0
    let size = source.width - 2 * inset
    guard let cropped = source.cropping(to: CGRect(x: inset, y: inset, width: size, height: size)),
          let format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32,
              colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    var input = try vImage_Buffer(cgImage: cropped, format: format)
    defer { input.free() }
    var output = try vImage_Buffer(width: pixels, height: pixels, bitsPerPixel: 32)
    defer { output.free() }
    guard vImageScale_ARGB8888(&input, &output, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
        throw CocoaError(.fileWriteUnknown)
    }
    return try output.createCGImage(format: format)
}

// ic04 and ic05 use planar, non-premultiplied ARGB. For these small images
// only literal packets are needed. Each packet stores its byte count minus one.
func compactARGB(_ image: CGImage) throws -> Data {
    guard let bytes = image.dataProvider?.data, let base = CFDataGetBytePtr(bytes) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    defer { withExtendedLifetime(bytes) {} }
    var data = Data("ARGB".utf8)
    for channel in [3, 0, 1, 2] {
        for y in 0..<image.height {
            data.append(UInt8(image.width - 1))
            for x in 0..<image.width {
                let rgba = base + y * image.bytesPerRow + x * 4
                let alpha = Int(rgba[3])
                let color = (Int(rgba[channel]) * 255 + alpha / 2) / max(alpha, 1)
                data.append(channel == 3 ? rgba[3] : UInt8(clamping: color))
            }
        }
    }
    return data
}

// Each ICNS record starts with a four-byte type and its big-endian total length.
func chunk(_ type: String, _ contents: Data) -> Data {
    var length = UInt32(contents.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + contents
}

do {
    let resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Resources")
    let master = resources.appendingPathComponent("OldPad.icon/Assets/OldPadLight.png")
    guard let input = CGImageSourceCreateWithURL(master as CFURL, nil),
          let source = CGImageSourceCreateImageAtIndex(input, 0, nil),
          source.width == 1024, source.height == 1024,
          [.first, .last, .premultipliedFirst, .premultipliedLast].contains(source.alphaInfo) else {
        fputs("Expected a 1024 × 1024 PNG with alpha at \(master.path)\n", stderr)
        exit(1)
    }

    // Point size, standard resolution, Retina resolution.
    let slots = [(16, "ic04", "ic11"), (32, "ic05", "ic12"), (128, "ic07", "ic13"),
                 (256, "ic08", "ic14"), (512, "ic09", "ic10")]
    var payload = Data()
    for (points, standard, retina) in slots {
        for (pixels, type) in [(points, standard), (points * 2, retina)] {
            let result = try render(source, pixels: pixels)
            if type == "ic04" || type == "ic05" {
                payload.append(chunk(type, try compactARGB(result)))
                continue
            }
            let image = NSBitmapImageRep(cgImage: result)
            guard let png = image.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            payload.append(chunk(type, png))
        }
    }
    let icon = chunk("icns", payload)
    guard let check = CGImageSourceCreateWithData(icon as CFData, nil),
          CGImageSourceGetCount(check) == slots.count * 2 else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try icon.write(to: resources.appendingPathComponent("OldPad.icns"), options: .atomic)
} catch {
    fputs("Cannot create OldPad.icns: \(error.localizedDescription)\n", stderr)
    exit(1)
}
