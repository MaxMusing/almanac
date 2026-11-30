import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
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
        .onAppear {
            UITour.openSettings = { openSettings() }
            UITour.openWindow = { openWindow(id: $0) }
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
