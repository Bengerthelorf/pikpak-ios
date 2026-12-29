// A launched process can still be displaying the initial ProgressView.
// Check for visible content away from the status bar, spinner and home
// indicator. This is only a readiness check, not a UI assertion.
import CoreGraphics
import Foundation
import ImageIO

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let context = CGContext(data: nil, width: 128, height: 192, bitsPerComponent: 8,
                              bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let buffer = context.data else { exit(2) }

context.interpolationQuality = .high
context.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 192))
let pixels = buffer.assumingMemoryBound(to: UInt8.self)
var rowsWithContent = 0
for y in 20..<172 where abs(y - 96) > 10 {
    let row = UnsafeBufferPointer(start: pixels + y * 128 + 4, count: 120)
    if Int(row.max()!) - Int(row.min()!) > 48 { rowsWithContent += 1 }
}
exit(rowsWithContent >= 4 ? 0 : 1)
