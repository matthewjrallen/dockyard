import AppKit
import DockyardCore
import SwiftUI

enum DatabaseApplication: String, CaseIterable, Identifiable {
    case tableplus = "TablePlus", tablepro = "TablePro", sequelace = "Sequel Ace", dbeaver = "DBeaver", querious = "Querious"
    var id: Self { self }
    var command: String { rawValue.lowercased().replacingOccurrences(of: " ", with: "") }

    @MainActor var installed: Bool {
        let bundleIDs: [Self: String] = [.tableplus: "com.tinyapp.TablePlus", .sequelace: "com.sequel-ace.sequel-ace",
                                         .dbeaver: "org.jkiss.dbeaver.core.product", .querious: "com.araelium.querious"]
        if let id = bundleIDs[self], NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil { return true }
        return ["/Applications", "/Applications/Setapp", FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications").path]
            .contains { FileManager.default.fileExists(atPath: $0 + "/" + rawValue + ".app") }
    }
}

@MainActor extension WorkspaceModel {
    var environmentStorage: URL { URL.applicationSupportDirectory.appending(path: "Dockyard/Environment", directoryHint: .isDirectory) }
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
        do {
            guard let cli else { throw DockyardError("DDEV is not available.") }
            let endpoint = try await cli.docker.requireLocal()
            _ = try await Database(ddev: cli).verifyTarget(project, endpoint: endpoint)
            let output = try await EnvironmentService(cli).output(["describe", "-j"], for: project, on: endpoint)
            let raw = ProjectJSON.objects(output).last?["raw"] as? [String: Any]
            let connection = raw?["dbinfo"] as? [String: Any]
            let password = ProjectJSON.text(connection?["password"])
            guard !password.isEmpty else { throw DockyardError("DDEV did not report a local database password.") }
            Desktop.copy(password)
        } catch { show(error) }
    }

    func openDatabase(_ project: Project) async {
        guard let cli else { return }
        let selected = UserDefaults.standard.string(forKey: "environmentDatabaseApplication") ?? ""
        let applications = DatabaseApplication.allCases.filter(\.installed)
        guard let app = selected.isEmpty ? applications.first : applications.first(where: { $0.rawValue == selected }) else {
            show(DockyardError("The selected database application is unavailable.", detail: "Choose an installed client in Settings → Integrations."))
            return
        }
        await withOperation([project], name: "Open Database") {
            try await record(project, name: "Open Database", command: "ddev " + app.command) {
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
                guard verified.databaseConnection["published_port"] != nil else { throw DockyardError("The running database has no published port.") }
                let help = try await service.output(["--help"], for: project, on: endpoint)
                guard help.split(whereSeparator: \.isNewline).contains(where: { line in
                    line.split(whereSeparator: \.isWhitespace).first == Substring(app.command)
                }) else {
                    throw DockyardError("DDEV does not offer the \(app.rawValue) integration for this project.")
                }
                guard try await cli.verify(project, endpoint: endpoint).status == .running else {
                    throw DockyardError("The project stopped before the database client could open.")
                }
                _ = try await service.output([app.command], for: project, on: endpoint)
            }
            _ = try? await details(project)
        }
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

struct DatabaseApplicationSetting: View {
    @AppStorage("environmentDatabaseApplication") private var selected = ""
    var body: some View {
        Picker("Database application", selection: $selected) {
            Text("First available").tag("")
            ForEach(DatabaseApplication.allCases) { app in
                Text(app.installed ? app.rawValue : app.rawValue + " (unavailable)").tag(app.rawValue)
            }
        }
    }
}
