import AppKit
import SwiftUI
import WebKit

/// The sections down the left of the Settings dialog.
enum SettingsSection: String, CaseIterable, Identifiable {
    case models, library, maps, memory, updates, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .models: "Models"
        case .library: "Library"
        case .maps: "Maps"
        case .memory: "Memory"
        case .updates: "Updates"
        case .about: "About"
        }
    }
    var icon: Icon.Name {
        switch self {
        case .models: .cpu
        case .library: .library
        case .maps: .map
        case .memory: .brain
        case .updates: .arrowCircleDown
        case .about: .info
        }
    }
}

/// Where the Settings dialog is: open or closed, which section, and the one page that sits
/// under a section (About › Acknowledgements). Kept on `AppState` so menus, links in the app and
/// the UI tour all open it the same way.
struct SettingsDialog: Equatable {
    enum Page: Equatable {
        case acknowledgements

        var section: SettingsSection { .about }
        var title: String { "Acknowledgements" }
    }

    private(set) var isOpen = false
    private(set) var section: SettingsSection = .models
    private(set) var page: Page?

    /// Opens at `section`, or where it was last left.
    mutating func open(_ section: SettingsSection? = nil) {
        if let section { select(section) }
        isOpen = true
    }

    /// Opens straight onto a page, inside its section.
    mutating func open(_ page: Page) {
        section = page.section
        self.page = page
        isOpen = true
    }

    mutating func select(_ section: SettingsSection) {
        self.section = section
        page = nil
    }

    mutating func back() { page = nil }

    /// Closing keeps the section, so ⌘, comes back to it, but not a page under it.
    mutating func close() {
        isOpen = false
        page = nil
    }

    var title: String { page?.title ?? section.title }

    // MARK: Layout

    static let idealSize = CGSize(width: 760, height: 540)
    static let sidebarWidth: CGFloat = 200
    /// Space kept between the panel and the window's edges.
    static let margin: CGFloat = 24
    static let minimumSize = CGSize(width: 520, height: 320)

    /// The panel at its ideal size, shrunk to fit the window with margins.
    static func panelSize(in available: CGSize) -> CGSize {
        CGSize(
            width: max(min(idealSize.width, available.width - 2 * margin), minimumSize.width),
            height: max(min(idealSize.height, available.height - 2 * margin), minimumSize.height))
    }
}

/// The Settings dialog, drawn over the main window: a scrim that closes it on click, and the
/// panel with its sections. Esc and ⌘W close it; the window behind is disabled while it's up.
struct SettingsDialogHost: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if app.settings.isOpen {
                    DS.Color.scrim
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { app.closeSettings() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    let size = SettingsDialog.panelSize(in: geo.size)
                    SettingsPanel()
                        .frame(width: size.width, height: size.height)
                        .transition(panelTransition)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(app.settings.isOpen)
    }

    /// Scales up a little as it fades in (only the fade under Reduce Motion); fades out.
    private var panelTransition: AnyTransition {
        guard !reduced else { return AnyTransition.opacity }
        return AnyTransition.asymmetric(
            insertion: AnyTransition.scale(scale: DS.Motion.enterScale).combined(with: AnyTransition.opacity),
            removal: AnyTransition.opacity)
    }
}

private struct SettingsPanel: View {
    @EnvironmentObject private var app: AppState
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: DS.Radius.dialog, style: .continuous) }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar()
                .frame(width: SettingsDialog.sidebarWidth)
                .frame(maxHeight: .infinity)
                .background(DS.Color.hover)
                .overlay(alignment: .trailing) {
                    Rectangle().fill(DS.Color.borderLight).frame(width: 1)
                }
            SettingsContent()
        }
        .overlay(alignment: .topTrailing) {
            IconButton(icon: .x, help: "Close (Esc)", size: 28, iconSize: DS.IconSize.m) { app.closeSettings() }
                .padding(12)
        }
        .clipShape(shape)
        .modifier(DialogSurface(shape: shape))
        .overlay(shape.strokeBorder(DS.Color.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 40, y: 18)
        .contentShape(shape)
        .background(DialogKeyMonitor { app.closeSettings() })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings")
        .accessibilityAddTraits(.isModal)
        .tourAnchor("settings-dialog")
    }
}

/// Liquid Glass on macOS 26 and later, a material before it; a wash of the surface colour on top
/// keeps text over a busy chat readable.
private struct DialogSurface: ViewModifier {
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background(shape.fill(DS.Color.surface.opacity(0.6)))
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(DS.Color.surface.opacity(0.6)))
                .background(shape.fill(.regularMaterial))
        }
    }
}

