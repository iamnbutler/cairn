// Original artwork. Render each size directly and simplify the grid for small icons.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let values = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: values + [alpha])!
}
func render(_ size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)
    func tile(_ rect: CGRect, _ radius: CGFloat, _ colors: [Int], shadow: CGFloat = 0) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        if shadow > 0 {
            ctx.setShadow(offset: CGSize(width: 0, height: -shadow/2), blur: shadow * scale,
                          color: color(0x00242d, 0.32))
        }
        ctx.addPath(path)
        ctx.setFillColor(color(colors.last!))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let gradient = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY),
                              end: CGPoint(x: rect.midX, y: rect.minY), options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }
    let small = size <= 32
    let shell = CGRect(x: 100, y: 100, width: 824, height: 824)
    tile(shell, 188, [0x60d5cd, 0x108d91, 0x005366], shadow: 24)
    tile(shell.insetBy(dx: 6, dy: 6), 182, [0x25b9ae, 0x007680, 0x004b5c])
    let card = CGRect(x: 214, y: 234, width: 596, height: 556)
    tile(card.offsetBy(dx: 0, dy: -16), 68, [0xb3e5e3, 0x80c5c9], shadow: 36)
    tile(card, 68, [0xffffff, 0xe0f6f7])
    ctx.setFillColor(color(0x78b6ba))
    let rule: CGFloat = small ? 36 : 14
    for x: CGFloat in [412, 612] {
        ctx.fill(CGRect(x: x-rule/2, y: card.minY, width: rule, height: card.height))
    }
    for y: CGFloat in (small ? [512] : [373, 512, 651]) {
        ctx.fill(CGRect(x: card.minX, y: y-rule/2, width: card.width, height: rule))
    }
    let selection = CGRect(x: 388, y: small ? 230 : 351, width: 248, height: small ? 300 : 183)
    tile(selection, 32, [0x146970, 0x004855], shadow: 14)
    tile(selection.insetBy(dx: small ? 32 : 20, dy: small ? 32 : 20), 16, [0x80f6d9, 0x2fd4bf])
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let name = "icon_\(size)x\(size)" + (factor == 1 ? "" : "@2x") + ".png"
        try render(size * factor).write(to: output.appendingPathComponent(name))
    }
}
