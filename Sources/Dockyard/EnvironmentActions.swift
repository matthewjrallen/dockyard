import AppKit
import DockyardCore
import SwiftUI

enum DatabaseApplication: String, CaseIterable, Identifiable {
    case tableplus = "TablePlus", tablepro = "TablePro", sequelace = "Sequel Ace", dbeaver = "DBeaver", querious = "Querious"
    var id: Self { self }
    var command: String { rawValue.lowercased().replacingOccurrences(of: " ", with: "") }
    var bundleIDs: [String] {
        switch self {
        case .tableplus: ["com.tinyapp.TablePlus"]
        case .tablepro: ["com.TablePro"]
        case .sequelace: ["com.sequel-ace.sequel-ace"]
        case .dbeaver: ["org.jkiss.dbeaver.core.product", "org.jkiss.dbeaver.core"]
        case .querious: ["com.araelium.querious"]
        }
    }

    func scheme(for engine: LocalDatabaseConnection.Engine) -> String? {
        switch (self, engine) {
        case (.tableplus, .postgresql), (.tablepro, .postgresql): "postgresql"
        case (.tableplus, .mysql), (.tablepro, .mysql), (.sequelace, .mysql), (.sequelace, .mariadb): "mysql"
        case (.tableplus, .mariadb), (.tablepro, .mariadb): "mariadb"
        default: nil
        }
    }
}

@MainActor extension WorkspaceModel {
    var environmentStorage: URL { DockyardStorage.applicationSupport.appending(path: "Environment", directoryHint: .isDirectory) }
    var environmentHistory: EnvironmentHistory { EnvironmentHistory(root: environmentStorage.appending(path: "History")) }

    func environmentContext() async throws -> (EnvironmentService, CreationCapabilities) {
        guard let cli else { throw DockyardError("DDEV and a local Docker engine are required.") }
        let service = EnvironmentService(cli)
        if let cachedEnvironmentCapabilities, cachedEnvironmentCapabilities.version == dependencies.version,
           cachedEnvironmentCapabilities.executable == cli.executable { return (service, cachedEnvironmentCapabilities.value) }
        let capabilities = try await CreationCapabilities.fetch(cli)
        cachedEnvironmentCapabilities = (dependencies.version, cli.executable, capabilities)
        return (service, capabilities)
    }

