// 在 macOS 上生成 App 图标（1024×1024 PNG，无透明通道）。
// 用法：swift Tools/make-icon.swift <输出路径>
// 仓库里如果没有提交图标 PNG，云编译 workflow 会自动运行这个脚本补上。
import AppKit
import Foundation

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "MuseShell/Assets.xcassets/AppIcon.appiconset/Icon-1024.png"

let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()

// 深色渐变背景
let gradient = NSGradient(colors: [
    NSColor(red: 0.09, green: 0.10, blue: 0.15, alpha: 1),
    NSColor(red: 0.21, green: 0.17, blue: 0.36, alpha: 1),
])!
gradient.draw(in: NSRect(origin: .zero, size: size), angle: -90)

// 四角星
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

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fputs("图标生成失败\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outputPath))
print("图标已生成：\(outputPath)")
