import AppKit
import DockyardCore
import SwiftUI

struct EnvironmentEditor: View {
    let model: WorkspaceModel
    let project: Project
    @AppStorage("environmentShowLegacyPHP") private var legacy = false
    @AppStorage("environmentAdvanced") private var expandAdvanced = false
    @AppStorage("environmentApplyRestart") private var suggestRestart = false
    @AppStorage("environmentHistoryRetention") private var retention = 15
    @AppStorage("creationDefaultPreset") private var defaultPreset = ""
    @State private var baseline: EnvironmentSnapshot?
    @State private var capabilities: CreationCapabilities?
    @State private var loading = false
    @State private var error: String?
    @State private var raw = false
    @State private var reviewing = false
    @State private var showDiff = false
    @State private var restart = false
    @State private var warning: String?
    @State private var proposed: Data?
    @State private var history: [EnvironmentHistoryEntry] = []
    @State private var externalChange = false
    @State private var presetID = ""
    @State private var pickingPreset = false
    @State private var presetChoices = Set<String>()
    @State private var savingPreset = false
    @State private var presetName = ""
    @State private var presets = CreationPreferences.saved
    @State private var restoring = false

    private var draft: EnvironmentDraft { model.environmentDrafts[project.id] ?? EnvironmentDraft() }
    private var busy: Bool { loading || model.busy[project.id] != nil }
    private var selectedPreset: NamedCreationPreset? { presets.first { $0.id.uuidString == presetID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if !draft.isEmpty { Label("Unsaved changes", systemImage: "circle.fill").foregroundStyle(.orange) }
                Spacer()
                Button("View YAML…") { raw = true }
                Button("Reload") {
                    if model.discardEnvironmentDraft(project.id) { Task { await load() } }
                }.disabled(busy)
                Button("Discard Changes") { model.environmentDrafts[project.id] = nil; restoring = false }.disabled(busy || draft.isEmpty)
                Button("Review Changes…") { Task { await review() } }.buttonStyle(.borderedProminent)
                    .disabled(busy || draft.isEmpty || externalChange)
            }.padding(16)
            if externalChange { Label("Configuration changed on disk. Reload before applying.", systemImage: "exclamationmark.triangle").padding(.horizontal, 16) }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(.horizontal, 16) }
            if let baseline, let capabilities {
                Form {
                    Section("General") {
                        InfoField(label: "Project name", value: project.name)
                        InfoField(label: "Project root", value: project.root.path)
                        InfoField(label: "Configuration file", value: project.config.path)
                        InfoField(label: "Primary hostname", value: project.primaryURL?.host ?? "")
                        fields("General", snapshot: baseline, caps: capabilities)
                    }
                    Section("PHP") {
                        fields("PHP", snapshot: baseline, caps: capabilities)
                        customFiles(baseline, prefixes: ["php/"])
                    }
                    Section("Web Server") {
                        fields("Web server", snapshot: baseline, caps: capabilities)
                        customFiles(baseline, prefixes: ["nginx", "apache"])
                    }
                    Section("Database") {
                        InfoField(label: "Configured engine and version", value: baseline.database)
                        fields("Database", snapshot: baseline, caps: capabilities)
                        Button("Database Migration…") { model.sheet = .databaseMigration(project) }.disabled(busy)
                    }
                    Section("Node.js") { fields("Node.js", snapshot: baseline, caps: capabilities) }
                    DisclosureGroup("Advanced", isExpanded: $expandAdvanced) {
                        fields("Advanced", snapshot: baseline, caps: capabilities)
                        customFiles(baseline, prefixes: ["docker-compose."])
                        ForEach(baseline.files.keys.map(\.lastPathComponent).sorted(), id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                    Section("Environment presets") { presetControls(baseline) }
                    Section("Configuration history") { historyControls(baseline) }
                }.formStyle(.grouped)
            } else if !loading {
                ContentUnavailableView("Graphical configuration unavailable", systemImage: "slider.horizontal.3",
                                       description: Text("Use View YAML to inspect the original project configuration."))
            }
        }
        .task(id: model.environmentRevision) {
            if baseline == nil || draft.isEmpty { await load() }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let baseline, !busy else { continue }
                let changed = await Task.detached(priority: .utility) { EnvironmentService.filesChanged(baseline) }.value
                if changed {
                    if draft.isEmpty { await load() } else { externalChange = true }
                }
            }
        }
        .sheet(isPresented: $raw) {
            VStack {
                RawConfigurationPanel(model: model, project: project)
                Button("Done") { raw = false }.keyboardShortcut(.cancelAction).padding()
            }.frame(width: 740, height: 550)
        }
        .sheet(isPresented: $reviewing) { reviewSheet }
        .sheet(isPresented: $pickingPreset) { presetSheet }
        .alert("Save Environment Preset", isPresented: $savingPreset) {
            TextField("Name", text: $presetName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { savePreset() }.disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("Save the current configuration’s reusable settings.") }
    }

