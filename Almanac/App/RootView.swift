import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        let dialogOpen = app.settings.isOpen
        Group {
            if app.unsupportedDevice {
                UnsupportedView()
            } else if !prefs.prefs.onboardingComplete {
                OnboardingView()
                    .transition(.opacity)
            } else {
                MainChatView()
                    .transition(.opacity)
            }
        }
        // Behind the Settings dialog: out of the Tab loop, the toolbar and VoiceOver.
        .disabled(dialogOpen)
        .accessibilityHidden(dialogOpen)
        .overlay {
            if !app.unsupportedDevice {
                SettingsDialogHost()
            }
        }
        // Copy Almanac to a drive, or install from one (outside `.disabled`, over Settings too).
        .sheet(item: $app.driveSheet) { sheet in
            DriveSheetView(sheet: sheet)
                .environmentObject(app)
        }
    }
}

struct UnsupportedView: View {
    var body: some View {
        VStack(spacing: 0) {
            AlmanacMark(size: 52)
                .padding(.bottom, 22)
            Text("This Mac can't run Almanac")
                .font(DS.Font.title)
                .foregroundStyle(DS.Color.textPrimary)
                .padding(.bottom, 8)
            Text("Almanac needs a Mac with Apple silicon and at least 16 GB of memory.")
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button("Quit Almanac") { NSApp.terminate(nil) }
                .buttonStyle(SecondaryButtonStyle(height: 36))
                .padding(.top, 24)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Color.surface)
    }
}
