import Network
import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The app's screens are the server's web app, loaded in a web view, so each deploy of the server updates them
/// without a new build of the app. The app signs in itself (SignIn.swift) and hands its session to the web view
/// through a one-time code (POST /auth/web-handoff). Siri, Spotlight, notifications and alarms stay native.
///
/// Page to app (web/src/native.ts), each answered: signIn, signedOut, changed, pushState, enablePush, disablePush,
/// and on the Mac dragWindow and zoomWindow, which the page sends for presses in its title bar.
/// App to page: places to open, as addresses such as "/#/task/<id>" or "/?deepthink=checkin".
@MainActor final class Shell: NSObject, ObservableObject {
    static let shared = Shell()
    weak var store: Store?
    /// Why the web app could not load, shown over it with Retry. Nil while it loads or shows.
    @Published private(set) var failure: String?
    /// True until the first page has drawn, so the window shows its own ground instead of a blank page.
    @Published private(set) var loading = true
    private(set) lazy var webView: ShellWebView = makeWebView()
    /// The server the web view shows. Another server, or signing in again, starts over.
    private var shownServer: String?
    /// A place to open once the page is ready, such as from the notification that launched the app.
    private var pending: String?
    private var ready = false
    private var signingIn = false
    private var retryTimer: Timer?
    private let network = NWPathMonitor()

