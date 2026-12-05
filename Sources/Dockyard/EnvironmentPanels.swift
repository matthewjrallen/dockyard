import DockyardCore
import SwiftUI

struct DiagnosticsPanel: View {
    let model: WorkspaceModel
    let project: Project
    @AppStorage("environmentDiagnosticFiles") private var files = false
    @AppStorage("environmentDiagnosticNetwork") private var network = false
    @State private var integrity = false
    @State private var running = false

    var body: some View {
        Form {
            Section("Project diagnostics") {
                Toggle("Inspect filesystem links, permissions and backups", isOn: $files)
                Toggle("Check hostname and local HTTP and HTTPS", isOn: $network)
                if project.isWordPress { Toggle("Verify WordPress core checksums", isOn: $integrity) }
                HStack {
                    Button("Run Diagnostics") {
                        Task {
                            running = true
                            await model.diagnose(project, files: files, network: network, integrity: integrity)
                            running = false
                            integrity = false
                        }
                    }.buttonStyle(.borderedProminent).disabled(running || model.busy[project.id] != nil)
                    if running { ProgressView().controlSize(.small) }
                    Button("Open Configuration") { model.detailTab = .configuration }
                    Button("View Container Logs") { model.detailTab = .logs }
                }
            }
            if let report = model.environmentReports[project.id] {
                Section("Last checked " + report.date.formatted(date: .abbreviated, time: .shortened)) {
                    Text(report.summary)
                }
                ForEach(DiagnosticCheck.Status.allCases, id: \.self) { status in
                    let checks = report.checks.filter { $0.status == status }
                    if !checks.isEmpty {
                        Section(status.rawValue) {
                            ForEach(checks) { item in
                                DisclosureGroup {
                                    Text(item.explanation)
                                    if !item.resolution.isEmpty { Text(item.resolution).foregroundStyle(.secondary) }
                                    if !item.details.isEmpty { Text(item.details).font(.caption.monospaced()).textSelection(.enabled) }
                                } label: {
                                    LabeledContent(item.name, value: item.value)
                                }
                            }
                        }
                    }
                }
            }
        }.formStyle(.grouped)
    }
}

struct DatabaseMigrationView: View {
    @Environment(\.dismiss) private var dismiss
    let model: WorkspaceModel
    let project: Project
    @State private var snapshot: EnvironmentSnapshot?
    @State private var capabilities: CreationCapabilities?
    @State private var target = ""
    @State private var prepared: MigrationPreparation?
    @State private var confirmation = ""
    @State private var failure: String?
    @State private var progress = ""
    @State private var checking = false

    private var targets: [String] {
        guard let snapshot, let capabilities else { return [] }
        return EnvironmentMigration.targets(from: snapshot.database, supported: capabilities.databases)
    }
    private var busy: Bool { model.busy[project.id] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Database Migration").font(.title2.weight(.semibold))
            Text(project.name).font(.headline)
            if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            Form {
                LabeledContent("Current database", value: snapshot?.database ?? project.databaseLabel)
                if !targets.isEmpty {
                    Picker("Target database", selection: $target) {
                        Text("Choose a supported upgrade").tag("")
                        ForEach(targets, id: \.self) { Text($0).tag($0) }
                    }.disabled(busy)
                } else if !checking {
                    Text("Dockyard supports selected same-engine upgrades for standard MySQL and MariaDB projects. Other targets, including PostgreSQL and cross-engine conversions, require a manual migration.")
                }
                if project.status != .running { Text("Start the project to inspect the database and prepare its backup.") }
                if let prepared {
                    LabeledContent("Volume to replace", value: prepared.volume)
                    LabeledContent("Database", value: prepared.databases.joined(separator: ", "))
                    LabeledContent("Estimated database size", value: ByteCountFormatter.string(fromByteCount: prepared.bytes, countStyle: .file))
                    LabeledContent("Minimum estimated free space", value: ByteCountFormatter.string(fromByteCount: prepared.bytes * 3 + 256_000_000, countStyle: .file))
                    Text("Stop external writers first. Dockyard backs up the database and configuration, replaces only the named volume, then restores the export and checks table row counts.").fixedSize(horizontal: false, vertical: true)
                    Text("Replacing \(prepared.volume) cannot be undone. Keep the verified backup for recovery." + model.terminalWarning(project))
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    TextField("Type \(project.name) to confirm", text: $confirmation).disabled(busy)
                }
            }.formStyle(.grouped)
            if checking || busy { HStack { ProgressView().controlSize(.small); Text(progress.isEmpty ? "Inspecting local database…" : progress) } }
            HStack {
                Button("Close", role: .cancel) { dismiss() }.disabled(busy)
                Spacer()
                if prepared == nil {
                    Button("Review Migration") { Task { await inspect() } }
                        .disabled(checking || busy || !targets.contains(target) || project.status != .running)
                } else {
                    Button("Back Up and Migrate", role: .destructive) { Task { await migrate() } }
                        .disabled(checking || busy || confirmation != project.name)
                }
            }
        }.padding(22).frame(width: 580, height: 550).interactiveDismissDisabled(busy)
        .onChange(of: target) { _, _ in prepared = nil; confirmation = "" }
        .task {
            checking = true
            defer { checking = false }
            do {
                let (service, caps) = try await model.environmentContext()
                snapshot = try await service.load(project, capabilities: caps)
                capabilities = caps
                let requested = model.environmentMigrationTarget
                model.environmentMigrationTarget = nil
                if let requested {
                    if targets.contains(requested) { target = requested }
                    else { failure = "The preset’s \(requested) database is unsupported for this project." }
                }
            } catch { setFailure(error) }
        }
    }

    private func inspect() async {
        guard let snapshot, let capabilities else { return }
        checking = true
        failure = nil
        defer { checking = false }
        do {
            let (service, _) = try await model.environmentContext()
            let endpoint = try await service.cli.docker.requireLocal()
            prepared = try await EnvironmentMigration(service).inspect(project, snapshot: snapshot, target: target, capabilities: capabilities, endpoint: endpoint)
        } catch { setFailure(error) }
    }

    private func migrate() async {
        guard let snapshot, let capabilities, let prepared, confirmation == project.name else { return }
        await model.withOperation([project], name: "Migrate database") {
            do {
                let (service, _) = try await model.environmentContext()
                let location = try await model.record(project, name: "Migrate database", command: "DDEV database backup, migration and verification") {
                    try await EnvironmentMigration(service).migrate(project, baseline: snapshot, prepared: prepared, capabilities: capabilities,
                                                                    storage: model.environmentStorage.appending(path: "Migrations")) { step in
                        await MainActor.run { progress = step }
                    }
                }
                _ = try? await model.details(project)
                model.environmentRevision += 1
                model.notice = Notice(title: "Database migration verified", detail: "The original configuration and verified SQL backup are retained.", file: location)
                dismiss()
            } catch { setFailure(error); self.prepared = nil; confirmation = "" }
        }
    }

    private func setFailure(_ error: any Error) {
        failure = [error.localizedDescription, (error as? DockyardError)?.detail ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
