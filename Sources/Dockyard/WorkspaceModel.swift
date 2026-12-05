import AppKit
import DockyardCore
import SwiftUI

enum WorkspacePage: Hashable {
    case all, running, stopped, favourites, resources, activity, project(String)

    var title: String {
        switch self {
        case .all: "All Projects"
        case .running: "Running"
        case .stopped: "Stopped"
        case .favourites: "Favourites"
        case .resources: "Docker Resources"
        case .activity: "Activity Log"
        case .project: "Project"
        }
    }
    var icon: String {
        switch self {
        case .all: "square.stack.3d.up"
        case .running: "play.circle"
        case .stopped: "stop.circle"
        case .favourites: "star"
        case .resources: "gauge.with.dots.needle.50percent"
        case .activity: "clock.arrow.circlepath"
        case .project: "shippingbox"
        }
    }
}

enum DetailTab: String, CaseIterable, Identifiable {
    case overview = "Overview", database = "Database", wordpress = "WordPress", configuration = "Configuration", diagnostics = "Diagnostics", logs = "Logs"
    var id: Self { self }
}

struct Dependencies {
    var ddev: URL?
    var docker: URL?
    var version = ""
    var context = ""
    var engine = false
    var editor = false
    var reason = ""
    var ready: Bool { ddev != nil && docker != nil && engine }
}

struct Notice: Identifiable {
    var id = UUID()
    var title: String
    var detail: String = ""
    var file: URL?
}

enum WorkflowSheet: Identifiable {
    case databaseMigration(Project), export(Project), importDump(Project, URL?), backupAll, replace(Project), newProject, migration(Project, String)
    var id: String {
        switch self {
        case .databaseMigration(let project): "databaseMigration" + project.id
        case .export(let project): "export" + project.id
        case .importDump(let project, _): "import" + project.id
        case .backupAll: "backupAll"
        case .newProject: "newProject"
        case .migration(let project, _): "migration" + project.id
        case .replace(let project): "replace" + project.id
        }
    }
}

@MainActor @Observable final class WorkspaceModel {
    var projects: [Project] = []
    var selection: WorkspacePage? = .all {
        didSet {
            guard selection != oldValue else { return }
            if case .project(let previous) = oldValue, !discardEnvironmentDraft(previous) { selection = oldValue; return }
            if case .project(let id) = selection, UserDefaults.standard.object(forKey: "rememberSelection") as? Bool ?? true {
                UserDefaults.standard.set(id, forKey: "lastProject")
            }
            detailTab = .overview
        }
    }
    var detailTab = DetailTab.overview {
        didSet {
            if oldValue == .configuration, detailTab != oldValue, let project = selectedProject,
               !discardEnvironmentDraft(project.id) { detailTab = oldValue }
        }
    }
    var environmentDrafts: [String: EnvironmentDraft] = [:]
    var environmentReports: [String: DiagnosticReport] = [:]
    var cachedEnvironmentCapabilities: (version: String, executable: URL, value: CreationCapabilities)?
    var environmentRevision = 0
    var environmentMigrationTarget: String?
    var selectedRows = Set<String>()
    var favourites = Set<String>()
    var search = ""
    var typeFilter = ""
    var sheet: WorkflowSheet?
    var notice: Notice?
    var dependencies = Dependencies()
    var refreshing = false
    var hasLoaded = false
    var busy: [String: String] = [:]
    var openingWebsites = Set<String>()
    var statusOverrides: [String: ProjectStatus] = [:]
    var activity: [ActivityEntry] = []
    var backupRevision = 0
    private var selectedOnce = false
    private var enriched: [String: Project] = [:]
    let icons: WorkspaceIcons
    private let runner: any CommandRunning
    let coordinator = CriticalOperations.shared
    let log: ActivityLog

    init(runner: any CommandRunning = ProcessRunner()) {
        self.runner = runner
        let support = URL.applicationSupportDirectory.appending(path: "Dockyard", directoryHint: .isDirectory)
        icons = WorkspaceIcons(directory: support.appending(path: "Project Icons"))
        log = ActivityLog(location: support.appending(path: "Activity.json"))
    }

    var selectedProject: Project? {
        if case .project(let key) = selection { return projects.first { $0.id == key } }
        if selectedRows.count == 1 { return projects.first { selectedRows.contains($0.id) } }
        return nil
    }

