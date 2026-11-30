import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        Group {
            if app.unsupportedDevice {
                UnsupportedView()
            } else if !prefs.prefs.onboardingComplete {
                OnboardingView()
            } else {
                MainChatView()
            }
        }
        .sheet(isPresented: $app.showSettings) {
            SettingsView()
                .frame(width: 580, height: 540)
        }
    }
}

struct UnsupportedView: View {
    var body: some View {
        ZStack {
            AlmanacBackground()
            VStack(spacing: 16) {
                Text("Almanac")
                    .font(.system(size: 44, weight: .semibold, design: .serif))
                Text("This Mac isn't supported.")
                    .font(.title2)
                Text("Almanac needs Apple Silicon with at least 16 GB of memory.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .padding(40)
        }
    }
}

struct AlmanacBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.09, green: 0.09, blue: 0.10), Color(red: 0.12, green: 0.11, blue: 0.10), Color(red: 0.08, green: 0.09, blue: 0.11)]
                : [Color(red: 0.97, green: 0.96, blue: 0.94), Color(red: 0.94, green: 0.95, blue: 0.97), Color(red: 0.96, green: 0.94, blue: 0.91)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}
