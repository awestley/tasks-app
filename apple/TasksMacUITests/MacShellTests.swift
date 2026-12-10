import XCTest

/// The Mac app shows the server's web app under its traffic lights (Shell.swift). These tests click the page the
/// way a person does, at the middle of each control through the window, so anything native drawn over the page
/// fails them. In 0.7.0 a window-drag strip sat over the top of the sidebar and the Work switch did nothing.
/// Run with scripts/test-macos.sh, which starts a separate backend and database.
final class MacShellTests: XCTestCase {
    let base = ProcessInfo.processInfo.environment["TASKS_TEST_BASE"] ?? "http://127.0.0.1:8002"
    let taskTitle = "Mac UI test " + UUID().uuidString.prefix(8)
    var cookie: String?

    // MARK: The test's own session, for setting up and checking data

    func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Any {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        request.setValue(base, forHTTPHeaderField: "Origin")
        if let cookie { request.setValue("tasks_session=" + cookie, forHTTPHeaderField: "Cookie") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw NSError(domain: "LocalTestBackend", code: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        if path == "/auth/dev" {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { $0[String(describing: $1.key)] = String(describing: $1.value) }
            cookie = HTTPCookie.cookies(withResponseHeaderFields: headers, for: URL(string: base)!)
                .first { $0.name == "tasks_session" }?.value
        }
        return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data)
    }
    func tasks() async throws -> [[String: Any]] {
        try await request("/api/v1/tasks?limit=200") as! [[String: Any]]
    }
    override func tearDown() async throws {
        if cookie != nil {
            for task in try await tasks() where (task["title"] as? String)?.hasPrefix(taskTitle) == true {
                _ = try? await request("/api/v1/tasks/\(task["id"] as! String)?version=\(task["version"] as! Int)", method: "DELETE")
            }
            _ = try? await request("/auth/logout", method: "POST")
        }
        try await super.tearDown()
    }

    // MARK: The app

    /// Signs the app in to the test backend's local workspace from its own sign-in card, and waits for the web app.
    @MainActor func signedInApp() async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await request("/auth/dev", method: "POST")
        let app = XCUIApplication()
        app.launchArguments += ["-sign-out"]
        app.launch()
        app.activate()
        let field = app.textFields["Your server URL"]
        let change = app.buttons["Change server"]
        let deadline = Date().addingTimeInterval(10)
        while !field.exists, Date() < deadline {
            if change.exists { change.click() }
            _ = field.waitForExistence(timeout: 0.5)
        }
        XCTAssertTrue(field.exists, app.debugDescription)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(base + "\r")
        let local = app.buttons["Open local workspace"]
        XCTAssertTrue(local.waitForExistence(timeout: 10), app.debugDescription)
        local.click()
        XCTAssertTrue(radio(app, "Personal").waitForExistence(timeout: 30), app.debugDescription)
        return app
    }
    /// A radio button the page draws, such as the Personal and Work switch.
    @MainActor func radio(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.webViews.radioButtons.matching(NSPredicate(format: "label == %@ OR title == %@", name, name)).firstMatch
    }
    @MainActor func webButton(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.webViews.buttons.matching(NSPredicate(format: "label == %@ OR title == %@", name, name)).firstMatch
    }
    @MainActor func webText(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }
    /// Whether a radio button or checkbox is on. WebKit reports it as 1 or 0.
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
    /// Clicks the middle of an element through the window, as a person does, rather than through accessibility.
    @MainActor func clickMiddle(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    // MARK: Tests

    /// The 0.7.0 bug: clicking Work did nothing.
    @MainActor func testSpaceSwitchChangesSpace() async throws {
        let app = try await signedInApp()
        let personal = radio(app, "Personal"), work = radio(app, "Work")
        XCTAssertTrue(isOn(personal), app.debugDescription)
        clickMiddle(work)
        XCTAssertTrue(waitUntil { self.isOn(work) && !self.isOn(personal) }, "Clicking Work did not switch spaces")
        clickMiddle(personal)
        XCTAssertTrue(waitUntil { self.isOn(personal) && !self.isOn(work) }, "Clicking Personal did not switch back")
    }

    /// The sidebar button beside the traffic lights, and the one that brings the sidebar back.
    @MainActor func testSidebarButtonHidesAndShowsTheSidebar() async throws {
        let app = try await signedInApp()
        clickMiddle(webButton(app, "Hide sidebar"))
        XCTAssertTrue(waitUntil { !self.radio(app, "Work").exists }, "The sidebar did not hide")
        clickMiddle(webButton(app, "Show sidebar"))
        XCTAssertTrue(radio(app, "Work").waitForExistence(timeout: 5), "The sidebar did not come back")
    }

    /// Adding a task from the sidebar and completing it, saved on the server.
    @MainActor func testAddAndCompleteATask() async throws {
        let app = try await signedInApp()
        clickMiddle(webButton(app, "Add task"))
        let name = app.webViews.textViews.matching(NSPredicate(format: "label == 'Task name'")).firstMatch
        let field = name.waitForExistence(timeout: 5) ? name : app.webViews.textFields["Task name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.typeText(taskTitle + " today\r")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(webText(app, taskTitle).waitForExistence(timeout: 10), app.debugDescription)
        var saved: [String: Any]?
        for _ in 0..<20 where saved == nil {
            saved = try await tasks().first { $0["title"] as? String == taskTitle }
            if saved == nil { try await Task.sleep(for: .milliseconds(500)) }
        }
        XCTAssertNotNil(saved, "The new task was not saved")
        clickMiddle(webButton(app, "Complete " + taskTitle))
        var done = false
        for _ in 0..<20 where !done {
            done = try await tasks().contains { $0["title"] as? String == taskTitle && $0["completed"] as? Bool == true }
            if !done { try await Task.sleep(for: .milliseconds(500)) }
        }
        XCTAssertTrue(done, "Completing the task was not saved")
    }

    /// The empty title bar over the list still moves the window, now that the page handles it.
    @MainActor func testTitleBarMovesTheWindow() async throws {
        let app = try await signedInApp()
        let window = app.windows.firstMatch
        let before = window.frame
        // Halfway across, a few points down: the empty title bar between the sidebar and the page's buttons. A click
        // held and dragged, as with a mouse: press(forDuration:thenDragTo:) sends no mouse down to the window on the Mac.
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 12))
        start.click(forDuration: 0.3, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 40)))
        XCTAssertTrue(waitUntil { window.frame.origin != before.origin }, "Dragging the title bar did not move the window")
        // The page still takes clicks after a drag.
        clickMiddle(radio(app, "Work"))
        XCTAssertTrue(waitUntil { self.isOn(self.radio(app, "Work")) })
        clickMiddle(radio(app, "Personal"))
    }
}
