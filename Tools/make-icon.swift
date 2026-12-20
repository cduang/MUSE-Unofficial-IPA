// 生成 App 图标（1024×1024 PNG，无透明通道）。
// 用法：swift Tools/make-icon.swift <输出路径>
//
// 设计：浅色底加官方 Muse 图标居中内嵌。官方图标本身是黑底，
// 直接满幅使用在主屏幕上看起来就是一块黑，所以内嵌在浅色
// 底上并留边距。下载失败时回退到本地绘制的渐变四角星。
// 仓库里不提交图标二进制，编译时运行本脚本生成。
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "MuseShell/Assets.xcassets/AppIcon.appiconset/Icon-1024.png"

let pixels = 1024

func makeContext() -> CGContext? {
    CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )
}

/// 写出全部 iPhone 图标尺寸。只给 1024 单图时 actool 在某些
/// 场景（最近任务/通知/设置）可能拿不到对应尺寸的图标，
/// 所以每个尺寸都生成真实 PNG。
func writeAllSizes(_ context: CGContext) -> Bool {
    guard let master = context.makeImage() else { return false }
    let directory = (outputPath as NSString).deletingLastPathComponent
    let sizes: [(Int, String)] = [
        (40, "Icon-20@2x.png"), (60, "Icon-20@3x.png"),
        (58, "Icon-29@2x.png"), (87, "Icon-29@3x.png"),
        (80, "Icon-40@2x.png"), (120, "Icon-40@3x.png"),
        (120, "Icon-60@2x.png"), (180, "Icon-60@3x.png"),
        (1024, "Icon-1024.png"),
    ]
    for (size, filename) in sizes {
        guard let scaled = CGContext(
            data: nil, width: size, height: size,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return false }
        scaled.interpolationQuality = .high
        scaled.draw(master, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let image = scaled.makeImage() else { return false }
        let path = directory.isEmpty ? filename : directory + "/" + filename
        let url = URL(fileURLWithPath: path) as CFURL
        guard let destination = CGImageDestinationCreateWithURL(
            url, UTType.png.identifier as CFString, 1, nil
        ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
    }
    return true
}

/// 从 iTunes Lookup API 拿官方图标并下载为 CGImage。
func downloadOfficialIcon() -> CGImage? {
    guard let lookupURL = URL(string: "https://itunes.apple.com/lookup?id=6760173601&country=US"),
          let data = try? Data(contentsOf: lookupURL),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let results = json["results"] as? [[String: Any]],
          var artwork = results.first?["artworkUrl512"] as? String else {
        return nil
    }
    artwork = artwork.replacingOccurrences(of: "512x512bb", with: "1024x1024bb")
    guard let artworkURL = URL(string: artwork),
          let imageData = try? Data(contentsOf: artworkURL),
          let source = CGImageSourceCreateWithData(imageData as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }
    return image
}

guard let context = makeContext() else {
    fputs("图标生成失败：无法创建画布\n", stderr)
    exit(1)
}

let fullRect = CGRect(x: 0, y: 0, width: pixels, height: pixels)

if let official = downloadOfficialIcon() {
    // 浅色底
    context.setFillColor(CGColor(red: 0.96, green: 0.95, blue: 0.98, alpha: 1))
    context.fill(fullRect)
    // 官方图标居中内嵌，圆角裁切，留 11% 边距
    let inset = CGFloat(pixels) * 0.11
    let iconRect = fullRect.insetBy(dx: inset, dy: inset)
    let radius = iconRect.width * 0.2237
    context.saveGState()
    context.addPath(CGPath(roundedRect: iconRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    context.interpolationQuality = .high
    context.draw(official, in: iconRect)
    context.restoreGState()
} else {
    // 回退：紫色渐变底加白色四角星
    let colors = [
        CGColor(red: 0.16, green: 0.13, blue: 0.38, alpha: 1),
        CGColor(red: 0.42, green: 0.30, blue: 0.92, alpha: 1),
    ] as CFArray
    if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]
    ) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: pixels),
            end: CGPoint(x: pixels, y: 0),
            options: []
        )
    }
    let cx = CGFloat(pixels) / 2
    let cy = CGFloat(pixels) / 2
    let r = CGFloat(pixels) * 0.30
    let w = r * 0.26
    let spark = CGMutablePath()
    spark.move(to: CGPoint(x: cx, y: cy + r))
    spark.addLine(to: CGPoint(x: cx + w, y: cy + w))
    spark.addLine(to: CGPoint(x: cx + r, y: cy))
    spark.addLine(to: CGPoint(x: cx + w, y: cy - w))
    spark.addLine(to: CGPoint(x: cx, y: cy - r))
    spark.addLine(to: CGPoint(x: cx - w, y: cy - w))
    spark.addLine(to: CGPoint(x: cx - r, y: cy))
    spark.addLine(to: CGPoint(x: cx - w, y: cy + w))
    spark.closeSubpath()
    context.addPath(spark)
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fillPath()
}

guard writeAllSizes(context) else {
    fputs("图标生成失败：无法写出 PNG\n", stderr)
    exit(1)
}
print("图标已生成：\(outputPath)")
