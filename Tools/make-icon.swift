// 生成 App 图标（1024×1024 PNG，无透明通道）。
// 用法：swift Tools/make-icon.swift <输出路径>
//
// 优先从 App Store 下载官方 Muse 图标（自用），下载失败时
// 回退到本地绘制的四角星图标。仓库里不提交图标二进制，
// 云编译和本地编译时运行本脚本生成。
import AppKit
import Foundation

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "MuseShell/Assets.xcassets/AppIcon.appiconset/Icon-1024.png"

/// 把图片渲染成精确 1024×1024 像素、无 alpha 通道的 PNG。
/// 直接用 NSImage 的 tiffRepresentation 会带 alpha 且像素尺寸
/// 受屏幕缩放影响，actool 处理后主屏幕图标可能不显示。
func renderPNG(from image: NSImage) -> Data? {
    let pixels = 1024
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 3,
        hasAlpha: false,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    bitmap.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(
        in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
        from: .zero,
        operation: .copy,
        fraction: 1
    )
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

/// 从 iTunes Lookup API 拿官方图标地址并下载。
func downloadOfficialIcon() -> NSImage? {
    guard let lookupURL = URL(string: "https://itunes.apple.com/lookup?id=6760173601&country=US"),
          let data = try? Data(contentsOf: lookupURL),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let results = json["results"] as? [[String: Any]],
          var artwork = results.first?["artworkUrl512"] as? String else {
        return nil
    }
    artwork = artwork.replacingOccurrences(of: "512x512bb", with: "1024x1024bb")
    guard let artworkURL = URL(string: artwork),
          let imageData = try? Data(contentsOf: artworkURL) else {
        return nil
    }
    return NSImage(data: imageData)
}

/// 回退方案：本地绘制深色渐变加四角星。
func drawnIcon() -> NSImage {
    let size = NSSize(width: 1024, height: 1024)
    let image = NSImage(size: size)
    image.lockFocus()
    let gradient = NSGradient(colors: [
        NSColor(red: 0.09, green: 0.10, blue: 0.15, alpha: 1),
        NSColor(red: 0.21, green: 0.17, blue: 0.36, alpha: 1),
    ])!
    gradient.draw(in: NSRect(origin: .zero, size: size), angle: -90)
    let cx: CGFloat = 512
    let cy: CGFloat = 512
    let r: CGFloat = 300
    let w: CGFloat = 78
    let spark = NSBezierPath()
    spark.move(to: NSPoint(x: cx, y: cy + r))
    spark.line(to: NSPoint(x: cx + w, y: cy + w))
    spark.line(to: NSPoint(x: cx + r, y: cy))
    spark.line(to: NSPoint(x: cx + w, y: cy - w))
    spark.line(to: NSPoint(x: cx, y: cy - r))
    spark.line(to: NSPoint(x: cx - w, y: cy - w))
    spark.line(to: NSPoint(x: cx - r, y: cy))
    spark.line(to: NSPoint(x: cx - w, y: cy + w))
    spark.close()
    NSColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1).setFill()
    spark.fill()
    image.unlockFocus()
    return image
}

let image = downloadOfficialIcon() ?? drawnIcon()
guard let png = renderPNG(from: image) else {
    fputs("图标生成失败\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outputPath))
print("图标已生成：\(outputPath)")
