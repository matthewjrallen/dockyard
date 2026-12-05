import AppKit
import DockyardCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class WorkspaceIcons {
    private struct Request {
        let project: Project
        let ddev: DDEV?
        let force: Bool
    }

    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private let store: ProjectIconStore
    @ObservationIgnored private var thumbnails: [String: Data] = [:]
    @ObservationIgnored private var pending: [String: Request] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var revisions: [String: Int] = [:]
    @ObservationIgnored private var processing = false

    init(directory: URL) { store = ProjectIconStore(directory: directory) }

    func request(_ projects: [Project], ddev: DDEV?, force: Bool = false) {
        for project in projects {
            if pending[project.id] == nil { order.append(project.id) }
            pending[project.id] = Request(project: project, ddev: ddev, force: force || pending[project.id]?.force == true)
        }
        guard !processing, !order.isEmpty else { return }
        processing = true
        Task(priority: .utility) { await process() }
    }

    private func process() async {
        for id in order where images[id] == nil {
            guard let request = pending[id] else { continue }
            let revision = revisions[id]
            let data = await store.cached(request.project)
            if revision == revisions[id] { assign(data, to: id) }
        }
        while let id = order.first {
            order.removeFirst()
            guard let request = pending.removeValue(forKey: id) else { continue }
            let revision = revisions[id]
            let data = await store.refresh(request.project, ddev: request.ddev, force: request.force)
            if revision == revisions[id] { assign(data, to: id) }
        }
        processing = false
    }

    func choose(_ project: Project) async throws {
        let panel = NSOpenPanel()
        panel.title = "Choose Project Icon"
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.directoryURL = project.root
        guard await panel.begin() == .OK, let url = panel.url else { return }
        let data = try await store.choose(url, for: project)
        revisions[project.id, default: 0] += 1
        assign(data, to: project.id)
    }

    func reset(_ project: Project, ddev: DDEV?) async throws {
        try await store.reset(project)
        revisions[project.id, default: 0] += 1
        assign(await store.cached(project), to: project.id)
        request([project], ddev: ddev, force: true)
    }

    private func assign(_ data: Data?, to id: String) {
        guard thumbnails[id] != data else { return }
        thumbnails[id] = data
        images[id] = data.flatMap { NSImage(data: $0) }
    }
}

struct ProjectMark: View {
    let image: NSImage?
    let size: CGFloat
    @Environment(\.dockyardPalette) private var palette

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: size * 0.49, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.selected)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.22))
        .accessibilityHidden(true)
    }
}
