// Original silent playback fixture. This program is not an app target.
// Recreate the small H.264 asset on a Mac or Linux with make-lake.sh.
import Foundation

private typealias RGB = SIMD3<Float>
private let width = 1280
private let height = 720
private let water = 465
private let frames = 720
private func clamp(_ a: Float) -> Float { min(1, max(0, a)) }
private func mix(_ a: RGB, _ b: RGB, _ fraction: Float) -> RGB { a + (b - a) * clamp(fraction) }
private func ramp(_ a: Float) -> Float { let u = clamp(a); return u * u * (3 - 2 * u) }

/// Multiscale straight-line strata give the nearest silhouettes a craggy edge.
private func ridge(_ x: Float) -> Float {
    var result: Float = 0
    var distance: Float = 195
    var amplitude: Float = 82
    while distance > 1.5 {
        let q = x / distance
        let i = floor(q)
        let a = sin(i * 12.17 + 7) + cos(i * 28.953)
        let b = sin((i + 1) * 12.17 + 7) + cos((i + 1) * 28.953)
        result += (a + (b - a) * (q - i)) * amplitude * 0.5
        distance *= 0.52
        amplitude *= 0.53
    }
    return result
}

private struct Skyline {
    let colors: [RGB]
    let limits: [[Float]]

    init(_ t: Float) {
        colors = [
            mix(RGB(105, 96, 144), RGB(206, 129, 140), t),
            mix(RGB(71, 75, 119), RGB(145, 102, 133), t),
            mix(RGB(46, 60, 98), RGB(83, 81, 119), t),
            mix(RGB(19, 48, 79), RGB(35, 64, 92), t),
            mix(RGB(8, 25, 47), RGB(10, 40, 58), t)
        ]
        var layers = [[Float]]()
        for layer in 0..<colors.count {
            var line = [Float]()
            let n = Float(layer)
            for column in 0..<width {
                let x = Float(column)
                let drift = (t - 0.5) * (12 + n * n * 10)
                let edge = abs((x + drift - 715) / 670)
                let height = ridge(x + drift + n * 4087 + 390)
                let top = 309 + n * 50 + height * (0.74 + n / 16)
                line.append(top - edge * edge * (85 + n * n * 8))
            }
            layers.append(line)
        }
        limits = layers
    }
}

private func generate(_ frame: Int) -> Data {
    let t = Float(frame) / Float(frames)
    let light = ramp(t)
    let time = Float(frame) / 24
    let sunX = 854 - 155 * t
    let sunY = 348 - 196 * ramp(t)
    let hills = Skyline(t)
    let horizon = mix(RGB(248, 151, 151), RGB(255, 221, 174), light)
    let upper = mix(RGB(27, 43, 91), RGB(45, 144, 195), light)
    let middle = mix(RGB(118, 105, 155), RGB(215, 189, 187), light)
    let skyGlow = RGB(255, 176, 121)
    let white = RGB(255, 248, 218)
    let lake = mix(RGB(23, 52, 88), RGB(29, 109, 147), light)
    var pixels = Data(count: width * height * 3)
    pixels.withUnsafeMutableBytes { buffer in
        let bytes = buffer.bindMemory(to: UInt8.self)
        for y in 0..<height {
            let reflected = y >= water
            let h = Float(y) / Float(water)
            let top = mix(upper, middle, ramp(h * 1.47))
            let sky = mix(top, horizon, ramp((h - 0.24) * 1.52))
            let wave: Float = Float(y - water) / Float(height - water)
            let swell = sin(Float(y) * 9.79 + time * 1.4)
            let crest = sin(Float(y) * 11.912 + time * 0.67)
            let glint = 14 + wave * 55 + 16 * swell
            let waterColor = mix(hills.colors[2], lake, ramp(wave)) + RGB(repeating: 1.8 * crest)
            let reflectedY = Float(water) - 1.68 * Float(y - water) + (1 + 10 * wave) * swell
            let dy = Float(y) - sunY
            for x in 0..<width {
                let dx = Float(x) - sunX
                let r2 = dx * dx + dy * dy
                var color: RGB
                if reflected {
                    let offset = dx - 48 * (wave + 0.3) * crest
                    let w = offset / (89 + 215 * wave)
                    let gold = (0.89 - wave * 0.7) / (1 + w * w)
                    color = mix(waterColor, horizon, gold)
                    let speck = ramp((glint - abs(offset)) / 5) * clamp(0.7 + crest) * (1 - wave)
                    color = mix(color, white, speck * light)
                } else {
                    color = mix(sky, skyGlow, 0.87 / (1 + r2 / 26_500))
                    color = mix(color, white, ramp((3950 - r2) / 208))
                }
                for i in 0..<hills.colors.count {
                    let limit = hills.limits[i][x]
                    if reflected {
                        let reflection = ramp((reflectedY - limit) / 3)
                        color = mix(color, hills.colors[i], 0.78 * reflection)
                    } else {
                        color = mix(color, hills.colors[i], (Float(y) - limit + 0.6))
                    }
                }
                let base = 3 * (y * width + x)
                bytes[base] = UInt8(max(0, min(255, color.x)))
                bytes[base + 1] = UInt8(max(0, min(255, color.y)))
                bytes[base + 2] = UInt8(max(0, min(255, color.z)))
            }
        }
    }
    return pixels
}

let indexes = CommandLine.arguments.dropFirst().compactMap(Int.init)
for frame in (indexes.isEmpty ? Array(0..<frames) : indexes) {
    FileHandle.standardOutput.write(generate(frame))
}