    func confirmEnvironment(_ title: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func discardEnvironmentDraft(_ id: String) -> Bool {
        guard environmentDrafts[id]?.isEmpty == false else { return true }
        guard confirmEnvironment("Discard the configuration draft?", detail: "Your edits have not been applied to the project.", button: "Discard Changes") else { return false }
        environmentDrafts.removeValue(forKey: id)
        return true
    }

    func terminalWarning(_ project: Project) -> String {
        TerminalSessions.shared.sessions.contains { $0.projectID == project.id }
            ? "\n\nThis project has open terminal sessions. Restarting containers can interrupt commands running in them." : ""
    }

    func diagnose(_ project: Project, lightweight: Bool = false, files: Bool? = nil, network: Bool? = nil, integrity: Bool = false) async {
        let since = Date()
        do {
            let (service, capabilities) = try await environmentContext()
            let report = await EnvironmentDiagnostics(service).run(project, version: dependencies.version, capabilities: capabilities,
                files: !lightweight && (files ?? UserDefaults.standard.bool(forKey: "environmentDiagnosticFiles")),
                network: !lightweight && (network ?? UserDefaults.standard.bool(forKey: "environmentDiagnosticNetwork")), integrity: integrity, lightweight: lightweight)
            environmentReports[project.id] = report
            await log.record(project: project.name, operation: "Run diagnostics", since: since, status: .succeeded,
                             output: report.summary, command: "Read-only project and runtime checks")
        } catch {
            let (checks, size) = EnvironmentDiagnostics.filesystem(project, inspectFiles: false)
            let report = DiagnosticReport(checks: checks + [.init("DDEV and Docker", .error, error.localizedDescription,
                                             value: dependencies.version, resolution: "Check Dockyard Settings and start the local Docker engine.")], diskUsage: size)
            environmentReports[project.id] = report
            await log.record(project: project.name, operation: "Run diagnostics", since: since, status: .failed,
                             output: report.summary, command: "Read-only project and runtime checks")
        }
        activity = await log.entries()
    }

    func changeXdebug(_ requested: Bool?, project: Project) async -> EnvironmentService.XdebugState? {
        guard let cli else { return nil }
        var result: EnvironmentService.XdebugState?
        await withOperation([project], name: "Set Xdebug") {
            let service = EnvironmentService(cli)
            let enabled: Bool
            if let requested { enabled = requested }
            else {
                let state = try await service.setXdebug(nil, project: project)
                guard state == .enabled || state == .disabled else { throw DockyardError("Xdebug state is unavailable for this project.") }
                enabled = state == .disabled
            }
            result = try await record(project, name: enabled ? "Enable Xdebug" : "Disable Xdebug", command: "ddev xdebug") {
                let state = try await service.setXdebug(enabled, project: project)
                guard state != .stopped else { throw DockyardError("Start the project before changing runtime Xdebug.") }
                return state
            }
        }
        return result
    }

    func copyDatabasePassword(_ project: Project) async {
        do { Desktop.copy(try await databasePassword(project)) }
        catch { show(error) }
    }

    fileprivate func databasePassword(_ project: Project, matching connection: LocalDatabaseConnection? = nil) async throws -> String {
        guard let cli else { throw DockyardError("DDEV is not available.") }
        let endpoint = try await cli.docker.requireLocal()
        let verified = try await Database(ddev: cli).verifyTarget(project, endpoint: endpoint)
        let output = try await EnvironmentService(cli).output(["describe", "-j"], for: project, on: endpoint)
        if let connection {
            let described = try ProjectJSON.describe(output)
            guard described.id == verified.id, described.name == verified.name, described.status == .running,
                  try LocalDatabaseConnection(project: described) == connection else {
                throw DockyardError("The database connection changed.", detail: "Reopen Connection Details to check its current port.")
            }
        }
        let raw = ProjectJSON.objects(output).last?["raw"] as? [String: Any]
        let fields = raw?["dbinfo"] as? [String: Any]
        let password = ProjectJSON.text(fields?["password"])
        guard !password.isEmpty else { throw DockyardError("DDEV did not report a local database password.") }
        return password
    }

    func openDatabase(_ project: Project, manual: Bool = false) async {
        guard let cli else { return }
        do {
            let (client, application) = try externalApplications.databaseApplication()
            let legacy = !manual && !externalApplications.usesDirectDatabaseLaunch
            await withOperation([project], name: "Open Database") {
                try await record(project, name: "Open Database", command: legacy ? "ddev " + client.command : "Open " + client.rawValue) {
                    let endpoint = try await cli.docker.requireLocal()
                    let service = EnvironmentService(cli)
                    let fresh = try await cli.verify(project, endpoint: endpoint)
                    if fresh.status != .running {
                        guard fresh.status == .stopped,
                              confirmEnvironment("Start \(project.name) and open its database?",
                                                 detail: "Dockyard will resolve the published port after start.", button: "Start Project") else { return }
                        _ = try await service.output(["start"], for: project, on: endpoint, timeout: nil)
                    }
                    let verified = try await Database(ddev: cli).verifyTarget(project, endpoint: endpoint)
                    if legacy {
                        guard verified.databaseConnection["published_port"] != nil else { throw DockyardError("The running database has no published port.") }
                        let help = try await service.output(["--help"], for: project, on: endpoint)
                        if help.split(whereSeparator: \.isNewline).contains(where: {
                            $0.split(whereSeparator: \.isWhitespace).first == Substring(client.command)
                        }) {
                            guard try await cli.verify(project, endpoint: endpoint).status == .running else {
                                throw DockyardError("The project stopped before the database client could open.")
                            }
                            do {
                                _ = try await service.output([client.command], for: project, on: endpoint)
                                return
                            } catch {
                                // The installed DDEV integration may not support this app or engine.
                            }
                        }
                    }
                    let connection = try LocalDatabaseConnection(project: verified)
                    if !manual, let scheme = client.scheme(for: connection.engine), application.acceptsScheme(scheme),
                       let url = connection.url(scheme: scheme) {
                        // Launch Services targets the selected bundle. The URL contains no password.
                        if (try? await Desktop.open(url, with: application.url)) != nil { return }
                    }
                    CompanionController.shared.openProject(id: project.id, tab: .database)
                    sheet = .databaseConnection(project, client, connection)
                }
                _ = try? await details(project)
            }
        } catch { show(error) }
    }
}

struct EnvironmentSettings: View {
    @AppStorage("environmentRestartConfirmation") private var confirm = true
    @AppStorage("environmentApplyRestart") private var restart = false
    @AppStorage("environmentHistoryRetention") private var retention = 15
    @AppStorage("environmentShowLegacyPHP") private var legacy = false
    @AppStorage("environmentAdvanced") private var advanced = false
    @AppStorage("environmentDiagnoseOnStart") private var onStart = false
    @AppStorage("environmentDiagnoseOnApply") private var onApply = false
    @AppStorage("environmentDiagnosticFiles") private var files = false
    @AppStorage("environmentDiagnosticNetwork") private var network = false
    @AppStorage("environmentVSCodeOffer") private var vscode = true
    @AppStorage("creationDefaultPreset") private var preset = ""