    @ViewBuilder private func fields(_ section: String, snapshot: EnvironmentSnapshot, caps: CreationCapabilities) -> some View {
        ForEach(EnvironmentField.all.filter { $0.section == section && caps.flags.contains($0.flag) }) { field in
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    control(field, snapshot: snapshot, caps: caps)
                        .disabled(busy || !snapshot.editable.contains(field.id) || draft.resets.contains(field.id))
                    if snapshot.managedValues[field.id] != nil {
                        Button {
                            var updated = draft
                            if updated.resets.contains(field.id) { updated.resets.remove(field.id) }
                            else { updated.reset(field.id) }
                            model.environmentDrafts[project.id] = updated
                        } label: { Image(systemName: "arrow.uturn.backward.circle") }
                            .buttonStyle(.borderless).help("Remove Dockyard’s override for " + field.label)
                    }
                }
                Text(origin(field, snapshot: snapshot)).font(.caption).foregroundStyle(.secondary)
            }.help(field.help.isEmpty ? field.label + " is applied when the project starts or restarts." : field.help)
        }
    }

    private func origin(_ field: EnvironmentField, snapshot: EnvironmentSnapshot) -> String {
        if draft.resets.contains(field.id) { return "Will inherit the next applicable value" }
        guard let sources = snapshot.sources[field.id], !sources.isEmpty else { return "DDEV default or derived value" }
        let description = sources.joined(separator: " → ")
        return snapshot.editable.contains(field.id) ? description : description + " · Controlled by a later override"
    }

    @ViewBuilder private func control(_ field: EnvironmentField, snapshot: EnvironmentSnapshot, caps: CreationCapabilities) -> some View {
        let value = Binding(get: { draft.edits[field.id] ?? snapshot.effective[field.id] ?? "" },
                            set: { new in
            var updated = draft
            updated.set(new, field: field.id, original: snapshot.effective[field.id] ?? "")
            model.environmentDrafts[project.id] = updated
        })
        switch field.kind {
        case .toggle:
            Toggle(field.label, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" }))
        case .choice:
            let active = snapshot.effective[field.id] ?? ""
            let values = field.choices(caps).filter { field.id != "php_version" || legacy || !olderPHP($0) || $0 == active }
            Picker(field.label, selection: value) {
                if !values.contains(active) { Text(active.isEmpty ? "DDEV default" : active).tag(active) }
                ForEach(values, id: \.self) { option in
                    Text(field.id == "php_version" && olderPHP(option) ? option + " (end of life)" :
                         field.id == "php_version" && option == caps.phpDefault ? option + " (DDEV default)" : option).tag(option)
                }
            }
        case .list:
            TextField(field.label, text: value, prompt: Text("One value per line"), axis: .vertical).lineLimit(2...6)
        case .text, .port:
            TextField(field.label, text: value)
        }
    }

    private func olderPHP(_ version: String) -> Bool {
        version.compare("8.2", options: .numeric) == .orderedAscending
    }

    private func customFiles(_ snapshot: EnvironmentSnapshot, prefixes: [String]) -> some View {
        ForEach(snapshot.customFiles.filter { file in prefixes.contains { file.hasPrefix($0) } }, id: \.self) {
            Text($0).font(.caption.monospaced()).textSelection(.enabled)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let (engine, caps) = try await model.environmentContext()
            baseline = try await engine.load(project, capabilities: caps)
            capabilities = caps
            error = nil
            externalChange = false
            let store = model.environmentHistory
            history = try await Task.detached(priority: .utility) { try store.entries(project) }.value
        } catch is CancellationError {
        } catch {
            self.error = [error.localizedDescription, (error as? DockyardError)?.detail ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    private func review() async {
        guard let baseline, let capabilities, !draft.isEmpty else { return }
        loading = true
        defer { loading = false }
        do {
            let (engine, _) = try await model.environmentContext()
            proposed = try engine.proposal(draft, baseline: baseline, project: project, capabilities: capabilities)
            let endpoint = try await engine.cli.docker.requireLocal()
            let current = try await engine.cli.verify(project, endpoint: endpoint)
            restart = suggestRestart && current.status == .running
            warning = nil
            if let php = draft.edits["php_version"] {
                warning = current.status == .running ? await engine.phpWarning(php, project: project, endpoint: endpoint) :
                    "The stopped project’s Composer and extension requirements could not be checked. Review them before starting."
            }
            showDiff = false
            reviewing = true
        } catch { model.show(error) }
    }

    private var reviewSheet: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(restoring ? "Review Configuration Restoration" : "Review Configuration Changes").font(.title2.weight(.semibold))
            Text("Changes affect only \(project.name). Running containers keep their current settings until restarted.")
            if let warning { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if draft.edits["type"] != nil { Label("DDEV may update CMS-managed files after a project type change.", systemImage: "exclamationmark.triangle") }
            if project.status == .running && restart, !model.terminalWarning(project).isEmpty {
                Text(model.terminalWarning(project).trimmingCharacters(in: .whitespacesAndNewlines)).foregroundStyle(.orange)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let baseline {
                        ForEach(EnvironmentField.all.filter { draft.edits[$0.id] != nil || draft.resets.contains($0.id) }) { change in
                            Text(change.label).font(.headline)
                            Text(changeText(change, baseline: baseline)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    DisclosureGroup("YAML changes", isExpanded: $showDiff) {
                        Text(yamlDiff).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 125)
            if project.status == .running { Toggle("Restart this project after applying", isOn: $restart) }
            HStack {
                Button("Cancel", role: .cancel) { reviewing = false }
                Spacer()
                Button(restart ? "Apply and Restart" : "Apply Changes") {
                    reviewing = false
                    Task { await apply(restart: restart) }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 590, height: 440)
    }

    private func changeText(_ field: EnvironmentField, baseline: EnvironmentSnapshot) -> String {
        if field.sensitive { return "Previous and proposed values hidden" }
        return "\(baseline.effective[field.id] ?? "") → \(draft.edits[field.id] ?? "Inherit configuration")"
    }

    private var yamlDiff: String {
        guard let baseline else { return "" }
        func redactedLines(_ data: Data?) -> [String] {
            guard let data,
                  var values = (try? JSONSerialization.jsonObject(with: Data(data.dropFirst(EnvironmentService.marker.count)))) as? [String: Any] else { return [] }
            if values["web_environment"] != nil { values["web_environment"] = ["[hidden]"] }
            guard let redacted = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return [] }
            return String(decoding: redacted, as: UTF8.self).components(separatedBy: "\n")
        }
        let previous = redactedLines(baseline.files[baseline.managed])
        let next = redactedLines(proposed)
        let removed = next.difference(from: previous).removals.map { change -> String in
            if case .remove(_, let line, _) = change { return "- " + line }
            return ""
        }
        let added = next.difference(from: previous).insertions.map { change -> String in
            if case .insert(_, let line, _) = change { return "+ " + line }
            return ""
        }
        return (Array(removed.reversed()) + added).joined(separator: "\n")
    }

    private func apply(restart requestedRestart: Bool) async {
        guard let baseline, let caps = capabilities else { return }
        let changesDraft = draft
        let name = restoring ? "Restore environment configuration" : changesDraft.edits["php_version"] == nil ? "Apply environment configuration" : "Change PHP version"
        let changes = EnvironmentField.all.filter { changesDraft.edits[$0.id] != nil || changesDraft.resets.contains($0.id) }
            .map { $0.label + "  " + changeText($0, baseline: baseline) }
        let store = model.environmentHistory
        let project = self.project
        let proposed = self.proposed
        await model.withOperation([project], name: name) {
            let (engine, _) = try await model.environmentContext()
            let endpoint = try await engine.cli.docker.requireLocal()
            let current = try await engine.cli.verify(project, endpoint: endpoint)
            let restart = requestedRestart && current.status == .running
            if restart, UserDefaults.standard.object(forKey: "environmentRestartConfirmation") as? Bool != false || !model.terminalWarning(project).isEmpty,
               !model.confirmEnvironment("Restart \(project.name)?", detail: "This restarts only the selected project." + model.terminalWarning(project), button: "Apply and Restart") { return }
            let retained = self.retention
            let entry = EnvironmentHistoryEntry(changes: changes, previous: baseline.files[baseline.managed], restart: false, result: "Prepared")
            try await Task.detached(priority: .utility) { try store.append(entry, project: project, retention: retained) }.value
            var restarted = false
            do {
                try await model.record(project, name: name, command: "Validate DDEV project configuration") {
                    self.baseline = try await engine.apply(proposed, draft: changesDraft, baseline: baseline, project: project, capabilities: caps, endpoint: endpoint)
                    model.environmentDrafts[project.id] = nil
                    if restart {
                        _ = try await engine.output(["restart"], for: project, on: endpoint, timeout: nil)
                        restarted = true
                        if let php = changesDraft.edits["php_version"] {
                            let runtime = try await engine.output(["exec", "php", "-r", "echo PHP_VERSION;"], for: project, on: endpoint)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            guard runtime.hasPrefix(php + ".") else {
                                throw DockyardError("Configuration saved, but running PHP could not be verified.", detail: "Expected PHP \(php). Check the runtime and logs.")
                            }
                        }
                    }
                }
                let finished = EnvironmentHistoryEntry(id: entry.id, date: entry.date, changes: changes, previous: entry.previous,
                                                       restart: restarted, result: restarted ? "Applied and restarted" : "Applied · next start")
                try await Task.detached(priority: .utility) { try store.append(finished, project: project, retention: retained) }.value
                model.notice = Notice(title: restarted ? "Configuration applied and project restarted" : "Configuration saved",
                                      detail: restarted ? "" : "Settings will take effect the next time this project starts or restarts.")
                _ = try? await model.details(project)
                if UserDefaults.standard.bool(forKey: "environmentDiagnoseOnApply") { await model.diagnose(project, lightweight: true) }
            } catch {
                let failed = EnvironmentHistoryEntry(id: entry.id, date: entry.date, changes: changes, previous: entry.previous,
                                                     restart: restarted, result: "Failed · see Activity Log")
                try? await Task.detached(priority: .utility) { try store.append(failed, project: project, retention: retained) }.value
                throw error
            }
        }
        restoring = false
        if draft.isEmpty { await load() }
        else if let latest = self.baseline { externalChange = EnvironmentService.filesChanged(latest) }
    }

    private func presetControls(_ snapshot: EnvironmentSnapshot) -> some View {
        HStack {
            Picker("Preset", selection: $presetID) {
                Text("Choose a preset").tag("")
                ForEach(presets) { Text($0.name).tag($0.id.uuidString) }
            }
            Button("Review Preset…") {
                presetChoices = Set(presetValues.keys)
                pickingPreset = true
            }.disabled(selectedPreset == nil || busy)
            Button("Save Current…") {
                presetName = project.name
                savingPreset = true
            }.disabled(busy)
        }.onAppear {
            if presetID.isEmpty, presets.contains(where: { $0.id.uuidString == defaultPreset }) { presetID = defaultPreset }
        }
    }

    private var presetValues: [String: String] {
        guard let options = selectedPreset?.options else { return [:] }
        let extras: Set<String> = ["composer_version", "xdebug_enabled", "performance_mode", "corepack_enable"]
        var result = (options.environment ?? [:]).filter { extras.contains($0.key) }
        for (key, value) in [("php_version", options.php), ("webserver_type", options.web), ("nodejs_version", options.node), ("database", options.database)]
        where !value.isEmpty { result[key] = value }
        return result
    }

    private var presetSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selectedPreset?.name ?? "Environment Preset").font(.title2.weight(.semibold))
            Text("Select settings to add to the configuration draft.")
            ForEach(EnvironmentField.all.filter { presetValues[$0.id] != nil }) { field in
                Toggle(field.label + "  " + (presetValues[field.id] ?? ""), isOn: Binding(get: { presetChoices.contains(field.id) }, set: { enabled in
                    if enabled { presetChoices.insert(field.id) } else { presetChoices.remove(field.id) }
                })).disabled(baseline?.editable.contains(field.id) != true)
            }
            if let wanted = presetValues["database"], wanted != baseline?.database {
                LabeledContent("Database", value: wanted)
                Button("Review Database Migration…") {
                    pickingPreset = false
                    model.environmentMigrationTarget = wanted
                    model.sheet = .databaseMigration(project)
                }
            }
            HStack {
                Button("Cancel", role: .cancel) { pickingPreset = false }
                Spacer()
                Button("Add to Draft") {
                    if let baseline {
                        var result = draft
                        for (key, value) in presetValues where presetChoices.contains(key) && baseline.editable.contains(key) {
                            result.set(value, field: key, original: baseline.effective[key] ?? "")
                        }
                        model.environmentDrafts[project.id] = result
                    }
                    pickingPreset = false
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 465)
    }

    private func savePreset() {
        guard let baseline else { return }
        var options = CreationPreset()
        options.kind = baseline.effective["type"] ?? project.type
        options.php = baseline.effective["php_version"] ?? ""
        options.web = baseline.effective["webserver_type"] ?? ""
        options.node = baseline.effective["nodejs_version"] ?? ""
        options.database = baseline.database
        options.environment = baseline.effective.filter { ["composer_version", "xdebug_enabled", "performance_mode", "corepack_enable"].contains($0.key) }
        let preset = NamedCreationPreset(name: presetName.trimmingCharacters(in: .whitespacesAndNewlines), options: options)
        presets = CreationPreferences.saved + [preset]
        CreationPreferences.saved = presets
        presetID = preset.id.uuidString
    }

    private func historyControls(_ snapshot: EnvironmentSnapshot) -> some View {
        Group {
            if history.isEmpty { Text("No Dockyard configuration changes recorded.").foregroundStyle(.secondary) }
            ForEach(history) { entry in
                DisclosureGroup {
                    ForEach(Array(entry.changes.enumerated()), id: \.offset) { _, change in Text(change).textSelection(.enabled) }
                    Button("Review Restore…") { restore(entry) }.disabled(busy || !draft.isEmpty)
                } label: { Text(entry.date.formatted(date: .abbreviated, time: .shortened) + " · " + entry.result) }
            }
        }
    }

    private func restore(_ entry: EnvironmentHistoryEntry) {
        guard let baseline else { return }
        do {
            let values = try EnvironmentService.managedSettings(entry.previous)
            var restoringDraft = EnvironmentDraft()
            for field in EnvironmentField.all {
                if let old = values[field.id], old != baseline.managedValues[field.id] {
                    restoringDraft.edits[field.id] = old
                } else if values[field.id] == nil, baseline.managedValues[field.id] != nil {
                    restoringDraft.reset(field.id)
                }
            }
            guard !restoringDraft.isEmpty else { return }
            restoring = true
            model.environmentDrafts[project.id] = restoringDraft
            Task { await review() }
        } catch { model.show(error) }
    }
}
