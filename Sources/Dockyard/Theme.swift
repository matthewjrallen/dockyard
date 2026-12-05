import AppKit
import DockyardCore
import SwiftUI

struct DockyardPalette {
    let theme: DockyardTheme
    let contrast: Bool
    let opaque: Bool
    let accent: Color
    let accentSecondary: Color
    let window: Color
    let gradientStart: Color
    let gradientEnd: Color
    let sidebar: Color
    let elevated: Color
    let selected: Color
    let selectionBorder: Color
    let separator: Color
    let hover: Color
    let focus: Color
    let primaryText: Color
    let secondaryText: Color
    let tertiaryText: Color

    static let running = semantic(light: 0x176D3B, dark: 0x66DC8D)
    static let stopped = semantic(light: 0x626975, dark: 0xAEB4BF)
    static let warning = semantic(light: 0x8B4D08, dark: 0xFFBE68)
    static let error = semantic(light: 0xA4262C, dark: 0xFF8B87)
    static let success = running

    private static func semantic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                           blue: Double(value & 255) / 255, alpha: 1)
        })
    }

    var native: Bool { theme == .system }

    private struct Colours {
        let accent: UInt32, highlight: UInt32, surface: UInt32, deep: UInt32, sidebar: UInt32, selection: UInt32
        init(_ accent: UInt32, _ highlight: UInt32, _ surface: UInt32, _ deep: UInt32, _ sidebar: UInt32, _ selection: UInt32) {
            self.accent = accent
            self.highlight = highlight
            self.surface = surface
            self.deep = deep
            self.sidebar = sidebar
            self.selection = selection
        }
    }

    init(_ theme: DockyardTheme = .system, dark: Bool = false, contrast: Bool = false, opaque: Bool = false) {
        self.theme = theme
        self.contrast = contrast
        self.opaque = opaque
        let colours: Colours? = switch (theme, dark) {
        case (.cinder, true):  Colours(0xF38D61, 0x281A16, 0x32221D, 0x100D0C, 0x211713, 0x41291F)
        case (.fern, true):    Colours(0x64DB98, 0x162D23, 0x20382C, 0x0B1511, 0x12251D, 0x234332)
        case (.tidal, true):   Colours(0x69BFF5, 0x192D40, 0x20384C, 0x0B121C, 0x142434, 0x254057)
        case (.amethyst, true): Colours(0xD4A0F7, 0x30203B, 0x382642, 0x100C17, 0x22182D, 0x412B50)
        case (.carbon, true):  Colours(0xBFC4CF, 0x27292F, 0x303238, 0x101114, 0x1F2126, 0x393C44)
        case (.cinder, false): Colours(0x9C3B19, 0xF3E5DE, 0xFBF5F1, 0xFBF9F7, 0xF3EAE5, 0xEDDBD0)
        case (.fern, false):   Colours(0x196741, 0xE4F0E8, 0xF1F8F3, 0xF8FBF9, 0xE8F1EB, 0xD6E9DC)
        case (.tidal, false):  Colours(0x17618E, 0xE3EEF6, 0xF1F7FC, 0xF8FAFC, 0xE8F0F6, 0xD8E8F4)
        case (.amethyst, false): Colours(0x753C9D, 0xECE3F3, 0xF7F1FA, 0xFBF9FC, 0xEEE8F4, 0xE6D9F0)
        case (.carbon, false): Colours(0x505A6B, 0xE9EBEF, 0xF4F5F7, 0xFAFAFB, 0xEDEFF2, 0xDEE2E8)
        case (.system, _): nil
        }
        accent = colours.map { Color(hex: $0.accent) } ?? .accentColor
        accentSecondary = accent.opacity(contrast ? 1 : 0.85)
        window = colours.map { Color(hex: $0.deep) } ?? Color(nsColor: .windowBackgroundColor)
        gradientStart = colours.map { Color(hex: $0.highlight) } ?? window
        gradientEnd = window
        sidebar = colours.map { Color(hex: $0.sidebar) } ?? Color(nsColor: .controlBackgroundColor)
        elevated = colours.map { Color(hex: $0.surface) } ?? Color(nsColor: .controlBackgroundColor)
        selected = colours.map { Color(hex: $0.selection) } ?? Color(nsColor: .selectedContentBackgroundColor)
        selectionBorder = accent.opacity(contrast ? 1 : 0.58)
        separator = colours == nil ? Color(nsColor: .separatorColor) : accent.opacity(contrast ? 0.58 : 0.20)
        hover = colours == nil ? .clear : elevated
        focus = contrast ? accent : accent.opacity(0.80)
        primaryText = colours == nil ? .primary : Color(hex: dark ? 0xF2EEF5 : 0x21242A)
        secondaryText = colours == nil ? .secondary : Color(hex: dark ? 0xC1BBC8 : 0x535964)
        tertiaryText = colours == nil ? Color(nsColor: .tertiaryLabelColor) : Color(hex: dark ? 0xA8A1AF : 0x636B75)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255,
                  green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
}

