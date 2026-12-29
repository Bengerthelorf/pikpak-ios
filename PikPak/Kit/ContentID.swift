import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TransferStage: String, Sendable {
    case queued, preparing, hashing, uploading, downloading, verifying, finishing, paused, complete, failed
    var title: String {
        switch self {
        case .queued: L("等待中")
        case .preparing: L("准备中")
        case .hashing: L("正在计算文件哈希")
        case .uploading: L("上传中")
        case .downloading: L("下载中")
        case .verifying: L("校验中")
        case .finishing: L("正在确认")
        case .paused: L("已暂停")
        case .complete: L("已完成")
        case .failed: L("失败")
        }
    }
    var active: Bool { ![.complete, .paused, .failed, .queued].contains(self) }
}

typealias TransferProgress = @Sendable (TransferStage, Int64, Int64) -> Void

#if !arch(wasm32)
enum ContentID {
    static func blockSize(_ length: Int64) -> Int {
        switch length {
        case ...(128 * 1024 * 1024): 256 * 1024
        case ...(256 * 1024 * 1024): 512 * 1024
        case ...(512 * 1024 * 1024): 1024 * 1024
        default: 2 * 1024 * 1024
        }
    }

    static func length(_ file: URL) throws -> Int64 {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let bytes = values.fileSize else {
            throw PikError.unsafeFile
        }
        return Int64(bytes)
    }

    static func hash(_ file: URL, stage: TransferStage = .hashing, progress: TransferProgress = { _,_,_ in }) throws -> String {
        let length = try length(file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let count = blockSize(length)
        var digests = Data()
        var completed: Int64 = 0
        progress(stage, 0, length)
        while completed < length {
            try Task.checkCancellation()
            let expected = min(Int64(count), length - completed)
            guard let block = try handle.read(upToCount: Int(expected)), block.count == expected else { throw PikError.damaged }
            digests.append(Digest.sha1(block))
            completed += expected
            progress(stage, completed, length)
        }
        return Digest.sha1(digests).hex.uppercased()
    }
}
#endif

#if !arch(wasm32)
extension TransferStage: Codable {}
#endif