    var cli: DDEV? {
        guard let ddev = dependencies.ddev, let docker else { return nil }
        return DDEV(executable: ddev, docker: docker, runner: runner)
    }

    var docker: Docker? {
        dependencies.docker.map { Docker(executable: $0, runner: runner) }
    }

    func show(_ error: any Error) {
        let localized = error as? LocalizedError
        notice = Notice(title: error.localizedDescription, detail: localized?.recoverySuggestion ?? "")
    }

    func detect() async {
        let settings = UserDefaults.standard
        var discovered = Dependencies()
        discovered.ddev = Executables.find("ddev", override: settings.string(forKey: "ddevExecutable") ?? "")
        discovered.docker = Executables.find("docker", override: settings.string(forKey: "dockerExecutable") ?? "")
        discovered.editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") != nil
        var local: LocalDockerEndpoint?
        if let executable = discovered.docker {
            let docker = Docker(executable: executable, runner: runner)
            do {
                let endpoint = try await docker.requireLocal()
                local = endpoint
                discovered.context = endpoint.context
                _ = try await docker.info(endpoint)
                discovered.engine = true
            } catch {
                discovered.reason = (error as? DockyardError)?.detail.isEmpty == false
                    ? (error as? DockyardError)?.detail ?? "" : error.localizedDescription
            }
        }
        if let executable = discovered.ddev {
            if let local, let docker = discovered.docker {
                let cli = DDEV(executable: executable, docker: Docker(executable: docker, runner: runner), runner: runner)
                if let result = try? await runner.structured(cli.command(["version", "-j"], endpoint: local, timeout: 7)) {
                    let raw = ProjectJSON.objects(result).last?["raw"] as? [String: Any] ?? [:]
                    discovered.version = ProjectJSON.text(raw["DDEV version"] ?? raw["ddev"] ?? raw["version"] ?? raw["DDEV"])
                }
            }
            // The single version flag does not need to contact Docker.
            if discovered.version.isEmpty, let result = try? await runner.structured(Command(executable, ["--version"], timeout: 5)) {
                discovered.version = result.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            }
        }
        dependencies = discovered
    }

    func refresh(redetect: Bool = false, report: Bool = false) async {
        guard !refreshing, !coordinator.active else { return }
        refreshing = true
        defer { refreshing = false; hasLoaded = true }
        if redetect || !dependencies.ready { await detect() }
        activity = await log.entries()
        guard let cli, dependencies.ready else { return }
        do {
            let old = enriched
            let result = try await cli.list()
            let metadata = await Task.detached(priority: .utility) {
                Dictionary(result.map { project in (project.id, ConfigDocument.summary(project)) }, uniquingKeysWith: { first, _ in first })
            }.value
            var updated: [Project] = []
            var ids = Set<String>()
            for var project in result where ids.insert(project.id).inserted {
                if let config = metadata[project.id] {
                    project.php = config.php
                    project.databaseType = config.databaseType
                    project.databaseVersion = config.databaseVersion
                    if project.documentRoot.isEmpty { project.documentRoot = config.documentRoot }
                }
                if let detail = old[project.id] { project.fillConfiguredVersions(from: detail) }
                updated.append(project)
            }
            projects = updated
            icons.request(updated, ddev: cli)
            favourites = Set(updated.filter { PreferenceStore.project($0.id).favourite }.map(\.id))
            if !selectedOnce {
                selectedOnce = true
                if UserDefaults.standard.object(forKey: "rememberSelection") as? Bool ?? true,
                   let id = UserDefaults.standard.string(forKey: "lastProject"), ids.contains(id) { selection = .project(id) }
            }
            selectedRows.formIntersection(ids)
        } catch {
            if projects.isEmpty || report { show(error) }
        }
    }

    func acceptCreated(_ project: Project) {
        enriched[project.id] = project
        projects.removeAll { $0.id == project.id }
        projects.append(project)
        icons.request([project], ddev: cli)
        if PreferenceStore.project(project.id).favourite { favourites.insert(project.id) }
        selection = .project(project.id)
    }

    func openFolder() async {
        guard let directory = await Desktop.pickDirectory(), let cli else { return }
        do {
            let endpoint = try await cli.docker.requireLocal()
            let project = try await cli.inspect(root: directory, endpoint: endpoint)
            guard project.root.path == directory.resolvingSymlinksInPath().path else { throw DockyardError("Choose the DDEV project root.") }
            if !projects.contains(where: { $0.id == project.id }) { projects.append(project) }
            selection = .project(project.id)
            icons.request([project], ddev: cli)
        } catch { show(error) }
    }

