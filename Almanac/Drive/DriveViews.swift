import SwiftUI

/// The drive sheets, opened from Settings › Library and onboarding (`AppState.driveSheet`).
struct DriveSheetView: View {
    let sheet: DriveSheet
    @EnvironmentObject private var app: AppState

    var body: some View {
        Group {
            switch sheet {
            case .copy:
                DriveCopySheet(session: app.makeDriveCopySession())
            case .install(let source, let fromOnboarding):
                DriveInstallSheet(session: app.makeDriveInstallSession(source, fromOnboarding: fromOnboarding), drives: app.drives)
            }
        }
        .frame(width: 520)
        .background(DS.Color.surface)
        .modifier(MotionEnvironment())
    }
}

// MARK: - Copy Almanac to a drive

struct DriveCopySheet: View {
    @StateObject private var session: DriveCopySession
    @EnvironmentObject private var app: AppState
    @Environment(\.motionReduced) private var reduced

    init(session: @autoclosure @escaping () -> DriveCopySession) {
        _session = StateObject(wrappedValue: session())
    }

    var body: some View {
        DriveSheetLayout {
            switch session.step {
            case .chooseDrive: chooseDrive
            case .chooseContents: chooseContents
            case .copying: copying
            case .done(let result): done(result)
            case .failed(let message): failed(message)
            }
        }
        .animation(reduced ? nil : DS.Motion.morph, value: session.step)
        .interactiveDismissDisabled(session.isBusy)
        .onDisappear { session.cancel() }
    }

