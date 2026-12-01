import SwiftUI

/// ⌘K: search chats, ChatGPT style. Up/Down to move, Return to open, Esc to close.
/// It opens, closes and moves its selection with no animation, like Raycast.
struct SearchPalette: View {
    @EnvironmentObject private var chat: ChatController
    @State private var query = ""
    @State private var selection = 0
    @State private var threads: [ChatThread] = []
    /// Hover selects only when the pointer really moves, not when rows scroll under it.
    @State private var pointer = NSEvent.mouseLocation

    private enum Entry: Identifiable {
        case newChat
        case thread(ChatThread)
        var id: String {
            switch self {
            case .newChat: "new"
            case .thread(let t): t.id
            }
        }
    }

    private var entries: [Entry] {
        (query.isEmpty ? [.newChat] : []) + threads.prefix(40).map { .thread($0) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            DS.Color.scrim
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Icon(.magnifyingGlass, size: DS.IconSize.l)
                        .foregroundStyle(DS.Color.textTertiary)
                    PaletteSearchField(
                        text: $query, placeholder: "Search chats…", onMove: move, onSubmit: openSelected,
                        onCancel: close)
                    IconButton(icon: .x, help: "Close", size: 26, iconSize: DS.IconSize.s) { close() }
                }
                .padding(.horizontal, 18)
                .frame(height: 56)

                Hairline()

                let list = entries
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            if list.isEmpty {
                                Text("No chats match “\(query)”")
                                    .font(DS.Font.callout)
                                    .foregroundStyle(DS.Color.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 40)
                            }
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                                row(entry, selected: index == selection)
                                    .onTapGesture {
                                        selection = index
                                        openSelected()
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAddTraits(index == selection ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction {
                                        selection = index
                                        openSelected()
                                    }
                                    .onContinuousHover { phase in
                                        guard case .active = phase else { return }
                                        let location = NSEvent.mouseLocation
                                        guard location != pointer else { return }
                                        pointer = location
                                        selection = index
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: selection) { _, s in
                        if list.indices.contains(s) { proxy.scrollTo(list[s].id) }
                    }
                }
            }
            .frame(width: 600)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous)
                    .fill(.regularMaterial)
            )
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous)
                    .fill(DS.Color.surface.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous)
                    .strokeBorder(DS.Color.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.palette, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 40, y: 18)
            .padding(.top, 90)
        }
        .onAppear {
            query = ""
            selection = 0
            threads = chat.searchThreads("")
            pointer = NSEvent.mouseLocation
        }
        .onChange(of: query) { _, q in
            threads = chat.searchThreads(q)
            selection = 0
        }
        .onExitCommand { close() }
    }

    private func move(_ delta: Int) {
        selection = min(max(selection + delta, 0), max(entries.count - 1, 0))
    }

    @ViewBuilder private func row(_ entry: Entry, selected: Bool) -> some View {
        HStack(spacing: 12) {
            switch entry {
            case .newChat:
                Icon(.notePencil, size: DS.IconSize.m)
                    .frame(width: 20)
                Text("New chat")
                    .font(DS.Font.callout)
                Spacer()
                KeyHint(keys: "⌘N")
            case .thread(let t):
                Icon(t.isPinned ? .pin : .chatCircle, size: DS.IconSize.m)
                    .foregroundStyle(DS.Color.textSecondary)
                    .frame(width: 20)
                Text(t.title)
                    .font(DS.Font.callout)
                    .lineLimit(1)
                Spacer()
                Text(Self.relative(t.updatedAt))
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
        }
        .foregroundStyle(DS.Color.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 40)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.paletteRow, style: .continuous)
                .fill(selected ? DS.Color.selected : .clear)
        )
    }

    private func openSelected() {
        let list = entries
        guard list.indices.contains(selection) else { return }
        switch list[selection] {
        case .newChat: chat.newChat()
        case .thread(let t): chat.selectThread(t.id)
        }
        close()
    }

    private func close() {
        DS.Motion.snap { chat.showThreadSearch = false }
        chat.composerFocusToken += 1
    }

    static func relative(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// AppKit-backed so it takes focus the moment it joins the window, whether ⌘K or the sidebar
/// opened the palette; a SwiftUI focus request made on appear can land before the field exists.
private struct PaletteSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onMove: (Int) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FocusOnAppearTextField {
        let field = FocusOnAppearTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: NSColor.tertiaryLabelColor])
        field.stringValue = text
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: FocusOnAppearTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteSearchField

        init(_ parent: PaletteSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}

final class FocusOnAppearTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }
}
