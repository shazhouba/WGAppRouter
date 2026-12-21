#!/usr/bin/env swift
import Foundation
import AppKit

/// 使用 CoreGraphics 绘制现代 macOS 应用图标（WGAppRouter），并直接写入标准多分辨率 .icns
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("用法: generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}
let outputPath = args[1]

func renderIconPNG(pixelSize: Int) -> Data {
    let size = CGFloat(pixelSize)
    let scale = size / 1024.0

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.interpolationQuality = .high
    cg.scaleBy(x: scale, y: scale)

    let rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let insetRect = rect.insetBy(dx: 84, dy: 84)
    let bgPath = CGPath(roundedRect: insetRect, cornerWidth: 196, cornerHeight: 196, transform: nil)

    // 外阴影
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 34 * scale, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    cg.addPath(bgPath)
    cg.setFillColor(NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.28, alpha: 1.0).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // 深海蓝渐变背景
    cg.saveGState()
    cg.addPath(bgPath)
    cg.clip()
    let colors = [
        NSColor(calibratedRed: 0.09, green: 0.38, blue: 0.88, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.05, green: 0.16, blue: 0.39, alpha: 1.0).cgColor
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        gradient,
        start: CGPoint(x: insetRect.minX, y: insetRect.maxY),
        end: CGPoint(x: insetRect.maxX, y: insetRect.minY),
        options: []
    )

    // 顶部柔和光晕
    let glowColors = [
        NSColor(calibratedRed: 0.24, green: 0.82, blue: 0.96, alpha: 0.32).cgColor,
        NSColor(calibratedRed: 0.24, green: 0.82, blue: 0.96, alpha: 0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0.0, 1.0])!
    cg.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 340, y: 760),
        startRadius: 20,
        endCenter: CGPoint(x: 340, y: 760),
        endRadius: 460,
        options: []
    )
    cg.restoreGState()

    // 高光内描边
    cg.addPath(bgPath)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    cg.setLineWidth(6)
    cg.strokePath()

    // WireGuard 盾牌轮廓
    let shield = CGMutablePath()
    shield.move(to: CGPoint(x: 512, y: 790))
    shield.addCurve(to: CGPoint(x: 745, y: 695), control1: CGPoint(x: 610, y: 770), control2: CGPoint(x: 690, y: 730))
    shield.addLine(to: CGPoint(x: 745, y: 505))
    shield.addCurve(to: CGPoint(x: 512, y: 235), control1: CGPoint(x: 745, y: 360), control2: CGPoint(x: 620, y: 275))
    shield.addCurve(to: CGPoint(x: 279, y: 505), control1: CGPoint(x: 404, y: 275), control2: CGPoint(x: 279, y: 360))
    shield.addLine(to: CGPoint(x: 279, y: 695))
    shield.addCurve(to: CGPoint(x: 512, y: 790), control1: CGPoint(x: 334, y: 730), control2: CGPoint(x: 414, y: 770))
    shield.closeSubpath()

    cg.saveGState()
    cg.addPath(shield)
    cg.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    cg.fillPath()
    cg.addPath(shield)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    cg.setLineWidth(24)
    cg.setLineJoin(.round)
    cg.strokePath()
    cg.restoreGState()

    // 双向分流路由线条
    cg.setLineCap(.round)
    cg.setLineJoin(.round)

    cg.beginPath()
    cg.move(to: CGPoint(x: 512, y: 365))
    cg.addLine(to: CGPoint(x: 512, y: 505))
    cg.setStrokeColor(NSColor.white.cgColor)
    cg.setLineWidth(30)
    cg.strokePath()

    // 左分支：直连（翡翠绿）
    cg.beginPath()
    cg.move(to: CGPoint(x: 512, y: 505))
    cg.addCurve(to: CGPoint(x: 402, y: 635), control1: CGPoint(x: 472, y: 550), control2: CGPoint(x: 422, y: 585))
    cg.setStrokeColor(NSColor(calibratedRed: 0.35, green: 0.94, blue: 0.62, alpha: 1.0).cgColor)
    cg.setLineWidth(28)
    cg.strokePath()

    // 右分支：WireGuard（冰青色）
    cg.beginPath()
    cg.move(to: CGPoint(x: 512, y: 505))
    cg.addCurve(to: CGPoint(x: 622, y: 635), control1: CGPoint(x: 552, y: 550), control2: CGPoint(x: 602, y: 585))
    cg.setStrokeColor(NSColor(calibratedRed: 0.42, green: 0.87, blue: 1.0, alpha: 1.0).cgColor)
    cg.setLineWidth(28)
    cg.strokePath()

    func drawNode(center: CGPoint, radius: CGFloat, color: NSColor) {
        let r = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        cg.setFillColor(color.cgColor)
        cg.fillEllipse(in: r)
        cg.setStrokeColor(NSColor.white.cgColor)
        cg.setLineWidth(10)
        cg.strokeEllipse(in: r)
    }

    drawNode(center: CGPoint(x: 512, y: 365), radius: 28, color: .white)
    drawNode(center: CGPoint(x: 402, y: 635), radius: 34, color: NSColor(calibratedRed: 0.25, green: 0.86, blue: 0.54, alpha: 1.0))
    drawNode(center: CGPoint(x: 622, y: 635), radius: 34, color: NSColor(calibratedRed: 0.24, green: 0.78, blue: 1.0, alpha: 1.0))

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG 编码失败")
    }
    return pngData
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// 标准 macOS .icns 现代 PNG 块清单
let iconBlocks: [(fourCC: String, size: Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),   // 16@2x
    ("icp6", 64),
    ("ic12", 64),   // 32@2x
    ("ic07", 128),
    ("ic13", 256),  // 128@2x
    ("ic08", 256),
    ("ic14", 512),  // 256@2x
    ("ic09", 512),
    ("ic10", 1024)  // 512@2x
]

var pngCache: [Int: Data] = [:]
var body = Data()

for block in iconBlocks {
    let png = pngCache[block.size] ?? {
        let rendered = renderIconPNG(pixelSize: block.size)
        pngCache[block.size] = rendered
        return rendered
    }()
    body.append(block.fourCC.data(using: .ascii)!)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icnsData = Data()
icnsData.append("icns".data(using: .ascii)!)
appendUInt32BE(UInt32(8 + body.count), to: &icnsData)
icnsData.append(body)

try icnsData.write(to: URL(fileURLWithPath: outputPath))
print("已生成多分辨率 macOS 图标：\(outputPath) (\(icnsData.count) bytes)")