    private var chooseDrive: some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: "Copy Almanac to a drive",
                subtitle: "Puts Almanac and your Library on an external drive, so a Mac without internet can install them.")
            if session.drives.isEmpty {
                Text("No external drive is connected. Connect one, or choose a drive below.")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                DriveRowGroup {
                    ForEach(session.drives, id: \.volume.id) { drive in
                        DriveVolumeRow(volume: drive.volume, problem: drive.problem) { session.use(folder: drive.volume.mountPoint) }
                    }
                }
            }
            if let problem = session.driveProblem {
                DriveWarning(text: problem)
                    .padding(.top, 12)
            }
            DriveSheetButtons {
                Button("Cancel") { app.closeDriveSheet() }
                    .buttonStyle(GhostButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose a Drive…") { session.chooseFolder() }
                    .buttonStyle(SecondaryButtonStyle(height: 36))
            }
        }
        .transition(.morph)
    }

    private var chooseContents: some View {
        let space = session.space
        let name = session.volume?.name ?? "the drive"
        return VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: "What to copy to “\(name)”", subtitle: "Almanac itself always goes on the drive. Your chats, memory and My files never do.")
            DriveItemList(items: session.items, selected: session.selected) { session.toggle($0) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Icon(space.fits ? .externalDrive : .warning, size: DS.IconSize.s)
                    Text(space.sentence(place: "The drive"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(space.fits ? DS.Color.textTertiary : DS.Color.warning)
                if !space.fits {
                    Text("Uncheck something to make room, or use a bigger drive.")
                        .foregroundStyle(DS.Color.textSecondary)
                }
                if let note = session.note {
                    Text(note)
                        .foregroundStyle(DS.Color.textSecondary)
                }
            }
            .font(DS.Font.caption)
            .padding(.top, 14)
            DriveSheetButtons {
                Button("Back") { session.back() }
                    .buttonStyle(GhostButtonStyle(height: 36))
                Spacer()
                Button("Copy") { session.start() }
                    .buttonStyle(PrimaryButtonStyle(height: 36))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!space.fits)
            }
        }
        .transition(.morph)
    }

    private var copying: some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: "Copying to “\(session.volume?.name ?? "the drive")”",
                subtitle: "Keep the drive connected. You can keep using Almanac, and if the copy stops, it carries on where it left off.")
            DriveProgressView(progress: session.progress, speed: session.speed, timeLeft: session.timeLeft, verb: "Copying")
            DriveSheetButtons {
                Spacer()
                Button("Stop") { session.cancel() }
                    .buttonStyle(SecondaryButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .transition(.morph)
    }

    private func done(_ result: DriveExportResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: result.isComplete ? "Your drive is ready" : "Your Library is on the drive",
                subtitle: result.isComplete ? Self.howToUse : result.diskImageProblem ?? DriveDiskImage.Failure.imageFailed("").message,
                icon: result.isComplete ? .check : .warning)
            if result.isComplete {
                Text("READ ME.txt on the drive says the same, for anyone who finds it.")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
            DriveSheetButtons {
                Button("Show in Finder") { session.revealInFinder() }
                    .buttonStyle(SecondaryButtonStyle(height: 36))
                Spacer()
                if !result.isComplete {
                    Button("Try Again") { session.start() }
                        .buttonStyle(SecondaryButtonStyle(height: 36))
                }
                Button("Done") { app.closeDriveSheet() }
                    .buttonStyle(PrimaryButtonStyle(height: 36))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .transition(.morph)
    }

    static let howToUse =
        "On the other Mac, open Install Almanac.dmg on the drive, drag Almanac to Applications, open it and choose "
        + "Install from this drive. No internet needed."

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(title: "The copy stopped", subtitle: message, icon: .warning)
            DriveSheetButtons {
                Button("Close") { app.closeDriveSheet() }
                    .buttonStyle(GhostButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Try Again") { session.start() }
                    .buttonStyle(PrimaryButtonStyle(height: 36))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .transition(.morph)
    }
}

// MARK: - Install from a drive

struct DriveInstallSheet: View {
    @StateObject private var session: DriveInstallSession
    @EnvironmentObject private var app: AppState
    @ObservedObject private var drives: DriveWatcher
    @Environment(\.motionReduced) private var reduced

    init(session: @autoclosure @escaping () -> DriveInstallSession, drives: DriveWatcher) {
        _session = StateObject(wrappedValue: session())
        _drives = ObservedObject(wrappedValue: drives)
    }

    var body: some View {
        DriveSheetLayout {
            switch session.step {
            case .choose: choose
            case .reading: reading
            case .review: review
            case .installing: installing
            case .done(let result): done(result)
            case .failed(let message): failed(message)
            }
        }
        .animation(reduced ? nil : DS.Motion.morph, value: session.step)
        .interactiveDismissDisabled(session.isBusy)
        .onDisappear { session.cancel() }
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: "Install from a drive",
                subtitle: "Adds a Library copied by Almanac on another Mac. Nothing goes online.")
            if !drives.found.isEmpty {
                DriveRowGroup {
                    ForEach(drives.found) { drive in
                        DriveFoundRow(drive: drive) { session.load(drive.libraryFolder) }
                    }
                }
            }
            if let problem = session.problem {
                DriveWarning(text: problem)
                    .padding(.top, 12)
            }
            DriveSheetButtons {
                Button("Cancel") { app.closeDriveSheet() }
                    .buttonStyle(GhostButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose a Drive…") { session.chooseFolder() }
                    .buttonStyle(SecondaryButtonStyle(height: 36))
            }
        }
        .transition(.morph)
    }

    private var reading: some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(title: "Install from a drive", subtitle: "Reading what's on the drive…")
            HStack(spacing: 8) {
                Spinner()
                Text("Checking the drive's list of files")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
            DriveSheetButtons {
                Spacer()
                Button("Cancel") {
                    session.cancel()
                    app.closeDriveSheet()
                }
                .buttonStyle(GhostButtonStyle(height: 36))
                .keyboardShortcut(.cancelAction)
            }
        }
        .transition(.morph)
    }

    private var review: some View {
        let space = session.space
        return VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: "Install from this drive",
                subtitle: "Almanac checks every file as it copies. That check finds damage, not tampering, so only use a drive you trust.")
            DriveItemList(items: session.items, selected: session.selected) { session.toggle($0) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Icon(space.fits ? .hardDrive : .warning, size: DS.IconSize.s)
                    Text(space.sentence(place: "This Mac"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(space.fits ? DS.Color.textTertiary : DS.Color.warning)
                if !space.fits {
                    Text("Uncheck something to make room.")
                        .foregroundStyle(DS.Color.textSecondary)
                }
                if let note = session.note {
                    Text(note)
                        .foregroundStyle(DS.Color.textSecondary)
                }
            }
            .font(DS.Font.caption)
            .padding(.top, 14)
            DriveSheetButtons {
                Button("Cancel") { app.closeDriveSheet() }
                    .buttonStyle(GhostButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Install") { session.start() }
                    .buttonStyle(PrimaryButtonStyle(height: 36))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!space.fits || session.selectedItems.isEmpty)
            }
        }
        .transition(.morph)
    }

    private var installing: some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: "Installing from the drive",
                subtitle: "Keep the drive connected. If it's unplugged, install again and it carries on where it left off.")
            DriveProgressView(progress: session.progress, speed: session.speed, timeLeft: session.timeLeft, verb: "Installing")
            DriveSheetButtons {
                Spacer()
                Button("Stop") { session.cancel() }
                    .buttonStyle(SecondaryButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .transition(.morph)
    }

    private func done(_ result: DriveImportResult) -> some View {
        let ready = !result.installed.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(
                title: ready ? "Your Library is ready" : "Nothing was installed",
                subtitle: ready ? "Everything that came from the drive works without the internet." : "The files on the drive didn't pass the check.",
                icon: ready ? .check : .warning)
            if !result.failed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.failed, id: \.title) { failure in
                        DriveWarning(text: "\(failure.title): \(failure.reason)")
                    }
                }
            }
            DriveSheetButtons {
                Spacer()
                Button(session.fromOnboarding ? (hasUsableModel ? "Start Using Almanac" : "Choose a Model") : "Done") {
                    if session.fromOnboarding { app.finishOnboardingFromDrive() }
                    app.closeDriveSheet()
                }
                .buttonStyle(PrimaryButtonStyle(height: 36))
                .keyboardShortcut(.defaultAction)
            }
        }
        .transition(.morph)
    }

    /// Onboarding can finish now: a model this Mac can run is installed.
    private var hasUsableModel: Bool {
        app.catalog.models.contains { app.installedDirectory(for: $0) != nil && ModelFit($0).fits }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DriveSheetTitle(title: "The install stopped", subtitle: message, icon: .warning)
            DriveSheetButtons {
                Button("Close") { app.closeDriveSheet() }
                    .buttonStyle(GhostButtonStyle(height: 36))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Try Again") { session.start() }
                    .buttonStyle(PrimaryButtonStyle(height: 36))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .transition(.morph)
    }
}