    func toggleFavourite(_ project: Project) {
        var preferences = PreferenceStore.project(project.id)
        preferences.favourite.toggle()
        PreferenceStore.set(preferences, project: project.id)
        if preferences.favourite { favourites.insert(project.id) } else { favourites.remove(project.id) }
    }

    func status(_ project: Project) -> ProjectStatus { statusOverrides[project.id] ?? project.status }

    func details(_ project: Project) async throws -> Project {
        guard let cli else { return project }
        let endpoint = try await cli.docker.requireLocal()
        let detail = try await cli.verify(project, endpoint: endpoint)
        enriched[project.id] = detail
        if let index = projects.firstIndex(where: { $0.id == project.id }) { projects[index] = detail }
        icons.request([detail], ddev: cli)
        return detail
    }

    func openInVSCode(_ project: Project) async {
        do { try await ProjectQuickActions.openInEditor(project, open: Desktop.visualStudioCode) }
        catch { show(error) }
    }

    func canOpenWebsite(_ project: Project) -> Bool {
        dependencies.ready && busy[project.id] == nil && !openingWebsites.contains(project.id)
            && [.running, .stopped, .unknown].contains(status(project))
    }

    func openWebsite(_ project: Project, useDefaultBrowser: Bool = true) async {
        guard let cli, canOpenWebsite(project), openingWebsites.insert(project.id).inserted else { return }
        defer { openingWebsites.remove(project.id) }
        do {
            try await ProjectQuickActions.openWebsite(project, confirmStart: {
                confirmEnvironment("Start " + $0.name + "?", detail: "Dockyard will open its website once DDEV has started.", button: "Start and Open")
            }, inspect: { try await details(project) }, start: {
                let token = try coordinator.acquire([project.id])
                busy[project.id] = "Start"
                statusOverrides[project.id] = .starting
                defer {
                    busy.removeValue(forKey: project.id)
                    statusOverrides.removeValue(forKey: project.id)
                    coordinator.release(token)
                }
                try await runLifecycle(.start, project: project, cli: cli, onlyIfStopped: true)
                let latest = try await details(project)
                await diagnoseAfterLifecycle(.start, project: latest)
                activity = await log.entries()
                backupRevision += 1
                return latest
            }, open: useDefaultBrowser ? Desktop.browseInDefaultBrowser : Desktop.browse)
        } catch {
            activity = await log.entries()
            show(error)
        }
    }

    func perform(_ action: Lifecycle, on targets: [Project]) async {
        guard let cli, !targets.isEmpty else { return }
        let name = action.rawValue.capitalized
        if action == .restart {
            let warnings = targets.compactMap { terminalWarning($0).isEmpty ? nil : $0.name }
            if UserDefaults.standard.object(forKey: "environmentRestartConfirmation") as? Bool != false || !warnings.isEmpty {
                let text = targets.map(\.name).joined(separator: ", ")
                let warning = warnings.isEmpty ? "" : "\n\nOpen terminal sessions may be interrupted for " + warnings.joined(separator: ", ") + "."
                guard confirmEnvironment("Restart selected projects?", detail: text + warning, button: "Restart") else { return }
            }
        }
        await withOperation(targets, name: name, status: action.progress) {
            var failures: [String] = []
            for project in targets {
                do { try await runLifecycle(action, project: project, cli: cli) }
                catch { failures.append(project.name + "  " + error.localizedDescription) }
                let latest = try? await details(project)
                await diagnoseAfterLifecycle(action, project: latest ?? project)
            }
            if !failures.isEmpty {
                throw DockyardError("Some project operations failed.", detail: failures.joined(separator: "\n") + "\nSee Activity Log for command output.")
            }
        }
    }

