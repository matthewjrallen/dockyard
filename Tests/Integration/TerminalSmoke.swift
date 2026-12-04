import AppKit
import Foundation
import GhosttyTerminal
import SwiftUI

@main struct TerminalSmoke: App {
    @StateObject private var terminal: TerminalViewState
    private let directory: URL

    init() {
        directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DOCKYARD_TEST_TERMINAL_DIR"]!, isDirectory: true)
        let state = TerminalViewState()
        state.configuration = TerminalSurfaceOptions(
            backend: .exec, workingDirectory: directory.path,
            command: #"/bin/sh -c 'test -t 0 && test -t 1 || exit 1; pwd > pty-proof; stty size >> pty-proof; printf "\033[32mDockyard PTY ready\033[0m\n"; IFS= read -r entry; printf "%s\n" "$entry" >> pty-proof'"#,
            waitAfterCommand: true
        )
        _terminal = StateObject(wrappedValue: state)
    }

    var body: some Scene {
        Window("Dockyard Terminal Smoke Test", id: "smoke") {
            TerminalSurfaceView(context: terminal)
                .frame(minWidth: 540, minHeight: 280)
                .task { await verify() }
        }
    }

    @MainActor private func verify() async {
        let proof = directory.appending(path: "pty-proof")
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<100 {
            if let text = try? String(contentsOf: proof, encoding: .utf8),
               text.split(whereSeparator: \.isNewline).count == 2 {
                terminal.requestFocus()
                try? await Task.sleep(for: .milliseconds(200))
                _ = terminal.paste(text: "Dockyard interactive input")
                _ = terminal.sendKey(.enter)
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        for _ in 0..<60 {
            if let text = try? String(contentsOf: proof, encoding: .utf8), text.contains("Dockyard interactive input") {
                let rows = text.split(whereSeparator: \.isNewline)
                guard rows.count == 3 else { break }
                let dimensions = rows[1].split(separator: " ").compactMap { Int($0) }
                guard rows[0] == directory.path,
                      dimensions.count == 2, dimensions.allSatisfy({ $0 > 0 }) else { break }
                print("Ghostty started a PTY, used the project directory with spaces, set a nonzero size, and delivered interactive input.")
                exit(0)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let observed = (try? String(contentsOf: proof, encoding: .utf8)) ?? "No PTY output file"
        print("Dockyard terminal smoke test failed to verify the PTY. Observed \(observed.debugDescription)")
        exit(1)
    }
}
