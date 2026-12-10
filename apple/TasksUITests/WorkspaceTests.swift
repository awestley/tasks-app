import XCTest

final class WorkspaceTests: XCTestCase {
    let base = ProcessInfo.processInfo.environment["TASKS_TEST_BASE"] ?? "http://127.0.0.1:8002"
    let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()
    var temporarySession: String?
    let taskTitle = "iOS UI test " + UUID().uuidString.prefix(8)

    func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Any {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        request.setValue("http://127.0.0.1:5173", forHTTPHeaderField: "Origin")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw NSError(domain: "LocalTestBackend", code: 1)
        }
        if path == "/auth/dev" {
            let headers = response.allHeaderFields.reduce(into: [String:String]()) { $0[String(describing:$1.key)] = String(describing:$1.value) }
            temporarySession = HTTPCookie.cookies(withResponseHeaderFields: headers, for: URL(string:base)!).first(where: { $0.name == "tasks_session" })?.value
        }
        return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data)
    }
    override func tearDown() async throws {
        // Revoke the temporary login even when a UI assertion fails. Never create a persistent API token.
        if temporarySession != nil {
            do {
                let tasks = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
                for task in tasks where (task["title"] as? String)?.hasPrefix(taskTitle) == true {
                    _ = try await request("/api/v1/tasks/\(task["id"] as! String)?version=\(task["version"] as! Int)", method:"DELETE")
                }
            } catch { XCTFail("Could not clean up the temporary test task") }
            _ = try await request("/auth/logout", method:"POST")
        }
        try await super.tearDown()
    }
    /// The sign-in screen shows the server as one line with Change until it needs editing. Opens the field.
    @MainActor func serverField(_ app: XCUIApplication, timeout: TimeInterval = 8) -> XCUIElement {
        let field = app.textFields["Your server URL"]
        let change = app.buttons["Change server"]
        let deadline = Date().addingTimeInterval(timeout)
        while !field.exists, Date() < deadline {
            if change.exists, change.isHittable { change.tap() }
            _ = field.waitForExistence(timeout: 0.5)
        }
        return field
    }
    /// The sign-in screen's heading, which shows whether or not the server field is open.
    @MainActor func signInTitle(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["signInTitle"] }
    /// Clears the field from its end and types the text. Select All from the edit menu left part of a long address
    /// behind on a new simulator (the hosted server's ".app"), so this deletes the old text instead.
    @MainActor func replace(_ field: XCUIElement, with text: String) {
        for _ in 0..<3 {
            let old = field.value as? String ?? ""
            if old.isEmpty || old == field.placeholderValue { break }
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }
    /// Signs the test in with a temporary local session for its own requests, and the app in to the same local
    /// workspace with its own button. Waits for the web app, which the app then shows with the app's session.
    @MainActor func signedInApp(arguments: [String] = []) async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await request("/auth/dev", method: "POST")
        let app = XCUIApplication()
        // Starts from sign-in, so this run uses its own session.
        app.launchArguments += ["-sign-out"] + arguments
        app.launch()
        let server = serverField(app)
        XCTAssertTrue(server.exists, app.debugDescription)
        replace(server, with: base)
        // A server the card already checked keeps its options. Any other server waits for Continue.
        if app.buttons["Continue"].waitForExistence(timeout: 1) { continueButton(app)?.tap() }
        // The test backend has no Apple credentials, so it offers only the local workspace, as the web does.
        let local = app.buttons["Open local workspace"]
        XCTAssertTrue(local.waitForExistence(timeout: 8), app.debugDescription)
        local.tap()
        XCTAssertTrue(tabBar(app).waitForExistence(timeout: 20), app.debugDescription)
        return app
    }
    /// The card's Continue button. While the server field has focus, the keyboard's return key reads Continue too.
    @MainActor func continueButton(_ app: XCUIApplication) -> XCUIElement? {
        let keyboard = app.keyboards.firstMatch
        let keys = keyboard.exists ? keyboard.frame : .null
        return app.buttons.matching(identifier: "Continue").allElementsBoundByIndex.first { !keys.intersects($0.frame) }
    }
    /// The web app's tab bar, drawn by the page. WebKit adds the role to its label: "Views, navigation".
    @MainActor func tabBar(_ app: XCUIApplication) -> XCUIElement {
        app.webViews.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", "Views")).firstMatch
    }
    /// Text in the web app. A task row reads as one button, such as "Title # Inbox", so this matches part of a label.
    @MainActor func webText(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    /// The simulator can offer to save the typed token as a password, covering the app. It is not part of the app.
    @MainActor func dismissSavePassword(_ app: XCUIApplication) {
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) { notNow.tap() }
    }
    /// Ends the app's session from outside it, as signing it out on another device does.
    func endSession() async throws {
        let sessions = try await request("/api/v1/sessions") as! [[String: Any]]
        for session in sessions where session["kind"] as? String == "native" {
            _ = try await request("/api/v1/sessions/\(session["id"] as! String)", method: "DELETE")
        }
    }
    func today() -> String { Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)) }
    func saved(_ id: String) async throws -> [String:Any]? {
        let tasks = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
        return tasks.first { $0["id"] as? String == id }
    }
    /// Waits for the server to hold a value the app saved on its own.
    func waitForSaved(_ id: String, _ check: @escaping ([String:Any]) -> Bool) async throws {
        for _ in 0..<20 {
            let task = try await saved(id)
            if let task, check(task) { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("The change was not saved")
    }
    /// The app shows the server's web app signed in with the app's own session, and follows changes made elsewhere.
    @MainActor func testWebAppShowsAndFollowsChanges() async throws {
        let app = try await signedInApp()
        _ = try await request("/api/v1/tasks", method: "POST", body: ["title": taskTitle, "due_date": today()])
        XCTAssertTrue(webText(app, taskTitle).waitForExistence(timeout: 15), app.debugDescription)
    }
    /// Siri's Open Task, a notification or Spotlight opens the task in the web app.
    @MainActor func testOpeningATaskFromOutsideShowsIt() async throws {
        // The test's own session, to create the task before the app signs in.
        _ = try await request("/auth/dev", method: "POST")
        let created = try await request("/api/v1/tasks", method: "POST", body: ["title": taskTitle, "description": "Opened from outside"]) as! [String: Any]
        let id = try XCTUnwrap(created["id"] as? String)
        let app = try await signedInApp()
        app.terminate()
        // Without -sign-out this time, so the app opens the task signed in.
        app.launchArguments = ["-open-path", "/#/task/" + id]
        app.launch()
        XCTAssertTrue(webText(app, "Opened from outside").waitForExistence(timeout: 20), app.debugDescription)
    }
    /// The Personal and Work switch on Browse changes the space, tapped where a person taps it. In the 0.7.0 Mac app
    /// it did nothing; this keeps the iPhone honest the same way.
    @MainActor func testSpaceSwitchChangesSpace() async throws {
        let app = try await signedInApp()
        let browse = tabBar(app).buttons.matching(NSPredicate(format: "label CONTAINS %@", "Browse")).firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 5), app.debugDescription)
        browse.tap()
        let personal = radio(app, "Personal"), work = radio(app, "Work")
        XCTAssertTrue(work.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(isOn(personal), app.debugDescription)
        work.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil { self.isOn(work) && !self.isOn(personal) }, "Tapping Work did not switch spaces")
        personal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil { self.isOn(personal) && !self.isOn(work) }, "Tapping Personal did not switch back")
    }
    /// A choice in the page's Personal and Work switch. WebKit on iOS reports the radios as plain elements with a
    /// value of 1 or 0, so this finds them by label inside the Space group rather than as radio buttons.
    @MainActor func radio(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.webViews.otherElements["Space"].descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", name)).firstMatch
    }
    /// Whether a radio button is on. WebKit reports it as 1 or 0.
    @MainActor func isOn(_ element: XCUIElement) -> Bool {
        switch element.value {
        case let number as NSNumber: return number.boolValue
        case let text as String: return text == "1" || text.lowercased() == "true"
        default: return element.isSelected
        }
    }
    @MainActor func waitUntil(_ timeout: TimeInterval = 5, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if check() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return check()
    }
    @MainActor func testEndedSessionReturnsToSignInOnActivation() async throws {
        let app = try await signedInApp()
        try await endSession()
        XCUIDevice.shared.press(.home)
        app.activate()
        // Sign-in errors appear on the sign-in card, beside the server they concern.
        XCTAssertTrue(app.staticTexts["Your session has ended. Sign in again."].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(signInTitle(app).exists)
    }
}
