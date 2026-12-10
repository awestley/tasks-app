import SwiftUI

@main struct TasksApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    #else
    @NSApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    #endif
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        #if os(iOS)
        WindowGroup {
            root
                .onChange(of: phase) { _, next in
                    if next == .active, store.signedIn { Task { await store.restore() } }
                }
        }
        #else
        // One window: it holds the one web view. Closing it keeps the app running, and the Dock icon reopens it.
        Window("Tasks", id: "main") {
            root
                // Each time the app comes to the front, so Spotlight and the badge catch up with other devices.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if store.signedIn { Task { await store.restore() } }
                }
        }
        .defaultSize(width: 1180, height: 760)
        // The web app's sidebar and list run up under the traffic lights, as in Todoist.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Reload") { Shell.shared.retry() }.keyboardShortcut("r")
            }
        }
        #endif
    }
    private var root: some View {
        RootView().environmentObject(store).tint(Clean.inverse)
            .task {
                let arguments = ProcessInfo.processInfo.arguments
                #if DEBUG
                // UI tests start from the sign-in card.
                if arguments.contains("-sign-out") { store.forgetSession() }
                #endif
                // Opens a place in the web app at launch, as a notification or Siri does.
                if let index = arguments.firstIndex(of: "-open-path"), index + 1 < arguments.count {
                    Shell.shared.open(arguments[index + 1])
                }
                Notifications.shared.attach(store)
                await store.restore()
            }
    }
}

extension Color {
    init(hex: String) {
        let value = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x2563eb
        self.init(red: Double((value >> 16) & 255)/255, green: Double((value >> 8) & 255)/255, blue: Double(value & 255)/255)
    }
}
