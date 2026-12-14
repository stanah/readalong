import CoreGraphics
import Foundation
import ImageIO

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
var chunks = Data()
func wrap(_ type: String, _ value: Data) -> Data {
  var length = UInt32(8 + value.count).bigEndian
  var output = Data(type.utf8)
  withUnsafeBytes(of: &length) { output.append(contentsOf: $0) }
  output.append(value)
  return output
}
let tags = ["icp4", "ic11", "icp5", "ic12", "ic07", "ic13", "ic08", "ic14", "ic09", "ic10"]
var index = 0
let color = CGColorSpaceCreateDeviceRGB()
for size in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let n = size * scale
    let c = CGContext(
      data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: color,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(n) / 1000, y: CGFloat(n) / 1000)
    let path = CGPath(
      roundedRect: CGRect(x: 76, y: 76, width: 848, height: 848), cornerWidth: 192,
      cornerHeight: 192, transform: nil)
    c.addPath(path)
    c.clip()
    let colors = [
      CGColor(red: 0.28, green: 0.56, blue: 1, alpha: 1),
      CGColor(red: 0.09, green: 0.21, blue: 0.74, alpha: 1),
    ]
    c.drawLinearGradient(
      CGGradient(colorsSpace: color, colors: colors as CFArray, locations: nil)!,
      start: CGPoint(x: 150, y: 840), end: CGPoint(x: 860, y: 90),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.setLineCap(.round)
    c.setLineWidth(62)
    for (j, h) in [84, 224, 397, 266, 140].enumerated() {
      let x = CGFloat(252 + j * 124)
      let y = CGFloat(h) / 2
      c.setStrokeColor(CGColor(gray: 1, alpha: 1))
      c.move(to: CGPoint(x: x, y: 543 - y))
      c.addLine(to: CGPoint(x: x, y: 543 + y))
      c.strokePath()
    }
    c.setStrokeColor(CGColor(red: 0.53, green: 1, blue: 0.91, alpha: 1))
    c.setLineWidth(39)
    c.move(to: CGPoint(x: 226, y: 332))
    c.addQuadCurve(to: CGPoint(x: 499, y: 230), control: CGPoint(x: 396, y: 326))
    c.addQuadCurve(to: CGPoint(x: 774, y: 332), control: CGPoint(x: 598, y: 326))
    c.strokePath()
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    let dest = CGImageDestinationCreateWithURL(
      folder.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, c.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
    chunks.append(wrap(tags[index], try Data(contentsOf: folder.appendingPathComponent(name))))
    index += 1
  }
}
try wrap("icns", chunks).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