    nonisolated static func taskPath(_ id: String) -> String { "/#/task/" + escape(id) }
    nonisolated static func projectPath(_ id: String) -> String { "/#/project/" + escape(id) }
    nonisolated private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? value
    }

    #if os(iOS)
    static let platform = "ios"
    /// The page draws under the status bar and lays itself out around it.
    static let top = "env(safe-area-inset-top)"
    #else
    static let platform = "macos"
    /// The page runs up under the traffic lights, which cover this much of its top.
    static let titleBarHeight: CGFloat = 28
    static let top = "\(Int(titleBarHeight))px"
    #endif

    override private init() {
        super.init()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in if self?.failure != nil { self?.retry() } }
        }
        network.start(queue: .main)
    }

    /// Shows the web app for the store's server. Calling it again for the same server does nothing.
    func show(_ store: Store) {
        self.store = store
        guard store.signedIn, shownServer != store.server else { return }
        shownServer = store.server
        ready = false
        load(pending.flatMap(address) ?? URL(string: store.server + "/"))
        pending = nil
    }

    /// Opens a place in the web app: "/#/..." moves the page there without reloading it, anything else loads.
    func open(_ path: String) {
        guard ready, let store, store.signedIn else {
            pending = path
            return
        }
        if path.hasPrefix("/#"), webView.url.map({ $0.path == "/" || $0.path.isEmpty }) ?? false {
            webView.callAsyncJavaScript("location.hash = hash", arguments: ["hash": String(path.dropFirst())],
                                        in: nil, in: .page) { _ in }
        } else {
            load(address(path))
        }
        #if os(macOS)
        NSApplication.shared.activate()
        #endif
    }

    private func address(_ path: String) -> URL? {
        guard let store, path.hasPrefix("/") else { return nil }
        return URL(string: store.server + path)
    }

    private func load(_ url: URL?) {
        guard let url else { return }
        failure = nil
        retryTimer?.invalidate()
        webView.load(URLRequest(url: url))
    }

    func retry() {
        guard let store else { return }
        let current = webView.url.flatMap { isServer($0) ? $0 : nil }
        load(current ?? URL(string: store.server + "/"))
    }

    /// The page has no session, or an expired one: give it a new one from this device's session.
    func signIn() async throws {
        guard let store, store.signedIn, !signingIn else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            load(try await store.webSignInURL())
        } catch {
            // A 401 ends this device's session, which brings back the sign-in card.
            store.report(error)
            throw APIError(message: store.message(for: error))
        }
    }

    /// Signed out or switched servers: forget the web view's session, so the next person or server starts clean.
    /// The page's own storage stays; the web app clears it when it signs out.
    func reset() {
        shownServer = nil
        ready = false
        loading = true
        failure = nil
        retryTimer?.invalidate()
        let cookies = webView.configuration.websiteDataStore.httpCookieStore
        cookies.getAllCookies { all in
            for cookie in all { cookies.delete(cookie) }
        }
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    // MARK: The web view

    private func makeWebView() -> ShellWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        configuration.applicationNameForUserAgent = "TasksApp/\(version)"
        let controller = configuration.userContentController
        controller.addUserScript(Self.bootstrap(version: version))
        controller.addScriptMessageHandler(NativeBridge(shell: self), contentWorld: .page, name: NativeBridge.name)
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif

        let webView = ShellWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isInspectable = true
        webView.allowsBackForwardNavigationGestures = false
        // The window's ground shows until the page paints, instead of a white flash in dark mode.
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #else
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        return webView
    }

    /// Runs before the page's own scripts, so the web app knows it is in the app from its first line.
    private static func bootstrap(version: String) -> WKUserScript {
        let info = ["platform": platform, "appVersion": version, "top": top]
        let json = (try? JSONSerialization.data(withJSONObject: info)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let source = """
        window.tasksNative = Object.freeze(Object.assign(\(json), {
          call: (op, body) => window.webkit.messageHandlers.\(NativeBridge.name).postMessage(Object.assign({}, body || {}, { op }))
        }));
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    func isServer(_ url: URL) -> Bool {
        guard let store, let server = URL(string: store.server) else { return false }
        return url.scheme == server.scheme && url.host == server.host && url.port == server.port
    }
    func isServer(_ origin: WKSecurityOrigin) -> Bool {
        var components = URLComponents()
        components.scheme = origin.protocol
        components.host = origin.host
        if origin.port != 0 { components.port = origin.port }
        return components.url.map(isServer) ?? false
    }

    private func showFailure(_ error: Error) {
        guard let store else { return }
        failure = store.message(for: error)
        loading = false
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.retry() }
        }
    }

    #if os(macOS)
    /// The page was pressed in its title bar, away from its controls: move the window with the mouse, as a title
    /// bar does. The page decides, because only it knows where its controls are; a native strip over the page
    /// took the clicks meant for them (the Personal and Work switch in 0.7.0).
    func dragWindow() {
        guard let event = webView.lastMouseDown, let window = webView.window, event.window === window,
              NSEvent.pressedMouseButtons & 1 == 1,
              ProcessInfo.processInfo.systemUptime - event.timestamp < 2 else { return }
        window.performDrag(with: event)
        // The drag took the release, so tell the page the button is up, or it would go on selecting as the mouse moves.
        if let release = NSEvent.mouseEvent(with: .leftMouseUp, location: window.mouseLocationOutsideOfEventStream,
                                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: 1, pressure: 0) {
            webView.mouseUp(with: release)
        }
    }

    /// A double click in the page's title bar does what the person chose in Desktop & Dock settings.
    func titleBarDoubleClicked() {
        guard let window = webView.window else { return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }
    #endif

    private func openOutside(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }
}

// MARK: - Navigation

extension Shell: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        let scheme = url.scheme?.lowercased() ?? ""
        // mailto:, pc:// references and other apps' links open in those apps.
        if !["http", "https", "about", "blob", "data"].contains(scheme) {
            openOutside(url)
            return decisionHandler(.cancel)
        }
        // A tapped link to another site opens in the browser.
        if action.navigationType == .linkActivated, scheme.hasPrefix("http"), !isServer(url) {
            openOutside(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Replaced by a newer load.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, isServer(url) else { return }
        failure = nil
        loading = false
        retryTimer?.invalidate()
        ready = true
        if let path = pending {
            pending = nil
            open(path)
        }
    }

    /// The system ended the page's process, such as to free memory in the background.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        webView.reload()
    }
}

// MARK: - Windows and permissions

extension Shell: WKUIDelegate {
    /// Links that open a new window, such as a task's links and the API docs, open in the browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { openOutside(url) }
        return nil
    }

    /// The microphone, for adding tasks by voice. Only the server's own page may ask; the system still asks
    /// the person the first time.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(isServer(origin) && type == .microphone ? .grant : .deny)
    }
}

// MARK: - What the page asks of the app

@MainActor final class NativeBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "tasksNative"
    private weak var shell: Shell?
    init(shell: Shell) { self.shell = shell }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let shell, message.frameInfo.isMainFrame, shell.isServer(message.frameInfo.securityOrigin) else {
            return replyHandler(nil, "Only the server's own page can ask this.")
        }
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            return replyHandler(nil, "Unreadable message.")
        }
        Task { @MainActor in
            do {
                replyHandler(try await self.handle(op, shell: shell), nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        }
    }

    private func handle(_ op: String, shell: Shell) async throws -> Any? {
        guard let store = shell.store else { return nil }
        let notifications = Notifications.shared
        switch op {
        case "signIn":
            try await shell.signIn()
        case "signedOut":
            await store.signOut()
        case "changed":
            store.tasksChanged()
        case "pushState":
            return await notifications.pageState()
        case "enablePush":
            try await notifications.enable()
            return await notifications.pageState()
        case "disablePush":
            try await notifications.disable()
            return await notifications.pageState()
        #if os(macOS)
        case "dragWindow":
            shell.dragWindow()
        case "zoomWindow":
            shell.titleBarDoubleClicked()
        #endif
        default:
            throw APIError(message: "This app does not know \(op).")
        }
        return nil
    }
}

// MARK: - On screen

struct ShellView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var shell = Shell.shared
    var body: some View {
        ZStack(alignment: .top) {
            Clean.page.ignoresSafeArea()
            WebViewHost(webView: shell.webView)
                .ignoresSafeArea()
                .opacity(shell.loading ? 0 : 1)
            if shell.loading && shell.failure == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let failure = shell.failure { failureCard(failure) }
        }
        .task(id: store.server) { shell.show(store) }
        .accessibilityElement(children: .contain)
    }

    private func failureCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark").font(.title2).foregroundStyle(Clean.textMuted)
            Text(message).font(.callout).foregroundStyle(Clean.text).multilineTextAlignment(.center)
                .accessibilityIdentifier("shellFailure")
            HStack(spacing: 10) {
                Button("Retry") { shell.retry() }.buttonStyle(CleanPrimaryButtonStyle())
                Button("Sign out") { Task { await store.signOut() } }.buttonStyle(CleanSecondaryButtonStyle())
            }
            .fixedSize()
        }
        .padding(28)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Clean.page)
    }
}

/// The web view, which on the Mac also keeps the last press so the page can turn it into a window drag. Nothing
/// native is drawn over the page: the page runs up under the traffic lights and handles its title bar itself.
final class ShellWebView: WKWebView {
    #if os(macOS)
    private(set) var lastMouseDown: NSEvent?
    override func mouseDown(with event: NSEvent) {
        lastMouseDown = event
        super.mouseDown(with: event)
    }
    #endif
}

#if os(iOS)
private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
