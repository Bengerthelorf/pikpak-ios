import Foundation

struct TransferJob: Identifiable, Sendable, Equatable {
    enum Direction: String, Sendable { case upload, download }
    var id = UUID()
    let direction: Direction
    var item: CloudItem
    var folderPath: [String] = []
    var created = Date()
    var stage: TransferStage = .queued
    var bytes: Int64 = 0
    var total: Int64 = 0
    var speed: Double = 0
    var message: String?
    var fraction: Double { stage == .complete ? 1 : (total > 0 ? min(1, Double(max(0, bytes)) / Double(total)) : 0) }

    #if !arch(wasm32)
    func stageURL(_ files: LocalFiles) -> URL {
        files.staging.appendingPathComponent(id.uuidString).appendingPathExtension(direction == .upload ? "source" : "part")
    }
    func offlineURL(_ files: LocalFiles) throws -> URL {
        var base = files.offline.appendingPathComponent(id.uuidString, isDirectory: true)
        for name in folderPath { base = base.appendingPathComponent(try name.fileName(), isDirectory: true) }
        return base.appendingPathComponent(try item.name.fileName(), isDirectory: false)
    }
    #endif
}

#if !arch(wasm32)
extension TransferJob: Codable {}
extension TransferJob.Direction: Codable {}
#endif