    private func runLifecycle(_ action: Lifecycle, project: Project, cli: DDEV, onlyIfStopped: Bool = false) async throws {
        let name = action.rawValue.capitalized
        let command = "ddev " + action.rawValue
        let since = Date()
        do {
            let endpoint = try await cli.docker.requireLocal()
            if onlyIfStopped, try await cli.verify(project, endpoint: endpoint).status != .stopped { return }
            let result = try await cli.perform(action, project: project, endpoint: endpoint)
            let output = [result.stdout, result.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            await log.record(project: project.name, operation: name, since: since, status: .succeeded, output: output, command: command)
        } catch {
            await log.record(project: project.name, operation: name, since: since, status: .failed,
                             output: [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion ?? ""].joined(separator: "\n"),
                             command: command)
            throw error
        }
    }

    private func diagnoseAfterLifecycle(_ action: Lifecycle, project: Project) async {
        if [.start, .restart].contains(action), UserDefaults.standard.bool(forKey: "environmentDiagnoseOnStart") {
            await diagnose(project, lightweight: true)
        }
    }

    func withOperation(_ targets: [Project], name: String, status: ProjectStatus? = nil, _ work: () async throws -> Void) async {
        let ids = Set(targets.map(\.id))
        do {
            let token = try coordinator.acquire(ids)
            for id in ids { busy[id] = name; statusOverrides[id] = status }
            defer {
                for id in ids { busy.removeValue(forKey: id); statusOverrides.removeValue(forKey: id) }
                coordinator.release(token)
            }
            do { try await work() } catch { show(error) }
            activity = await log.entries()
            backupRevision += 1
        } catch { show(error) }
    }

    func record<T>(_ project: Project, name: String, command: String, work: () async throws -> T) async throws -> T {
        let since = Date()
        do {
            let value = try await work()
            await log.record(project: project.name, operation: name, since: since, status: .succeeded, output: "", command: command)
            return value
        } catch {
            await log.record(project: project.name, operation: name, since: since,
                             status: error is CancellationError ? .cancelled : .failed,
                             output: [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion ?? ""].joined(separator: "\n"),
                             command: command)
            throw error
        }
    }

    func outputNotice(_ url: URL, size: Int64, detail: String = "") {
        let info = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        notice = Notice(title: "Database export complete", detail: [url.path, info, detail].filter { !$0.isEmpty }.joined(separator: "\n"), file: url)
    }
}

struct ConfigDocument: Identifiable, Sendable {
    let url: URL
    let yaml: String
    var id: URL { url }

    static func load(_ project: Project, onlySettings: Bool = false) throws -> [ConfigDocument] {
        let root = project.config.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
            .filter {
                let name = $0.lastPathComponent
                return $0.pathExtension == "yaml" && (name == "config.yaml" || name.hasPrefix("config.") || (!onlySettings && name.hasPrefix("docker-compose.")))
            }.sorted {
                if $0 == project.config { return true }
                if $1 == project.config { return false }
                return $0.lastPathComponent < $1.lastPathComponent
            }
        return try files.map { file in
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000 else {
                throw DockyardError("A configuration file is too large to display.", detail: file.lastPathComponent)
            }
            return ConfigDocument(url: file, yaml: try String(contentsOf: file, encoding: .utf8))
        }
    }

    static func summary(_ project: Project) -> (php: String, databaseType: String, databaseVersion: String, documentRoot: String) {
        let documents = (try? load(project, onlySettings: true)) ?? []
        var values: [String: String] = [:]
        for document in documents where document.url.lastPathComponent.hasPrefix("config.") {
            let name = document.url.lastPathComponent
            let bytes = Data(document.yaml.utf8)
            if [EnvironmentSnapshot.overrideName, EnvironmentMigration.filename].contains(name),
               bytes.starts(with: EnvironmentService.marker),
               let payload = try? JSONSerialization.jsonObject(with: Data(bytes.dropFirst(EnvironmentService.marker.count))) as? [String: Any] {
                if let php = payload["php_version"] as? String { values["php_version"] = php }
                if let docroot = payload["docroot"] as? String { values["docroot"] = docroot }
                if let database = payload["database"] as? [String: Any] {
                    values["type"] = ProjectJSON.text(database["type"])
                    values["version"] = ProjectJSON.text(database["version"])
                }
                continue
            }
            var database = false
            for line in document.yaml.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let key = String(parts[0])
                let value = parts[1].split(separator: "#", maxSplits: 1).first?.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'"))) ?? ""
                if line.first?.isWhitespace != true {
                    database = key == "database" && value.isEmpty
                    if ["php_version", "docroot"].contains(key) { values[key] = value }
                } else if database && ["type", "version"].contains(key) { values[key] = value }
            }
        }
        return (values["php_version"] ?? "", values["type"] ?? "", values["version"] ?? "", values["docroot"] ?? "")
    }
}
