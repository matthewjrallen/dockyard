import AppKit
import Carbon
import DockyardCore
import SwiftUI

@MainActor final class CompanionShortcut {
    private var registered: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var registeredShortcut: CompanionPreferences.Shortcut?
    private var generation: UInt32 = 0
    private static let signature: OSType = 0x446F636B // Dock

    func set(_ shortcut: CompanionPreferences.Shortcut?) -> String? {
        if shortcut == registeredShortcut { return nil }
        if let shortcut, let menu = NSApp.mainMenu, conflicts(shortcut, in: menu) {
            return "This combination is already assigned to a Dockyard menu command."
        }
        if let registered { UnregisterEventHotKey(registered) }
        registered = nil
        registeredShortcut = nil
        guard let shortcut else { return nil }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var key = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard status == noErr, key.signature == CompanionShortcut.signature else { return OSStatus(eventNotHandledErr) }
                let identifier = key.id
                Task { @MainActor in CompanionController.shared.receiveShortcut(identifier) }
                return noErr
            }, 1, &type, nil, &handler)
            guard status == noErr else { return "macOS could not initialise global shortcuts." }
        }
        generation &+= 1
        let id = EventHotKeyID(signature: Self.signature, id: generation)
        let result = RegisterEventHotKey(shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(),
                                        OptionBits(kEventHotKeyExclusive), &registered)
        guard result == noErr else {
            return "macOS could not register this shortcut. Choose another combination if it’s already in use."
        }
        registeredShortcut = shortcut
        return nil
    }

    func accepts(_ id: UInt32) -> Bool { registered != nil && generation == id }

    private func conflicts(_ shortcut: CompanionPreferences.Shortcut, in menu: NSMenu) -> Bool {
        for item in menu.items {
            if let submenu = item.submenu, conflicts(shortcut, in: submenu) { return true }
            guard !item.keyEquivalent.isEmpty else { continue }
            let flags = item.keyEquivalentModifierMask
            let masks: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)]
            let modifiers = masks.filter { flags.contains($0.0) }.reduce(0) { $0 | $1.1 }
            let key = shortcut.label.drop(while: { "⌃⌥⇧⌘".contains($0) })
            if UInt32(modifiers) == shortcut.modifiers, key.caseInsensitiveCompare(item.keyEquivalent) == .orderedSame { return true }
        }
        return false
    }

    deinit {
        if let registered { UnregisterEventHotKey(registered) }
        if let handler { RemoveEventHandler(handler) }
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let label: String
    let recorded: (CompanionPreferences.Shortcut) -> Void

    func makeNSView(context: Context) -> RecordField {
        let field = RecordField(labelWithString: label)
        field.isSelectable = false
        field.isEditable = false
        field.isBordered = true
        field.isBezeled = true
        field.drawsBackground = true
        field.alignment = .center
        field.setAccessibilityLabel("Record global keyboard shortcut")
        field.setAccessibilityRole(.button)
        return field
    }

    func updateNSView(_ view: RecordField, context: Context) {
        view.label = label
        view.recorded = recorded
        if view.window?.firstResponder !== view { view.stringValue = label }
    }

    final class RecordField: NSTextField {
        var label = ""
        var recorded: ((CompanionPreferences.Shortcut) -> Void)?
        override var acceptsFirstResponder: Bool { true }

        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        override func accessibilityPerformPress() -> Bool { window?.makeFirstResponder(self) == true }
        override func becomeFirstResponder() -> Bool {
            stringValue = "Press shortcut…"
            return true
        }
        override func resignFirstResponder() -> Bool {
            stringValue = label
            return true
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
            return capture(event)
        }
        override func keyDown(with event: NSEvent) {
            if !capture(event) {
                if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
                else { window?.selectNextKeyView(self) }
            }
        }

        private func capture(_ event: NSEvent) -> Bool {
            if event.keyCode == kVK_Escape { window?.makeFirstResponder(nil); return true }
            if event.keyCode == kVK_Tab && event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            guard !flags.intersection([.control, .option, .command]).isEmpty,
                  let key = keyLabel(event) else {
                NSSound.beep()
                return true
            }
            let symbols: [(NSEvent.ModifierFlags, Int, String)] = [
                (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
            ]
            let pressed = symbols.filter { flags.contains($0.0) }
            let modifiers = pressed.reduce(0) { $0 | $1.1 }
            recorded?(.init(key: UInt32(event.keyCode), modifiers: UInt32(modifiers), label: pressed.map { $0.2 }.joined() + key))
            window?.makeFirstResponder(nil)
            return true
        }

        private func keyLabel(_ event: NSEvent) -> String? {
            let labels: [Int: String] = [kVK_Return: "↩", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Space: "Space",
                                         kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                         kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Tab: "⇥",
                                         kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
                                         kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
                                         kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
                                         kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
            if let label = labels[Int(event.keyCode)] { return label }
            guard let value = event.characters(byApplyingModifiers: [])?.uppercased(),
                  !value.isEmpty, value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return nil }
            return value
        }
    }
}
