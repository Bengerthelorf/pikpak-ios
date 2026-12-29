import Foundation

enum LocalVideoPolicy {
    /// A local trial is deliberately limited to single-file movie formats.
    /// Playlists can refer to other files or fetch resources from the network.
    static func allows(name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "m4v"].contains(ext) && FileKind(name: name) == .video
    }
}