private struct SettingsSidebar: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    SectionRow(section: section, selected: app.settings.section == section) {
                        DS.Motion.snap { app.settings.select(section) }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 14)
        }
        .scrollIndicators(.never)
    }
}

private struct SectionRow: View {
    let section: SettingsSection
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(section.icon, size: DS.IconSize.m)
                    .frame(width: 18)
                Text(section.title)
                    .font(DS.Font.ui)
                Spacer(minLength: 0)
            }
            .foregroundStyle(DS.Color.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: DS.Layout.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SettingsContent: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if app.settings.page != nil {
                    Button {
                        DS.Motion.snap { app.settings.back() }
                    } label: {
                        HStack(spacing: 4) {
                            Icon(.caretLeft, size: DS.IconSize.xs, weight: .bold)
                            Text(app.settings.section.title)
                        }
                    }
                    .buttonStyle(GhostButtonStyle(height: 26))
                    .padding(.leading, -12)
                    .padding(.bottom, 4)
                }
                Text(app.settings.title)
                    .font(DS.Font.title)
                    .foregroundStyle(DS.Color.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.trailing, 40)
                    .padding(.bottom, 18)
                switch (app.settings.section, app.settings.page) {
                case (_, .acknowledgements?): AcknowledgementsPage()
                case (.models, _): ModelsPane()
                case (.library, _): LibraryPane()
                case (.maps, _): MapsPane()
                case (.memory, _): MemoryPane()
                case (.updates, _): UpdatesPane()
                case (.about, _): AboutPane()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A new section or page starts at the top.
        .id(app.settings.title)
    }
}

/// Esc and ⌘W close the dialog (⌘W before the window), and Tab stays inside it: the views
/// behind are disabled, and this keeps the composer and web views (AppKit) out of the loop too.
private struct DialogKeyMonitor: NSViewRepresentable {
    var onClose: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onClose = onClose
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stop()
    }

    final class MonitorView: NSView {
        var onClose: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            // Typing goes to the dialog, not to the composer underneath.
            if Self.isBehindDialog(window.firstResponder) { window.makeFirstResponder(nil) }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let key = DialogKey(event)
                let consumed = MainActor.assumeIsolated { self?.handle(key) ?? false }
                return consumed ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ key: DialogKey) -> Bool {
            // Alerts and menus have windows of their own.
            guard let window, key.windowNumber == window.windowNumber, window.attachedSheet == nil else { return false }
            switch key.action {
            case .close:
                onClose?()
                return true
            case .tab(let backwards):
                DispatchQueue.main.async { [weak self] in self?.keepFocusInside(backwards: backwards) }
                return false
            case nil:
                return false
            }
        }

        /// If Tab moved focus to something behind the dialog, carries on past it.
        private func keepFocusInside(backwards: Bool) {
            guard let window else { return }
            var tries = 0
            while Self.isBehindDialog(window.firstResponder), tries < 16, let view = window.firstResponder as? NSView {
                if backwards {
                    window.selectKeyView(preceding: view)
                } else {
                    window.selectKeyView(following: view)
                }
                tries += 1
            }
            if Self.isBehindDialog(window.firstResponder) { window.makeFirstResponder(nil) }
        }

        /// The AppKit views behind the dialog that can hold focus: the composer and the pages.
        /// (SwiftUI controls behind it are disabled; text fields in the dialog edit through the
        /// window's field editor.)
        static func isBehindDialog(_ responder: NSResponder?) -> Bool {
            guard let view = responder as? NSView else { return false }
            if let text = view as? NSTextView, !text.isFieldEditor { return true }
            var ancestor: NSView? = view
            while let current = ancestor {
                if current is WKWebView { return true }
                ancestor = current.superview
            }
            return false
        }
    }
}

/// The parts of a key press the dialog acts on.
struct DialogKey: Equatable, Sendable {
    enum Action: Equatable {
        case close
        case tab(backwards: Bool)
    }

    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
    var characters: String
    var windowNumber: Int

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String, windowNumber: Int = 0) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .shift, .option, .control])
        self.characters = characters.lowercased()
        self.windowNumber = windowNumber
    }

    init(_ event: NSEvent) {
        self.init(
            keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers ?? "",
            windowNumber: event.windowNumber)
    }

    static let escape: UInt16 = 53
    static let tab: UInt16 = 48

    var action: Action? {
        if keyCode == Self.escape, modifiers.isEmpty { return .close }
        if modifiers == .command, characters == "w" { return .close }
        if keyCode == Self.tab, modifiers.isSubset(of: .shift) { return .tab(backwards: modifiers.contains(.shift)) }
        return nil
    }
}
