import Foundation
import SwiftUI

struct SampleRequest: Identifiable {
    enum Action {
        case incoming(String, String)
        case share([CloudItem])
        case task(String?, String)
        case status(String)
        case space
        case versions(CloudItem)
    }

    let id = UUID()
    let action: Action
    init(_ action: Action) { self.action = action }
}

struct SampleSheet: View {
    @ObservedObject var model: Workspace
    let request: SampleRequest

    var body: some View {
        NavigationStack {
            Group {
                switch request.action {
                case .space: SpaceAnalysis(model: model)
                case .versions(let file): VersionEditor(model: model, file: file)
                case let .task(parent, text):
                    TaskComposer(model: model, parent: parent, initial: text)
                case let .status(id):
                    if let task = model.sampleCloud.tasks.first(where: { $0.id == id }) {
                        SampleTaskDetails(model: model, task: task)
                    }
                case let .incoming(id, code):
                    ReceiveShare(model: model, link: id, initialCode: code)
                case let .share(items):
                    ShareComposer(model: model, items: items)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { model.sampleRequest = nil }
                }
            }
        }
    }
}

struct CloudDestination: View {
    @ObservedObject var model: Workspace
    let title: String
    let choose: (CloudItem) -> Void

    var body: some View {
        if model.example {
            let items = model.index?.descendants(of: "").filter(\.folder) ?? []
            List([.root] + FileOrder.name.sorted(items, descending: false)) { destination in
                Button {
                    choose(destination)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(destination.name, systemImage: "folder")
                        if let parents = model.index?.path(destination), !parents.isEmpty {
                            Text(parents.map(\.name).joined(separator: " / ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            #if os(iOS)
            DriveChooser(model: model, filter: .folder(title), choose: choose)
            #endif
        }
    }
}

extension Workspace {
    func showVersions(_ item: CloudItem) {
        if example { sampleRequest = SampleRequest(.versions(item)); return }
        #if os(iOS)
        present(.versions(item))
        #endif
    }

    func showSpace() {
        if example { sampleRequest = SampleRequest(.space); return }
        #if os(iOS)
        present(.space)
        #endif
    }

    func openShare(_ link: String = "", code: String = "") {
        if example { sampleRequest = SampleRequest(.incoming(link, code)); return }
        #if os(iOS)
        present(.incoming(link))
        #endif
    }

    func createShare(_ files: [CloudItem]) {
        guard !files.isEmpty else { return }
        if example { sampleRequest = SampleRequest(.share(files)); return }
        #if os(iOS)
        present(.share(files))
        #endif
    }

    func newTask(parent: String? = nil, text: String = "") {
        if example { sampleRequest = SampleRequest(.task(parent, text)); return }
        #if os(iOS)
        present(.cloudTask(parent: parent, text: text))
        #endif
    }

    func scheduleSample(_ links: [String], name: String, parent: String?) throws {
        guard example else { throw PikError.demo }
        let destination = parent ?? (index?.snapshot.rows["incoming"]?.folder == true ? "incoming" : "")
        guard destination.isEmpty || index?.snapshot.rows[destination]?.folder == true else { throw PikError.stale }
        try sampleCloud.enqueue(links, name: name, parent: destination, existing: folders[destination] ?? [])
    }

    func saveSample(_ opened: OpenShare, selected: Set<String>, destination: CloudItem) throws {
        guard example else { throw PikError.demo }
        let items = try sampleCloud.copies(opened, selected: selected, parent: destination.id, existing: folders[destination.id] ?? [])
        for item in items { folders[item.parent, default: []].append(item) }
        if !destination.id.isEmpty { state.navigation.remember(destination, destination: true) }
        rebuildExample()
    }

    func advanceSampleCloud() async {
        guard example else { return }
        while sampleCloud.running && !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard !Task.isCancelled else { return }
            let ready = sampleCloud.advance()
            for var item in ready {
                if !item.parent.isEmpty && index?.snapshot.rows[item.parent] == nil { item.parent = "" }
                folders[item.parent, default: []].append(item)
            }
            if !ready.isEmpty { rebuildExample() }
        }
    }
}
