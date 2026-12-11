import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct PushConfiguration: Decodable { let apns_enabled: Bool }
struct PushDevice: Decodable, Identifiable { let id: String; let name: String; let kind: String }

/// Notification identifiers and actions shared with the server's payloads.
enum NotificationAction {
    static let summaryCategory = "TASK_SUMMARY"
    static let complete = "COMPLETE"
    static let snooze15 = "SNOOZE_15"
    static let snooze60 = "SNOOZE_60"
    static let tomorrow = "TOMORROW"
    static let thisEvening = "THIS_EVENING"
    static let thisMorning = "THIS_MORNING"
    /// Opens a reply field on the notification for a time such as "in 2 hours", "tonight" or "Friday 3pm".
    static let snoozeTyped = "SNOOZE_TYPED"
    /// Moves the task's date to tomorrow, keeping its time. Unlike a snooze, it leaves Today.
    static let moveTomorrow = "MOVE_TOMORROW"
    /// A reply field for a new date such as "next week" or "Friday 3pm".
    static let rescheduleTyped = "RESCHEDULE_TYPED"
    /// The daily check-in, with a reply field that adds a task from quick add text.
    static let checkInCategory = ReminderCategory.checkIn
    static let addTask = "ADD_TASK"
    /// A start check about a goal's next step, which can be answered from the notification.
    static let followUpStartCategory = "FOLLOWUP_START"
    /// Stuck, almost done and check-in follow-ups: a tap opens the unstick conversation, the goal, or the check-in conversation.
    static let followUpOpenCategory = ReminderCategory.followUpOpen
    static let followUpDone = "FOLLOWUP_DONE"
    static let followUpStarted = "FOLLOWUP_STARTED"
    static let followUpNotToday = "FOLLOWUP_NOT_TODAY"
    /// The server's collapse ID, which APNs uses as the notification's identifier on the device.
    static func identifier(task id: String) -> String { "task-" + id }

