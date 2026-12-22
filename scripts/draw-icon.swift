import AppKit
import ImageIO
import UniformTypeIdentifiers

// The rounded tile, soft enamel gradients and transparent margins follow Lookout's icon treatment.
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                        bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ path: CGPath, _ hex: UInt32, alpha: CGFloat = 1) {
    context.setFillColor(color(hex, alpha: alpha))
    context.addPath(path)
    context.fillPath()
}

func gradient(_ path: CGPath, _ top: UInt32, _ bottom: UInt32) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let box = path.boundingBox
    let colors = [color(top), color(bottom)] as CFArray
    let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.maxY),
                               end: CGPoint(x: box.midX, y: box.minY), options: [])
    context.restoreGState()
}

func container(x: CGFloat, y: CGFloat, top: UInt32, bottom: UInt32, frame: UInt32, shade: UInt32) {
    let body = rounded(x, y, 510, 174, 32)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -17), blur: 22, color: color(0x041827, alpha: 0.6))
    fill(body, bottom)
    context.restoreGState()

    gradient(body, top, bottom)
    fill(rounded(x + 14, y + 13, 482, 148, 22), frame, alpha: 0.33)
    for index in 0..<5 {
        let offset = CGFloat(index) * 74 + 94
        fill(rounded(x + offset, y + 39, 25, 96, 10), shade, alpha: 0.42)
    }
    for offset in [32.0, 453.0] {
        fill(rounded(x + offset, y + 25, 25, 125, 7), frame, alpha: 0.88)
    }
}

let tile = rounded(94, 94, 836, 836, 187)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -14), blur: 22, color: color(0x03131f, alpha: 0.4))
fill(tile, 0x122936)
context.restoreGState()
gradient(tile, 0x295063, 0x102632)
context.setStrokeColor(color(0x92c5c5, alpha: 0.25))
context.setLineWidth(5)
context.addPath(rounded(98, 98, 828, 828, 183))
context.strokePath()

container(x: 237, y: 317, top: 0x94d9cd, bottom: 0x4d929a, frame: 0xc6ebe1, shade: 0x2f6975)
container(x: 277, y: 509, top: 0xffd997, bottom: 0xcd8f49, frame: 0xffeab7, shade: 0x9b5f36)

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, nil)
precondition(CGImageDestinationFinalize(destination))
