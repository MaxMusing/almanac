import AppKit
import SwiftUI

// MARK: - Updates

/// The version this is, Check for Updates…, what the last check found, and background checks.
struct UpdatesPane: View {
    @EnvironmentObject private var updater: AppUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                // Ticks over so "Last checked 5 minutes ago" stays true while the dialog is open.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    SettingsRow(title: AboutAlmanac.versionLine, subtitle: updater.status.text(now: context.date)) {
                        HStack(spacing: 10) {
                            if updater.status.isChecking {
                                Spinner(size: 12)
                            }
                            Button("Check for Updates…") { updater.checkForUpdates() }
                                .buttonStyle(SecondaryButtonStyle())
                                .disabled(!updater.canCheckForUpdates || updater.status.isChecking)
                        }
                    }
                }
                .tourAnchor("settings-updates-status")
                SettingsRow(
                    title: "Check for updates automatically",
                    subtitle: "Look for a new version of Almanac once a day."
                ) {
                    Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .disabled(!updater.isAvailable && !updater.status.isAvailable)
                }
            }
            PaneFooter(text: "Updates are checked for authenticity, and nothing is installed until you say so.")
        }
    }
}

// MARK: - About

/// Almanac, its version, the privacy promise, the source, and the acknowledgements.
struct AboutPane: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                AlmanacMark(size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Almanac")
                        .font(DS.Font.headline)
                        .foregroundStyle(DS.Color.textPrimary)
                    Text(AboutAlmanac.versionLine)
                        .font(DS.Font.caption.monospacedDigit())
                        .foregroundStyle(DS.Color.textSecondary)
                    Text("Free software under the GPL-3.0.")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.textTertiary)
                }
            }
            .accessibilityElement(children: .combine)
            .padding(.bottom, 20)

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Icon(.wifiSlash, size: DS.IconSize.s, weight: .bold)
                    .foregroundStyle(DS.Color.textSecondary)
                Text(AboutAlmanac.privacy)
                    .font(DS.Font.callout)
                    .lineSpacing(2)
                    .foregroundStyle(DS.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
            .tourAnchor("acknowledgements-privacy")

            SettingsGroup {
                SettingsRow(title: "Source code", subtitle: "github.com/MaxMusing/almanac") {
                    Button("Open on GitHub") { NSWorkspace.shared.open(AboutAlmanac.sourceURL) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Button {
                    DS.Motion.snap { app.settings.open(.acknowledgements) }
                } label: {
                    SettingsRow(
                        title: "Acknowledgements",
                        subtitle: "The open-source software, models and collections Almanac is built on."
                    ) {
                        Icon(.caretRight, size: DS.IconSize.s, weight: .bold)
                            .foregroundStyle(DS.Color.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Acknowledgements")
                .tourAnchor("settings-acknowledgements")
            }
            .padding(.top, 18)
        }
    }
}