private struct DockyardPaletteKey: EnvironmentKey {
    static let defaultValue = DockyardPalette()
}

extension EnvironmentValues {
    var dockyardPalette: DockyardPalette {
        get { self[DockyardPaletteKey.self] }
        set { self[DockyardPaletteKey.self] = newValue }
    }
}

struct ThemedScene<Content: View>: View {
    let theme: DockyardTheme
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let palette = DockyardPalette(theme, dark: scheme == .dark, contrast: contrast == .increased, opaque: opaque)
        content
            .tint(palette.native ? nil : palette.accent)
            .environment(\.dockyardPalette, palette)
    }
}

struct ThemeBackground: View {
    let palette: DockyardPalette

    var body: some View {
        if palette.native || palette.opaque {
            palette.window
        } else {
            LinearGradient(colors: [palette.gradientStart, palette.gradientEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

struct ThemedNavigationRow<Content: View>: View {
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dockyardPalette) private var palette
    @State private var hovered = false

    var body: some View {
        if palette.native {
            content
        } else {
            Button(action: select) { styledRow }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var styledRow: some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            .padding(.horizontal, 5)
            .background {
                shape.fill(selected ? palette.selected : hovered ? palette.hover : .clear)
                if selected {
                    shape.strokeBorder(palette.selectionBorder, lineWidth: palette.contrast ? 2 : 1)
                        .shadow(color: palette.opaque ? .clear : palette.accent.opacity(0.18), radius: 3)
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

struct ThemedFormSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dockyardPalette) private var palette

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section {
            if palette.native { content }
            else { content.listRowBackground(palette.elevated) }
        } header: {
            Text(title).foregroundStyle(palette.native ? palette.primaryText : palette.accent)
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage("appearance") private var mode = AppearanceMode.system
    @AppStorage(DockyardTheme.key) private var theme = DockyardTheme.tidal
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dockyardPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Appearance mode").font(.headline).foregroundStyle(palette.accent)
                    Picker("Appearance mode", selection: $mode) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Appearance mode")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Colour theme").font(.headline).foregroundStyle(palette.accent)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), spacing: 13)], spacing: 13) {
                        ForEach(DockyardTheme.allCases) { choice in
                            Button { theme = choice } label: {
                                VStack(spacing: 7) {
                                    ThemePreview(palette: DockyardPalette(choice, dark: scheme == .dark,
                                                                          contrast: palette.contrast, opaque: palette.opaque))
                                        .frame(height: 77)
                                    Text(choice.rawValue).font(.callout.weight(theme == choice ? .semibold : .regular))
                                }.padding(7)
                                    .background(palette.elevated, in: .rect(cornerRadius: 10))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(theme == choice ? palette.focus : palette.separator,
                                                          lineWidth: theme == choice ? 2 : 1)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(choice.rawValue + " theme")
                            .accessibilityAddTraits(theme == choice ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(23)
        }
    }
}

private struct ThemePreview: View {
    let palette: DockyardPalette

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Circle().fill(palette.accent).frame(width: 8, height: 8)
                RoundedRectangle(cornerRadius: 2).fill(palette.selected)
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(palette.selectionBorder))
                    .frame(height: 10)
                Capsule().fill(palette.accentSecondary.opacity(0.55)).frame(width: 18, height: 3)
                Spacer(minLength: 0)
            }.padding(7).frame(width: 38)
                .background(palette.sidebar)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(palette.accent).frame(width: 29, height: 4)
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3).fill(palette.elevated)
                    RoundedRectangle(cornerRadius: 3).fill(palette.elevated)
                }.frame(height: 15)
                RoundedRectangle(cornerRadius: 3).fill(palette.elevated)
            }.padding(9)
        }
        .background { ThemeBackground(palette: palette) }
        .clipShape(.rect(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(palette.separator))
        .accessibilityHidden(true)
    }
}