// MARK: - Pieces

/// The sheet's padding and scrolling: a long list scrolls, the buttons stay put.
private struct DriveSheetLayout<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: 240, idealHeight: 420, maxHeight: 640)
    }
}

private struct DriveSheetTitle: View {
    let title: String
    let subtitle: String
    var icon: Icon.Name?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let icon {
                    Icon(icon, size: DS.IconSize.l, weight: .bold)
                        .foregroundStyle(icon == .warning ? DS.Color.warning : DS.Color.success)
                }
                Text(title)
                    .font(DS.Font.headline)
                    .foregroundStyle(DS.Color.textPrimary)
            }
            Text(subtitle)
                .font(DS.Font.callout)
                .lineSpacing(2)
                .foregroundStyle(DS.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 18)
        .accessibilityElement(children: .combine)
    }
}

private struct DriveSheetButtons<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10) { content() }
            .padding(.top, 24)
    }
}

private struct DriveWarning: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Icon(.warning, size: DS.IconSize.xs, weight: .fill)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Font.caption)
        .foregroundStyle(DS.Color.warning)
        .accessibilityElement(children: .combine)
    }
}

/// Rows in one grouped card, separated by inset hairlines.
private struct DriveRowGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(DS.Color.border, lineWidth: 1))
    }
}

/// A plugged-in drive to copy to: its name, format and free space, or why it can't be used.
private struct DriveVolumeRow: View {
    let volume: DriveVolume
    let problem: DriveTargetProblem?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Icon(.externalDrive, size: DS.IconSize.l)
                    .foregroundStyle(DS.Color.textSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(volume.name)
                        .font(DS.Font.calloutMedium)
                        .foregroundStyle(problem == nil ? DS.Color.textPrimary : DS.Color.textTertiary)
                    Text(problem?.message ?? "\(volume.fileSystem.name) · \(Format.bytes(volume.freeBytes)) free")
                        .font(DS.Font.caption)
                        .foregroundStyle(problem == nil ? DS.Color.textSecondary : DS.Color.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(hovering && problem == nil ? DS.Color.hover : DS.Color.surface)
            .contentShape(Rectangle())
            .animation(DS.Motion.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .disabled(problem != nil)
        .pointerHover($hovering)
    }
}

/// An Almanac drive Almanac noticed.
private struct DriveFoundRow: View {
    let drive: FoundDrive
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Icon(.externalDrive, size: DS.IconSize.l)
                    .foregroundStyle(DS.Color.textSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(drive.name)
                        .font(DS.Font.calloutMedium)
                        .foregroundStyle(DS.Color.textPrimary)
                    Text("Almanac drive")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Icon(.caretRight, size: DS.IconSize.s, weight: .bold)
                    .foregroundStyle(DS.Color.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(hovering ? DS.Color.hover : DS.Color.surface)
            .contentShape(Rectangle())
            .animation(DS.Motion.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .pointerHover($hovering)
    }
}

/// Models, Library and Maps, each a card of checkbox rows with sizes. Rows that can't be chosen
/// say why ("On this Mac", or a model too big for this Mac's memory).
private struct DriveItemList: View {
    let items: [DriveItem]
    let selected: Set<String>
    let toggle: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                Text("Nothing from the Library to copy yet.")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textTertiary)
            }
            ForEach(DriveItem.Group.allCases, id: \.self) { group in
                let rows = items.filter { $0.group == group }
                if !rows.isEmpty {
                    SectionHeader(title: group.title)
                        .padding(.leading, 4)
                        .padding(.top, group == .models ? 0 : 10)
                    DriveRowGroup {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Hairline().padding(.leading, 48) }
                            row(item)
                        }
                    }
                }
            }
        }
    }

    private func row(_ item: DriveItem) -> some View {
        CheckRow(selected: item.installed || selected.contains(item.id)) {
            if item.selectable { toggle(item.id) }
        } content: {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(DS.Font.calloutMedium)
                        .foregroundStyle(item.unavailable == nil ? DS.Color.textPrimary : DS.Color.textTertiary)
                    if let detail = item.unavailable ?? item.detail, !detail.isEmpty {
                        Text(detail)
                            .font(DS.Font.caption)
                            .foregroundStyle(item.unavailable == nil ? DS.Color.textSecondary : DS.Color.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                Text(item.installed ? "On this Mac" : Format.bytes(item.bytes))
                    .font(DS.Font.caption.monospacedDigit())
                    .foregroundStyle(item.installed ? DS.Color.success : DS.Color.textTertiary)
            }
        }
        .disabled(!item.selectable)
    }
}