    static func register() {
        func action(_ identifier: String, _ title: String, _ symbol: String) -> UNNotificationAction {
            UNNotificationAction(identifier: identifier, title: title, options: [], icon: UNNotificationActionIcon(systemImageName: symbol))
        }
        // Complete comes first: Apple Watch's double tap runs the first action.
        let quick = [
            action(complete, "Complete", "checkmark.circle"),
            action(snooze15, "Snooze 15 min", "clock"),
            action(snooze60, "Snooze 1 hour", "clock.arrow.circlepath"),
        ]
        // Snoozes remind again and keep the date; the last three change the date.
        let later = [
            UNTextInputNotificationAction(
                identifier: snoozeTyped, title: "Snooze until...", options: [], icon: UNNotificationActionIcon(systemImageName: "keyboard"),
                textInputButtonTitle: "Snooze", textInputPlaceholder: "in 2 hours, tonight, Friday 3pm"),
            action(moveTomorrow, "Move to tomorrow", "arrow.turn.up.right"),
            UNTextInputNotificationAction(
                identifier: rescheduleTyped, title: "Reschedule...", options: [], icon: UNNotificationActionIcon(systemImageName: "calendar"),
                textInputButtonTitle: "Move", textInputPlaceholder: "next week, Monday, Dec 20 3pm"),
        ]
        // The server sends TASK_REMINDER; the notification service extension swaps in the category for the time
        // of day on this device (ReminderCategory), so the next sensible snooze is one click away.
        let reminder = UNNotificationCategory(identifier: ReminderCategory.day, actions: quick + [
            action(thisEvening, "This evening", "sunset"),
        ] + later, intentIdentifiers: [], options: [])
        let evening = UNNotificationCategory(identifier: ReminderCategory.evening, actions: quick + [
            action(tomorrow, "Tomorrow morning", "sunrise"),
        ] + later, intentIdentifiers: [], options: [])
        let night = UNNotificationCategory(identifier: ReminderCategory.night, actions: quick + [
            action(thisMorning, "This morning", "sunrise"),
        ] + later, intentIdentifiers: [], options: [])
        let summary = UNNotificationCategory(identifier: summaryCategory, actions: [], intentIdentifiers: [], options: [])
        let answers = [
            UNNotificationAction(identifier: followUpDone, title: "Done", options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle")),
            UNNotificationAction(identifier: followUpStarted, title: "Started", options: [], icon: UNNotificationActionIcon(systemImageName: "play.circle")),
            UNNotificationAction(identifier: followUpNotToday, title: "Not today", options: [], icon: UNNotificationActionIcon(systemImageName: "moon")),
        ]
        let start = UNNotificationCategory(identifier: followUpStartCategory, actions: answers, intentIdentifiers: [], options: [])
        let open = UNNotificationCategory(identifier: followUpOpenCategory, actions: [], intentIdentifiers: [], options: [])
        // The service extension gives the check-in this category: a tap still opens the conversation.
        let checkIn = UNNotificationCategory(identifier: checkInCategory, actions: [
            UNTextInputNotificationAction(
                identifier: addTask, title: "Add task", options: [], icon: UNNotificationActionIcon(systemImageName: "plus.circle"),
                textInputButtonTitle: "Add", textInputPlaceholder: "Call the dentist tomorrow 3pm"),
        ], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([reminder, evening, night, summary, start, open, checkIn])
    }
}

@MainActor final class Notifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()
    weak var store: Store?
    @Published var status = ""
    private var deviceToken: String?
    /// Refreshes happen constantly, and registering once for each signed-in user is enough.
    private var registeredUser: String?
    private var key: String { "pushDevice:" + (store?.server ?? "") }
    private var enabledKey: String { "pushEnabled:" + (store?.server ?? "") }
    /// This device's push registration on the server, used to report scheduled alarms.
    var deviceID: String? { UserDefaults.standard.string(forKey: key) }

    func attach(_ store: Store) {
        self.store = store
        guard UserDefaults.standard.bool(forKey: enabledKey), let user = store.profile?.id, user != registeredUser else { return }
        registeredUser = user
        registerWithApple()
    }
    /// Whether this device asked to be notified. The server may still be registering it.
    var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    /// What the web app's notification settings show for this device (pushState in Shell.swift).
    func pageState() async -> [String: Any] {
        let authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        var text = status
        if enabled, text.isEmpty { text = deviceID == nil ? "Registering this device..." : "Notifications enabled on this device." }
        if enabled, authorization == .denied { text = "Notifications are off for this app in system settings." }
        return ["available": true, "enabled": enabled, "status": text]
    }
    func enable() async throws {
        guard let store else { return }
        // Registering needs to know who is signed in.
        if store.profile == nil { try await store.refresh() }
        let configuration: PushConfiguration = try await store.api.request("/api/v1/push/config")
        guard configuration.apns_enabled else { throw APIError(message: "Apple push needs to be configured on the server.") }
        guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge, .providesAppNotificationSettings]) else {
            throw APIError(message: "Allow notifications for this app in system settings.")
        }
        UserDefaults.standard.set(true, forKey: enabledKey)
        status = "Registering this device..."
        registeredUser = store.profile?.id
        registerWithApple()
    }
    private func registerWithApple() {
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }
    func received(_ token: Data) {
        deviceToken = token.map { String(format: "%02x", $0) }.joined()
        Task { do { try await upload() } catch { status = error.localizedDescription } }
    }
    private func upload() async throws {
        guard let store, store.profile != nil, let deviceToken, UserDefaults.standard.bool(forKey: enabledKey) else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        #if os(iOS)
        let name = "iPhone / iPad"
        #else
        let name = "Mac"
        #endif
        let device: PushDevice = try await store.api.request("/api/v1/push/subscriptions", method: "POST", body: API.body([
            "kind": "apns", "token": deviceToken, "topic": Bundle.main.bundleIdentifier ?? "", "sandbox": sandbox, "name": name
        ]))
        let previous = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(device.id, forKey: key)
        if let previous, previous != device.id { _ = try? await store.api.send("/api/v1/push/subscriptions/\(previous)", method: "DELETE") }
        status = "Notifications enabled on this device."
        #if os(iOS)
        await Alarms.shared.sync(store.allTasks, force: true)
        #endif
    }
    func disable() async throws {
        if let store, let id = UserDefaults.standard.string(forKey: key) {
            let devices: [PushDevice] = try await store.api.request("/api/v1/push/subscriptions")
            if devices.contains(where: { $0.id == id }) { try await store.api.send("/api/v1/push/subscriptions/\(id)", method: "DELETE") }
        }
        clearLocal()
    }
    func clearLocal() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: enabledKey)
        deviceToken = nil
        registeredUser = nil
        #if os(iOS)
        UIApplication.shared.unregisterForRemoteNotifications()
        #else
        NSApplication.shared.unregisterForRemoteNotifications()
        #endif
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.setBadgeCount(0)
        status = "Notifications disabled on this device."
    }

    /// Keeps the badge and delivered notifications in step with the task list after each refresh.
    /// Waiting tasks leave the badge as they leave Today.
    func didRefresh(_ tasks: [TodoTask]) async {
        #if os(iOS)
        // The web app sets a task to ring as an alarm; the first such task asks for permission here.
        if tasks.contains(where: { $0.isAlarm && !$0.completed }) { _ = await Alarms.shared.requestPermission() }
        await Alarms.shared.sync(tasks)
        #endif
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let today = DateOnly.string(Date())
        let open = tasks.filter { !$0.completed }
        try? await center.setBadgeCount(open.filter { ($0.due_date ?? "9999") <= today && !$0.isWaiting }.count)
        let current = Set(open.map { NotificationAction.identifier(task: $0.id) })
        let stale = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix("task-") && !current.contains($0) }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    /// A background push from the server: a task changed on another device after it was notified, or an alarm changed.
    func handleSync(_ ids: [String]) async {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids.map(NotificationAction.identifier))
        if let store, store.signedIn { await store.perform { try await store.refresh() } }
    }

    private func report(_ error: Error) async {
        let content = UNMutableNotificationContent()
        content.title = "Could not update task"
        content.body = error.localizedDescription
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "action-failed", content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list, .badge]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let id = info["task_id"] as? String
        let kind = info["kind"] as? String
        // Where the web app opens the same notification. Older servers leave it out.
        let url = info["url"] as? String
        // What was typed in a reply field: a snooze time, a new date, or a task to add from the check-in.
        let typed = (response as? UNTextInputNotificationResponse)?.userText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let followUp = info["followup_id"] as? String {
            // Only strings cross to the main actor.
            let open = (info["open"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            await answer(followUp, task: id, kind: kind, open: open, url: url, action: response.actionIdentifier, typed: typed)
            return
        }
        // The daily check-in (the morning summary on older servers) opens the check-in conversation.
        if kind == "summary" || kind == "checkin" || response.notification.request.content.categoryIdentifier == NotificationAction.summaryCategory {
            if response.actionIdentifier != UNNotificationDismissActionIdentifier { await show(url ?? "/?deepthink=checkin") }
            return
        }
        guard let id else { return }
        do {
            switch response.actionIdentifier {
            case NotificationAction.complete: try await TaskActions.complete(id)
            case NotificationAction.snooze15: try await TaskActions.snooze(id, minutes: 15)
            case NotificationAction.snooze60: try await TaskActions.snooze(id, minutes: 60)
            case NotificationAction.thisEvening: try await TaskActions.snooze(id, until: TaskActions.thisEvening())
            case NotificationAction.thisMorning: try await TaskActions.snooze(id, until: TaskActions.thisMorning())
            case NotificationAction.tomorrow: try await TaskActions.snooze(id, until: TaskActions.tomorrowMorning())
            case NotificationAction.snoozeTyped:
                // An empty reply leaves the notification as it was.
                guard let typed, !typed.isEmpty else { return }
                try await TaskActions.snooze(id, text: typed)
            case NotificationAction.moveTomorrow: try await TaskActions.reschedule(id, text: "tomorrow")
            case NotificationAction.rescheduleTyped:
                guard let typed, !typed.isEmpty else { return }
                try await TaskActions.reschedule(id, text: typed)
            case UNNotificationDismissActionIdentifier: return
            default: await show(url ?? Shell.taskPath(id))
            }
        } catch {
            await report(error)
        }
    }
    /// Answers a follow-up from its notification. A tap records that it was opened, then opens what it is about:
    /// the check-in conversation, the unstick conversation for a stuck task, the goal that is almost done, or the task.
    private func answer(_ followUp: String, task id: String?, kind: String?, open: [String: String], url: String?, action: String,
                        typed: String?) async {
        do {
            switch action {
            case NotificationAction.addTask:
                // Quick add text typed into the check-in: dates, priority, labels and projects are read out of it.
                guard let typed, !typed.isEmpty else { return }
                _ = try await TaskActions.add(title: typed, due: nil, reminder: nil, project: nil, space: nil)
            case NotificationAction.followUpDone: try await TaskActions.answerFollowUp(followUp, answer: "done")
            case NotificationAction.followUpStarted: try await TaskActions.answerFollowUp(followUp, answer: "started")
            case NotificationAction.followUpNotToday: try await TaskActions.answerFollowUp(followUp, answer: "not_today")
            case UNNotificationDismissActionIdentifier: return
            default:
                // Failing to record the tap should not keep the task from opening.
                try? await TaskActions.answerFollowUp(followUp, answer: "opened", refresh: false)
                if let url { return await show(url) }
                // Older servers say where a tap goes in "open", or only give the kind.
                let conversation = open["conversation"] ?? (kind == "stuck" ? "unstick" : kind == "checkin" ? "checkin" : nil)
                let task = open["task_id"] ?? id
                if conversation == "checkin" {
                    await show("/?deepthink=checkin")
                } else if conversation == "unstick", let task {
                    await show("/?task=\(task)&deepthink=unstick")
                } else if let project = open["project_id"] {
                    await show(Shell.projectPath(project))
                } else if let task {
                    await show(Shell.taskPath(task))
                }
            }
        } catch {
            await report(error)
        }
    }
    /// Opens a place in the web app, such as "/?task=..." or "/#/project/...", once it is on screen.
    private func show(_ path: String) async {
        Shell.shared.open(path)
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        // The web app's settings hold this device's notification switch; opening the app is enough.
    }
}

#if os(iOS)
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    // Apple delivers the tap that launched the app only to a delegate assigned before launch finishes.
    func application(_ application: UIApplication, willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = Notifications.shared
        NotificationAction.register()
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { Notifications.shared.received(deviceToken) }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) { Notifications.shared.status = "Push registration failed: \(error.localizedDescription)" }
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard let ids = userInfo["sync"] as? [String] else { return completionHandler(.noData) }
        Task {
            await Notifications.shared.handleSync(ids)
            completionHandler(.newData)
        }
    }
}
#else
final class PushAppDelegate: NSObject, NSApplicationDelegate {
    // Apple delivers the tap that launched the app only to a delegate assigned before launch finishes.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = Notifications.shared
        NotificationAction.register()
    }
    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { Notifications.shared.received(deviceToken) }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) { Notifications.shared.status = "Push registration failed: \(error.localizedDescription)" }
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        guard let ids = userInfo["sync"] as? [String] else { return }
        Task { await Notifications.shared.handleSync(ids) }
    }
}
#endif
