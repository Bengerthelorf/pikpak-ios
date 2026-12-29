#if os(iOS)
import Foundation
import Metal
import CoreVideo
import QuartzCore

/// Keeps the CV texture wrapper and its underlying pixel buffer alive through
/// completion of any command buffer that samples the frame.
final class VideoFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let backing: CVMetalTexture
    let texture: MTLTexture
    let time: Double

    init?(_ buffer: CVPixelBuffer, cache: CVMetalTextureCache, time: Double) {
        guard time.isFinite, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        var token: CVMetalTexture?
        let result = CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &token)
        guard result == kCVReturnSuccess, let token, let texture = CVMetalTextureGetTexture(token) else { return nil }
        self.buffer = buffer
        backing = token
        self.texture = texture
        self.time = time
    }
    var size: VideoSize { VideoSize(width: texture.width, height: texture.height) }
}

/// Pipeline compilation and lookup-table I/O run off the main actor. All
/// subsequent calls are made serially by the host view's display link. The
/// queue orders accesses to the bounded pool of intermediate textures.
final class MetalGraph: @unchecked Sendable {
    let device: MTLDevice
    let cache: CVMetalTextureCache
    private let queue: MTLCommandQueue
    private var programs = [String: MTLComputePipelineState]()
    private var textures = [String: MTLTexture]()
    private var tables = [MTLTexture]()
    private let budget = DispatchSemaphore(value: 2)
    private var lastPlan: VideoPlan?
    private var motionStamp: Double?

    init(loadTables: Bool) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { throw PikError.unavailable }
        self.device = device
        self.queue = queue
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache
        else { throw PikError.unavailable }
        self.cache = cache
        for name in ["anime0", "anime1", "anime2", "anime3", "animeResidual", "cinemaFeatures",
                     "cinemaResidual", "applyResidual", "resizeVideo", "sharpenVideo", "motionMap",
                     "betweenFrames", "presentVideo"] {
            try Task.checkCancellation()
            guard let fn = library.makeFunction(name: name) else { throw PikError.unavailable }
            programs[name] = try device.makeComputePipelineState(function: fn)
        }
        if loadTables {
            tables = try [table(1, width: 289, height: 289), table(2, width: 1156, height: 867)]
        }
    }

    private func table(_ stage: Int, width: Int, height: Int) throws -> MTLTexture {
        let name = "mulut-stage-\(stage)"
        guard let url = Bundle.main.url(forResource: name, withExtension: "rgba") ??
                Bundle.main.url(forResource: name, withExtension: "rgba", subdirectory: "Models")
        else { throw PikError.unavailable }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == width * height * 4 else { throw PikError.damaged }
        let info = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                            width: width, height: height, mipmapped: false)
        info.storageMode = .shared
        info.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: info) else { throw PikError.unavailable }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw PikError.damaged }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: base, bytesPerRow: width * 4)
        }
        return texture
    }

    private func buffer(_ key: String, _ size: VideoSize, _ format: MTLPixelFormat = .rgba8Unorm) throws -> MTLTexture {
        if let existing = textures[key], existing.width == size.width, existing.height == size.height,
           existing.pixelFormat == format { return existing }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
            width: size.width, height: size.height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let result = device.makeTexture(descriptor: descriptor) else { throw PikError.unavailable }
        result.label = key
        textures[key] = result
        return result
    }

    private func encode(_ command: MTLCommandBuffer, _ name: String, _ inputs: [MTLTexture], _ output: MTLTexture,
                        value: Float? = nil) throws {
        guard let program = programs[name], let encoder = command.makeComputeCommandEncoder() else {
            throw PikError.unavailable
        }
        encoder.label = name
        encoder.setComputePipelineState(program)
        for (slot, texture) in (inputs + [output]).enumerated() { encoder.setTexture(texture, index: slot) }
        if let value {
            var data = SIMD4<Float>(value, 0, 0, 0)
            encoder.setBytes(&data, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }
        let width = max(1, min(program.threadExecutionWidth, 32))
        let height = max(1, min(8, program.maxTotalThreadsPerThreadgroup / width))
        let groups = MTLSize(width: (output.width + width - 1) / width, height: (output.height + height - 1) / height, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
    }

    /// Drop work under back pressure instead of blocking AVPlayer or building a queue of late frames.
    func draw(current: VideoFrame, previous: VideoFrame?, phase: Float, plan: VideoPlan, fill: Bool,
              layer: CAMetalLayer, completion: @escaping @Sendable (Bool, Double) -> Void) throws -> Bool {
        guard budget.wait(timeout: .now()) == .success else { return false }
        var submitted = false
        defer { if !submitted { budget.signal() } }
        guard let command = queue.makeCommandBuffer(), let drawable = layer.nextDrawable() else { return false }
        if lastPlan != plan {
            textures.removeAll()
            lastPlan = plan
            motionStamp = nil
        }
        var image = current.texture
        var estimated = false
        if let previous, previous.size == current.size, phase < 1 {
            if phase <= 0 {
                image = previous.texture
            } else {
                let size = VideoSize(width: (plan.source.width + 19) / 20, height: (plan.source.height + 19) / 20)
                let from = try buffer("forward", size, .rgba16Float)
                let to = try buffer("backward", size, .rgba16Float)
                if motionStamp != current.time {
                    try encode(command, "motionMap", [previous.texture, current.texture], from)
                    try encode(command, "motionMap", [current.texture, previous.texture], to)
                    estimated = true
                }
                image = try buffer("intermediate", plan.source)
                try encode(command, "betweenFrames", [previous.texture, current.texture, from, to], image, value: phase)
            }
        }
        let detail: MTLTexture?
        switch plan.filter {
        case .off: detail = nil
        case .natural, .automatic, .economy:
            guard tables.count == 2 else { throw PikError.unavailable }
            let first = try buffer("features", plan.analysis, .r8Unorm)
            let residual = try buffer("residual", plan.detail, .r16Float)
            try encode(command, "cinemaFeatures", [image, tables[0]], first)
            try encode(command, "cinemaResidual", [image, first, tables[1]], residual)
            detail = residual
        case .animation:
            let a = try buffer("cnn.a", plan.analysis, .rgba16Float)
            let b = try buffer("cnn.b", plan.analysis, .rgba16Float)
            let residual = try buffer("residual", plan.detail, .r16Float)
            try encode(command, "anime0", [image], a)
            try encode(command, "anime1", [a], b)
            try encode(command, "anime2", [b], a)
            try encode(command, "anime3", [a], b)
            try encode(command, "animeResidual", [b], residual)
            detail = residual
        }
        if let detail {
            let target = try buffer("enhanced", plan.output)
            try encode(command, "applyResidual", [image, detail], target, value: plan.strength)
            image = target
        } else if plan.source != plan.output {
            let target = try buffer("resized", plan.output)
            try encode(command, "resizeVideo", [image], target)
            image = target
        }
        if plan.sharpening > 0 {
            let target = try buffer("sharp", plan.output)
            try encode(command, "sharpenVideo", [image], target, value: plan.sharpening)
            image = target
        }
        try encode(command, "presentVideo", [image], drawable.texture, value: fill ? 1 : 0)
        command.present(drawable)
        command.addCompletedHandler { [budget] result in
            withExtendedLifetime((current, previous)) {}
            budget.signal()
            completion(result.status == .completed, max(0, result.gpuEndTime - result.gpuStartTime))
        }
        if estimated { motionStamp = current.time }
        submitted = true
        command.commit()
        return true
    }
}
#endif