/// One bar for the whole copy, what it's on, and the speed and time left once they settle.
private struct DriveProgressView: View {
    let progress: DriveCopyProgress?
    let speed: String?
    let timeLeft: String?
    let verb: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(current)
                .font(DS.Font.calloutMedium)
                .foregroundStyle(DS.Color.textPrimary)
                .lineLimit(1)
            ThinProgressBar(value: progress?.fraction ?? 0)
            Text(detail)
                .font(DS.Font.caption.monospacedDigit())
                .foregroundStyle(DS.Color.textTertiary)
        }
        .accessibilityElement(children: .combine)
    }

    private var current: String {
        guard let progress else { return "Getting ready…" }
        switch progress.phase {
        case .copying: return "\(verb) \(progress.item)"
        case .checking: return "Verifying \(progress.item)…"
        case .diskImage: return "Making the installer disk image"
        case .finishing: return "Finishing"
        }
    }

    private var detail: String {
        guard let progress else { return " " }
        return ([Format.progress(progress.doneBytes, of: progress.totalBytes)] + [speed, timeLeft].compactMap { $0 }).joined(separator: " · ")
    }
}

/// Onboarding's quiet card when an Almanac drive is plugged in.
struct DriveFoundCard: View {
    let drive: FoundDrive
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Icon(.externalDrive, size: DS.IconSize.l)
                .foregroundStyle(DS.Color.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Found an Almanac drive")
                    .font(DS.Font.calloutMedium)
                    .foregroundStyle(DS.Color.textPrimary)
                Text("“\(drive.name)” has Almanac's Library. Install it without the internet.")
                    .font(DS.Font.caption)
                    .foregroundStyle(DS.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Install from This Drive", action: action)
                .buttonStyle(SecondaryButtonStyle(height: 30))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cardSurface()
    }
}

/// Settings › Library's Drives section: copy Almanac to a drive, and install from one (the
/// row names an Almanac drive that's plugged in).
struct DriveSettingsSection: View {
    @ObservedObject var drives: DriveWatcher
    @EnvironmentObject private var app: AppState

    var body: some View {
        let found = drives.found.first
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Drives")
                .padding(.leading, 4)
            SettingsGroup {
                SettingsRow(title: "Copy Almanac to a drive", subtitle: "Almanac and your Library on an external drive, for a Mac without internet.") {
                    Button("Copy…") { app.openDriveCopy() }
                        .buttonStyle(SecondaryButtonStyle())
                }
                SettingsRow(
                    title: "Install from a drive",
                    subtitle: found.map { "“\($0.name)” is an Almanac drive." } ?? "Adds a Library copied by Almanac on another Mac."
                ) {
                    Button("Install…") { app.openDriveInstall(found.map { .library($0.libraryFolder) }) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .onAppear { drives.start() }
    }
}

/// The card at the top of onboarding while an Almanac drive is plugged in: installing from it
/// skips the downloads onboarding would otherwise start.
struct OnboardingDriveCard: View {
    @ObservedObject var drives: DriveWatcher
    @EnvironmentObject private var app: AppState
    @Environment(\.motionReduced) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            if let drive = drives.found.first {
                DriveFoundCard(drive: drive) { app.openDriveInstall(.library(drive.libraryFolder), fromOnboarding: true) }
                    .padding(.bottom, 18)
                    .transition(.nudge(y: -DS.Motion.nudge, reduced: reduced))
            }
        }
        .animation(reduced ? nil : DS.Motion.enter, value: drives.found)
    }
}