    var body: some View {
        Form {
            Section("Configuration") {
                Toggle("Confirm before restarting after configuration changes", isOn: $confirm)
                Toggle("Suggest restart when applying changes to a running project", isOn: $restart)
                Stepper("Keep \(retention) configuration history entries per project", value: $retention, in: 1...50)
                Toggle("Show legacy PHP versions", isOn: $legacy)
                Toggle("Expand advanced configuration", isOn: $advanced)
                Picker("Default project preset", selection: $preset) {
                    Text("None").tag("")
                    ForEach(CreationPreferences.saved) { Text($0.name).tag($0.id.uuidString) }
                }
                Toggle("Offer a VS Code Xdebug launch configuration", isOn: $vscode)
            }
            Section("Diagnostics") {
                Toggle("Run lightweight checks after startup", isOn: $onStart)
                Toggle("Run lightweight checks after configuration changes", isOn: $onApply)
                Toggle("Include filesystem scans in manual diagnostics", isOn: $files)
                Toggle("Include network checks in manual diagnostics", isOn: $network)
            }
        }.formStyle(.grouped)
    }
}


struct DatabaseConnectionSheet: View {
    let model: WorkspaceModel
    let project: Project
    let client: DatabaseApplication
    let connection: LocalDatabaseConnection
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        WorkflowLayout(title: "Connect to \(project.name)", project: client.rawValue) {
            Form {
                Section {
                    LabeledContent("Engine", value: connection.engine.title)
                    LabeledContent("Host", value: connection.host)
                    LabeledContent("Port", value: String(connection.port))
                    LabeledContent("Database", value: connection.database)
                    LabeledContent("Username", value: connection.username)
                }.textSelection(.enabled)
                Text("Create a connection in \(client.rawValue) with these values. Use Copy Password when the client prompts for it.")
                    .foregroundStyle(.secondary)
                Button(copied ? "Copy Password Again" : "Copy Password") {
                    Task {
                        do {
                            Desktop.copy(try await model.databasePassword(project, matching: connection))
                            copied = true
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped).frame(idealHeight: 335)
        } actions: {
            Button("Done", role: .cancel) { dismiss() }
            Button("Open \(client.rawValue)") {
                Task {
                    do {
                        model.externalApplications.refresh()
                        guard let application = model.externalApplications.installedDatabases[client] else {
                            throw DockyardError("\(client.rawValue) is unavailable. Choose a replacement in Settings → External Applications.")
                        }
                        _ = try await NSWorkspace.shared.openApplication(at: application.url, configuration: .init())
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}
