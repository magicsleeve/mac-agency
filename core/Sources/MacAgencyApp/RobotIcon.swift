import AppKit
import MacAgencyCore
import SwiftUI

// MARK: - 로봇 아이콘 (앱 아이콘과 메뉴 막대 아이콘)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// 웃는 눈(∩)의 선 모양. 위쪽 반원
func eyePath(center: CGPoint, radius: CGFloat, width: CGFloat) -> CGPath {
    let arc = CGMutablePath()
    arc.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi, clockwise: false)
    return arc.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
}

/// 앱 아이콘: 배경 없이 흰 헬멧, 검은 화면, 빛나는 줄무늬 눈
func drawRobotIcon(_ ctx: CGContext, size s: CGFloat) {
    let space = CGColorSpaceCreateDeviceRGB()
    let center = CGPoint(x: s / 2, y: s / 2)

    // 배경 없이 로봇만, 아이콘 칸을 거의 채우도록 키운다 (그림은 0.57 폭 기준으로 그려져 있다)
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: 1.3, y: 1.3)  // 귀가 잘리지 않는 만큼
    ctx.translateBy(x: -center.x, y: -center.y + s * 0.02)

    // 헬멧: 귀(양옆) → 머리 → 화면
    let head = CGRect(x: s * 0.215, y: s * 0.25, width: s * 0.57, height: s * 0.46)
    let headPath = CGPath(roundedRect: head, cornerWidth: s * 0.17, cornerHeight: s * 0.17, transform: nil)
    let shell = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF), rgb(0xDDE3EA), rgb(0xA9B4C0)] as CFArray,
                           locations: [0, 0.6, 1])!
    for x in [head.minX - s * 0.045, head.maxX - s * 0.025] {
        let ear = CGRect(x: x, y: head.midY - s * 0.11, width: s * 0.07, height: s * 0.22)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: ear, cornerWidth: s * 0.03, cornerHeight: s * 0.03, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(shell, start: CGPoint(x: 0, y: ear.maxY), end: CGPoint(x: 0, y: ear.minY), options: [])
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0x000000, 0.55))
    ctx.addPath(headPath)
    ctx.setFillColor(rgb(0xE8EDF2))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(headPath)
    ctx.clip()
    ctx.drawLinearGradient(shell, start: CGPoint(x: 0, y: head.maxY), end: CGPoint(x: 0, y: head.minY), options: [])
    ctx.restoreGState()

    let visor = head.insetBy(dx: s * 0.05, dy: s * 0.055)
    let visorPath = CGPath(roundedRect: visor, cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil)
    ctx.saveGState()
    ctx.addPath(visorPath)
    ctx.clip()
    let glass = CGGradient(colorsSpace: space, colors: [rgb(0x26303C), rgb(0x0A0E13), rgb(0x020304)] as CFArray,
                           locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(glass, start: CGPoint(x: 0, y: visor.maxY), end: CGPoint(x: 0, y: visor.minY), options: [])
    // 화면 왼쪽 위 반사광
    ctx.setFillColor(rgb(0xFFFFFF, 0.07))
    ctx.fillEllipse(in: CGRect(x: visor.minX - s * 0.05, y: visor.midY, width: visor.width * 0.6, height: visor.height * 0.8))

    // 눈: 빛번짐 → 줄무늬 → 다시 빛번짐
    let eyeY = visor.midY - s * 0.025
    let eyes = [CGPoint(x: visor.midX - s * 0.105, y: eyeY), CGPoint(x: visor.midX + s * 0.105, y: eyeY)]
        .map { eyePath(center: $0, radius: s * 0.062, width: s * 0.04) }
    for eye in eyes {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: s * 0.045, color: rgb(0x3FD2FF, 1))
        ctx.addPath(eye)
        ctx.setFillColor(rgb(0x7FE6FF))
        ctx.fillPath()
        ctx.restoreGState()
        // 가로 줄무늬 (스캔라인)
        ctx.saveGState()
        ctx.addPath(eye)
        ctx.clip()
        ctx.setFillColor(rgb(0x0A0E13, 0.75))
        var y = eyeY - s * 0.02
        while y < eyeY + s * 0.08 {
            ctx.fill(CGRect(x: visor.minX, y: y, width: visor.width, height: s * 0.0045))
            y += s * 0.012
        }
        ctx.restoreGState()
    }
    ctx.restoreGState()
    ctx.restoreGState()  // 확대
}

/// 메뉴 막대 아이콘: 같은 로봇을 한 색(템플릿) 선으로. 얼굴(화면)은 채우지 않고 웃는 눈만 그린다
func robotTemplateImage(size: CGFloat = 22) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let u = size / 22
        ctx.setFillColor(.black)
        ctx.setStrokeColor(.black)
        // 귀
        for x in [0.6 * u, 19.2 * u] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: 7.6 * u, width: 2.2 * u, height: 6.4 * u),
                               cornerWidth: 1 * u, cornerHeight: 1 * u, transform: nil))
        }
        ctx.fillPath()
        // 머리 테두리 (안은 비운다)
        ctx.setLineWidth(1.8 * u)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 3.4 * u, y: 3.4 * u, width: 15.2 * u, height: 14.4 * u),
                           cornerWidth: 5 * u, cornerHeight: 5 * u, transform: nil))
        ctx.strokePath()
        // 웃는 눈
        for x in [8.2 * u, 13.8 * u] {
            ctx.addPath(eyePath(center: CGPoint(x: x, y: 9.4 * u), radius: 2.2 * u, width: 1.7 * u))
        }
        ctx.fillPath()
        return true
    }
    image.isTemplate = true  // 메뉴 막대의 밝은·어두운 모양에 맞춰 색이 바뀐다
    return image
}

let menuBarRobot = robotTemplateImage()

/// 메뉴 머리의 앱 아이콘 (앱 아이콘과 같은 그림)
let appIconImage: NSImage = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { _ in
    guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
    drawRobotIcon(ctx, size: 64)
    return true
}

/// --icon <폴더.iconset>: 앱 아이콘(로봇)을 iconset 크기별 PNG로 저장하고 끝낸다 (app/build.sh가 icns로 묶는다)
func makeIconIfRequested() {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: "--icon"), index + 1 < args.count else { return }
    let folder = URL(fileURLWithPath: args[index + 1])
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let size = base * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            drawRobotIcon(context.cgContext, size: CGFloat(size))
            context.flushGraphics()
            let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
    }
    // 메뉴 막대 아이콘 확인용
    if let tiff = robotTemplateImage(size: 88).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.deletingLastPathComponent().appendingPathComponent("menubar.png"))
    }
    exit(0)
}

/// --snapshot <png>: 메뉴 내용을 그림으로 저장하고 끝낸다 (화면 확인용). --settings: 설정 화면.
@MainActor
func snapshotIfRequested(_ store: Store) {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return }
    let path = args[index + 1]
    Task { @MainActor in
        await store.refresh()
        // 실제 창에 띄워 AppKit이 그린 그대로 저장한다 (ImageRenderer는 스크롤·버튼을 그리지 못한다)
        let host = NSHostingView(rootView: ContentView(showSettings: args.contains("--settings")).environmentObject(store)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))  // 화면 밖
        window.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        exit(0)
    }
}
