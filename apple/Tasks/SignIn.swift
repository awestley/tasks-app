import SwiftUI
import AuthenticationServices
import CryptoKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The app's own sign-in, before the web app: Sign in with Apple on iPhone and iPad, the server's web sign-in on
/// a Mac. The app then hands its session to the web app (Shell.swift), so the web app never asks.
struct RootView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if store.signedIn { ShellView() } else { LoginView() }
    }
}
struct LoginView: View {
    @EnvironmentObject var store: Store
    @State private var server = ""
    /// What `checkedServer` offers. Editing the URL hides it, so the buttons always describe the server in the field.
    @State private var config: AuthConfig?
    @State private var checkedServer: String?
    /// The server being asked right now. A newer request replaces it, so Continue always answers for the field.
    @State private var checkingServer: String?
    /// The server shows as one line with Change until the person edits it or it cannot be reached.
    @State private var editingServer = false
    /// Until the first check starts, so the server field does not flash at launch.
    @State private var launching = true
    @State private var challenge: AppleChallenge?
    @State private var loadingChallenge = false
    @FocusState private var serverFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    #if DEBUG
    @State private var developmentToken = ""
    @State private var showDevelopment = false
    #endif
    /// Whether the server in the field is being checked. A slow check of the saved server, started at launch, does
    /// not hold up Continue for an address the person has since typed.
    private var checking: Bool { checkingServer != nil && checkingServer == Store.origin(server) }
    private var methods: AuthConfig? { checkedServer == Store.origin(server) ? config : nil }
    private var showsServerField: Bool { editingServer || (methods == nil && !checking && !launching) }
    #if os(iOS)
    private let buttonHeight: CGFloat = 50
    #else
    private let buttonHeight: CGFloat = 40
    #endif
    var body: some View {
        // No scroll view: one that is still settling after the field scrolls into view swallows the next tap.
        // The heading, field and messages stay at the top, so they do not move as the keyboard and messages come and go.
        #if os(iOS)
        // iPhone: a full-screen page with the action at the bottom, where the thumb is. The keyboard lifts only the action.
        VStack(alignment: .leading, spacing: 0) {
            details.padding(.top, 56)
            Spacer(minLength: 24)
            actions
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Clean.page.ignoresSafeArea())
        .task { await start() }
        #else
        VStack(alignment: .leading, spacing: 24) {
            details
            actions
        }
        .padding(32)
        .frame(width: 380)
        .background(Clean.page, in: RoundedRectangle(cornerRadius: Clean.radiusXL, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Clean.radiusXL, style: .continuous).stroke(Clean.border))
        .shadow(color: .black.opacity(0.12), radius: 24, y: 12)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Clean.canvas)
        .task { await start() }
        #endif
    }
    private func start() async {
        // The first time, the hosted server; afterwards the saved one. Both are asked right away, so the
        // Apple button is ready without a Continue.
        server = store.serverSaved ? store.server : Store.hostedServer
        launching = false
        if store.changingServer {
            store.changingServer = false
            editingServer = true
            serverFocused = true
            return
        }
        await check()
    }
    /// The heading, the server field while it is being edited, and any message.
    private var details: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sign in")
                    #if os(iOS)
                    .font(.largeTitle.weight(.bold))
                    #else
                    .font(.title.weight(.bold))
                    #endif
                    .foregroundStyle(Clean.text)
                    .accessibilityIdentifier("signInTitle")
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.body).foregroundStyle(Clean.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsServerField { serverField }
            if let error = store.error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(error).accessibilityIdentifier("signInError").fixedSize(horizontal: false, vertical: true)
                }.font(.callout).foregroundStyle(Clean.danger)
            }
            #if DEBUG
            development
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var subtitle: String {
        if showsServerField { return "Enter the address of your server." }
        if let methods, !appleOffered(methods) { return "Apple sign-in is not configured." }
        return "Use your Apple Account to open your tasks."
    }
    private var serverField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Server").font(.subheadline.weight(.medium)).foregroundStyle(Clean.textSecondary).accessibilityHidden(true)
            TextField("Your server URL", text: $server, prompt: Text(verbatim: "https://tasks.example.com").foregroundStyle(Clean.textMuted))
                .labelsHidden()
                // Hiding the label also removes it from VoiceOver, which would then read only the example URL.
                .accessibilityLabel("Your server URL")
                .textFieldStyle(.plain)
                .foregroundStyle(Clean.text)
                .autocorrectionDisabled()
                .focused($serverFocused)
                #if os(iOS)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .submitLabel(.continue)
                #endif
                .padding(.horizontal, 12)
                .frame(minHeight: buttonHeight - 4)
                .background(Clean.subtle, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous)
                    .stroke(serverFocused ? Clean.borderControl : Clean.border))
                .onSubmit { Task { await check(fromPerson: true) } }
                .onChange(of: server) { old, _ in
                    // The first change fills in the saved server and keeps a message such as an ended session.
                    if !old.isEmpty, store.error != nil { store.error = nil }
                }
        }
    }
    /// The one button for this step, and below it the server it signs in to.
    private var actions: some View {
        VStack(spacing: 14) {
            if showsServerField || methods == nil {
                if showsServerField {
                    Button { Task { await check(fromPerson: true) } } label: {
                        Text(checking ? "Checking..." : "Continue").frame(maxWidth: .infinity, minHeight: buttonHeight)
                    }
                    .buttonStyle(SignInButtonStyle())
                    .disabled(Store.origin(server).isEmpty)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: buttonHeight)
                }
            } else if let methods {
                signInMethods(methods)
            }
            serverLine
        }
    }
    /// The host, with the port when there is one, so two servers on one machine stay distinguishable.
    private var host: String { Store.displayName(Store.origin(server)) }
    @ViewBuilder private var serverLine: some View {
        if showsServerField {
            // Back to the server that was already working, if there is one.
            if let checkedServer, config != nil, editingServer {
                Button("Cancel") {
                    server = checkedServer
                    editingServer = false
                    serverFocused = false
                    store.error = nil
                }
                .buttonStyle(.borderless).font(.subheadline.weight(.medium)).foregroundStyle(Clean.textSecondary)
                .frame(minHeight: 32)
            }
        } else {
            HStack(spacing: 6) {
                Text(host).foregroundStyle(Clean.textMuted).lineLimit(1).truncationMode(.middle)
                Button("Change") {
                    editingServer = true
                    serverFocused = true
                }
                .buttonStyle(.borderless).fontWeight(.medium).foregroundStyle(Clean.accent)
                .accessibilityLabel("Change server")
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, minHeight: 32)
            .accessibilityElement(children: .contain)
        }
    }
    #if DEBUG
    private var development: some View {
        DisclosureGroup("Local development", isExpanded: $showDevelopment) {
            VStack(alignment: .leading, spacing: 8) {
                SecureField("Personal access token from the web app", text: $developmentToken).textFieldStyle(.roundedBorder)
                Button("Use development token") {
                    store.error = nil
                    Task { await store.perform {
                        try store.connect(server: server)
                        try store.signIn(token: developmentToken)
                        developmentToken = ""
                    } }
                }.disabled(developmentToken.isEmpty || store.busy)
            }.padding(.top, 8)
        }.font(.caption).foregroundStyle(Clean.textSecondary)
    }
    #endif
    /// Matches the web sign-in: Apple when configured, the local workspace on a development server, otherwise nothing,
    /// and the subtitle says Apple sign-in is not configured.
    @ViewBuilder private func signInMethods(_ methods: AuthConfig) -> some View {
        #if os(macOS)
        if methods.apple_enabled {
            // Apple allows Sign in with Apple in a Mac app only from the Mac App Store, so this goes through the web.
            Button { Task { await signInThroughWeb() } } label: {
                Label("Sign in with Apple", systemImage: "apple.logo").frame(maxWidth: .infinity, minHeight: buttonHeight)
            }
            .buttonStyle(SignInButtonStyle()).disabled(store.busy)
        }
        #else
        if methods.appleNative {
            if let challenge {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.email, .fullName]
                    request.nonce = challenge.nonce
                } onCompletion: { result in
                    Task { await finishApple(result, challenge: challenge) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: buttonHeight).clipShape(RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous))
                // Redraws the button when the appearance changes, since its style is fixed when it is made.
                .id(colorScheme)
                .disabled(store.busy)
            } else if loadingChallenge {
                ProgressView().frame(maxWidth: .infinity, minHeight: buttonHeight)
            } else {
                Button { Task { await loadChallenge() } } label: {
                    Text("Try again").frame(maxWidth: .infinity, minHeight: buttonHeight)
                }
                .buttonStyle(SignInButtonStyle())
            }
        }
        #endif
        #if DEBUG
        if methods.dev_login {
            Button { Task { await openLocalWorkspace() } } label: {
                Text(store.busy ? "Opening..." : "Open local workspace").frame(maxWidth: .infinity, minHeight: buttonHeight)
            }
            .buttonStyle(SignInButtonStyle()).disabled(store.busy)
        }
        #endif
    }
    /// Asks the server in the field which sign-in methods it offers.
    func check(fromPerson: Bool = false) async {
        let requested = Store.origin(server)
        guard !requested.isEmpty, requested != checkingServer else { return }
        if fromPerson { store.error = nil }
        checkingServer = requested
        defer { if checkingServer == requested { checkingServer = nil } }
        do {
            try store.connect(server: requested)
            let result: AuthConfig = try await store.api.request("/auth/config")
            // The person may have typed another server while this one answered.
            guard Store.origin(server) == requested else { return }
            // Only on Continue: at launch the app is already restoring the saved session.
            if fromPerson, !store.signedIn, Keychain.read(server: requested) != nil {
                // This device is still signed in to this server, such as after a server restart.
                store.error = nil
                await store.restore()
                if store.signedIn { return }
            }
            config = result
            checkedServer = requested
            editingServer = false
            serverFocused = false
            #if os(iOS)
            if result.appleNative { await loadChallenge() }
            #endif
        } catch {
            guard Store.origin(server) == requested else { return }
            store.error = store.message(for: error)
            // Show the address, so the person can see what failed and fix it.
            editingServer = true
        }
    }
    /// A challenge is single-use and expires after ten minutes, so each Apple attempt gets a fresh one.
    func loadChallenge() async {
        let requested = store.server
        challenge = nil
        loadingChallenge = true
        defer { loadingChallenge = false }
        do {
            let result: AppleChallenge = try await store.api.request("/auth/apple/challenge", method: "POST", body: API.body(["client_id": Bundle.main.bundleIdentifier ?? ""]))
            if checkedServer == requested { challenge = result }
        } catch { store.error = store.message(for: error) }
    }
    func finishApple(_ result: Result<ASAuthorization, Error>, challenge used: AppleChallenge) async {
        if case .failure(let error) = result {
            // Closing Apple's sheet is a choice, not an error, and leaves the challenge unused.
            guard (error as? ASAuthorizationError)?.code != .canceled else { return }
            store.error = "Apple sign-in did not finish. Please try again."
            return
        }
        store.error = nil
        await store.perform {
            guard case .success(let authorization) = result,
                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.authorizationCode,
                  let code = String(data: data, encoding: .utf8) else {
                throw APIError(message: "Apple did not return an authorization code.")
            }
            try await store.signIn(code: code, challenge: used.challenge_id)
        }
        // The server consumed the challenge, so a retry needs a new one.
        if !store.signedIn { await loadChallenge() }
    }
    func openLocalWorkspace() async {
        store.error = nil
        await store.perform { try await store.signInLocally() }
    }
    private func appleOffered(_ methods: AuthConfig) -> Bool {
        #if os(macOS)
        return methods.apple_enabled
        #else
        return methods.appleNative
        #endif
    }
    #if os(macOS)
    /// Signs in through the server's web sign-in in a browser sheet. The server sends back a one-time code that
    /// only the secret kept here can redeem, so the session never passes through the browser.
    func signInThroughWeb() async {
        store.error = nil
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            store.error = "Apple sign-in did not finish. Please try again."
            return
        }
        let verifier = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let hash = SHA256.hash(data: Data(verifier.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let url = URL(string: store.server + "/auth/apple/start?app=" + hash) else { return }
        do {
            let callback = try await WebSignIn.shared.run(url: url)
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let code = items.first(where: { $0.name == "code" })?.value {
                await store.perform { try await store.signIn(handoff: code, verifier: verifier) }
            } else if items.first(where: { $0.name == "error" })?.value == "denied" {
                store.error = "This Apple account is not allowed on this server."
            } else {
                store.error = "Apple sign-in was interrupted or expired. Please try again."
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closing the sign-in window is a choice, not an error.
        } catch {
            store.error = "Apple sign-in did not finish. Please try again."
        }
    }
    #endif
}
#if os(macOS)
/// Runs one web sign-in in a browser sheet over the app's window and returns the address it ends on.
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebSignIn()
    private var session: ASWebAuthenticationSession?
    func run(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme("com.westley.tasks")) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? APIError(message: "Apple sign-in did not finish."))
                }
            }
            session.presentationContextProvider = self
            // Signs in fresh each time instead of reusing whoever is signed in to Apple in Safari.
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() {
                continuation.resume(throwing: APIError(message: "The sign-in window could not open."))
            }
        }
    }
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor() }
    }
}
#endif
