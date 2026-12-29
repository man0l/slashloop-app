import SwiftUI
import UserNotifications

@main
struct SlashloopApp: App {
    @State private var session: SessionStore

    init() {
        let session = SessionStore()
        // App Store screenshots: `-demo YES` opens straight into the sample reels.
        if UserDefaults.standard.bool(forKey: "demo") {
            session.startDemo()
        }
        _session = State(initialValue: session)
        // Set before launch finishes, so tapping a reminder that launched the app opens its reel.
        UNUserNotificationCenter.current().delegate = PostReminders.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .tint(.brand)
                // slashloop://pair?code=… scanned with the iOS Camera app.
                .onOpenURL { url in
                    Task { await session.handle(url: url) }
                }
        }
    }
}

struct RootView: View {
    @Environment(SessionStore.self) private var session
    /// Picked in Settings; date pickers and day boundaries follow it.
    @AppStorage(AppTime.key) private var timeZone = ""

    var body: some View {
        ZStack {
            if session.isSignedIn {
                QueueView()
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            } else {
                LoginView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.9), value: session.isSignedIn)
        .environment(\.timeZone, AppTime.zone(for: timeZone))
        .environment(\.calendar, AppTime.calendar(in: AppTime.zone(for: timeZone)))
    }
}

extension Color {
    /// slashloop orange (#FF4D00).
    static let brand = Color(red: 1.0, green: 0.302, blue: 0.0)
}
