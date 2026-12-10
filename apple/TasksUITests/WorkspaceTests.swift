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
    @MainActor func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        field.press(forDuration: 1.2)
        let selectAll = XCUIApplication().menuItems["Select All"]
        if selectAll.waitForExistence(timeout: 2) { selectAll.tap() }
        else {
            let old = field.value as? String ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }
    /// Signs the app in with a temporary local session, which `endSession` can revoke from outside the app.
    @MainActor func signedInApp(arguments: [String] = []) async throws -> XCUIApplication {
        continueAfterFailure = false
        _ = try await request("/auth/dev", method: "POST")
        let token = try XCTUnwrap(temporarySession)
        let app = XCUIApplication()
        app.launchArguments += arguments
        app.launch()
        if app.buttons["Add task"].waitForExistence(timeout: 4) {
            // A previous run left a session behind. Start from sign-in so this run uses its own.
            openSettings(app)
            app.buttons["Remove local session"].tap()
        } else if app.alerts.firstMatch.exists { app.alerts.buttons["OK"].tap() }
        let server = serverField(app)
        XCTAssertTrue(server.exists, app.debugDescription)
        replace(server, with: base)
        app.buttons["Local development"].tap()
        let tokenField = app.secureTextFields.firstMatch
        XCTAssertTrue(tokenField.waitForExistence(timeout: 3))
        tokenField.tap(); tokenField.typeText(token)
        app.buttons["Use development token"].tap()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), app.debugDescription)
        dismissSavePassword(app)
        return app
    }
    /// The simulator can offer to save the typed token as a password, covering the app. It is not part of the app.
    @MainActor func dismissSavePassword(_ app: XCUIApplication) {
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) { notNow.tap() }
    }
    /// On iPhone, search lives in its own tab.
    @MainActor func search(_ app: XCUIApplication, for text: String) {
        let tab = app.tabBars.buttons["Search"]
        if tab.exists { tab.tap() }
        let field = app.searchFields["Search tasks"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap(); field.typeText(text)
    }
    @MainActor func openSettings(_ app: XCUIApplication) {
        if !app.buttons["Settings"].exists { app.tabBars.buttons["Browse"].tap() }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Remove local session"].waitForExistence(timeout: 5), app.debugDescription)
    }
    func endSession() async throws {
        _ = try await request("/auth/logout", method: "POST")
        temporarySession = nil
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
    @MainActor func testSignOutAndRemoveSessionWorkAfterSessionEndsWithPushOn() async throws {
        // Registers this device as push-enabled, so sign-out has server cleanup to attempt.
        let push = ["-pushDevice:" + base, "device-from-an-earlier-run"]
        for button in ["Sign out", "Remove local session"] {
            let app = try await signedInApp(arguments: push)
            openSettings(app)
            try await endSession()
            app.buttons[button].tap()
            XCTAssertTrue(signInTitle(app).waitForExistence(timeout: 10), "\(button): " + app.debugDescription)
            XCTAssertFalse(app.alerts.firstMatch.exists || app.staticTexts["signInError"].exists, "\(button) should not report an error")
            app.terminate()
        }
    }
    @MainActor func testLocalWorkspaceSignInAndSignOut() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        if app.buttons["Add task"].waitForExistence(timeout: 4) {
            openSettings(app)
            app.buttons["Remove local session"].tap()
        }
        let server = serverField(app)
        XCTAssertTrue(server.exists, app.debugDescription)
        replace(server, with: base)
        // A server the card already checked keeps its options. Any other server waits for Continue.
        if app.buttons["Continue"].waitForExistence(timeout: 1) { app.buttons["Continue"].tap() }
        // The test backend has no Apple credentials, so it offers only the local workspace, as the web does.
        let local = app.buttons["Open local workspace"]
        XCTAssertTrue(local.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Apple sign-in is not configured."].exists)
        local.tap()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), app.debugDescription)
        // A local sign-in is a full session, so settings can manage sessions, and signing out revokes it.
        openSettings(app)
        app.buttons["Sign out"].tap()
        XCTAssertTrue(signInTitle(app).waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["signInError"].exists, app.debugDescription)
        XCTAssertTrue(local.waitForExistence(timeout: 10), "A saved server shows its sign-in methods right away: " + app.debugDescription)
    }
    /// Opens a task from search into the task view.
    @MainActor func openTask(_ app: XCUIApplication, _ title: String) {
        search(app, for: title)
        let row = app.buttons.containing(.staticText, identifier: title).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.textFields["Task title"].waitForExistence(timeout: 5), app.debugDescription)
    }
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
    @MainActor func testEditsSaveAsYouTypeAndKeepAnotherDevicesChange() async throws {
        let app = try await signedInApp()
        let created = try await request("/api/v1/tasks", method: "POST", body: ["title": taskTitle, "checklist": [["title": "First step", "completed": false]]]) as! [String:Any]
        let id = created["id"] as! String
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), app.debugDescription)
        openTask(app, taskTitle)
        // Another device changes the task after this one loaded it.
        _ = try await request("/api/v1/tasks/\(id)", method: "PATCH", body: ["version": 1, "priority": 2])
        let description = app.textFields["Description"]
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        description.tap(); description.typeText("Written on this device")
        try await waitForSaved(id) { $0["description"] as? String == "Written on this device" }
        let current = try await saved(id)
        let task = try XCTUnwrap(current)
        XCTAssertEqual(task["priority"] as? Int, 2, "The other device's change should stay")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Task view"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["Close task"].tap()
        XCTAssertTrue(app.textFields["Task title"].waitForNonExistence(timeout: 5), app.debugDescription)
    }
    @MainActor func testTaskInUTCShowsItsTimeZone() async throws {
        let app = try await signedInApp()
        _ = try await request("/api/v1/tasks", method: "POST", body: ["title": taskTitle, "due_date": "2099-01-01", "due_time": "09:00", "time_zone": "UTC"])
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), app.debugDescription)
        openTask(app, taskTitle)
        let zone = app.staticTexts["taskTimeZone"]
        if !zone.exists { app.swipeUp() }
        XCTAssertTrue(zone.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(zone.label, "UTC")
    }
    @MainActor func testAnotherDevicesSessionCanBeEnded() async throws {
        let app = try await signedInApp()
        // A second session, as if signed in on another device. It has its own cookie storage.
        let other = URLSession(configuration: .ephemeral)
        var login = URLRequest(url: URL(string: base + "/auth/dev")!)
        login.httpMethod = "POST"
        login.setValue("http://127.0.0.1:5173", forHTTPHeaderField: "Origin")
        _ = try await other.data(for: login)
        let profile = URL(string: base + "/api/v1/me")!
        let (_, before) = try await other.data(from: profile)
        XCTAssertEqual((before as? HTTPURLResponse)?.statusCode, 200)
        openSettings(app)
        let end = app.buttons["End session"].firstMatch
        if !end.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(end.waitForExistence(timeout: 5), app.debugDescription)
        end.tap()
        let after = expectation(description: "The other session ends")
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(500))
            let (_, response) = try await other.data(from: profile)
            if (response as? HTTPURLResponse)?.statusCode == 401 { after.fulfill(); break }
        }
        await fulfillment(of: [after], timeout: 1)
        // Settings scrolled down to the device list; the account section is at the top.
        if !app.buttons["Remove local session"].exists { app.swipeDown() }
        XCTAssertTrue(app.buttons["Remove local session"].waitForExistence(timeout: 5), "This device stays signed in")
    }
    @MainActor func testSelectSeveralTasksAndChangeThemTogether() async throws {
        let app = try await signedInApp()
        var ids: [String: String] = [:]
        // Due today, so they show in Today without searching. Searching hides the navigation bar.
        let today = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        for letter in ["A", "B", "C"] {
            let created = try await request("/api/v1/tasks", method: "POST", body: ["title": "\(taskTitle) \(letter)", "priority": 4, "due_date": today]) as! [String:Any]
            ids[letter] = created["id"] as? String
        }
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(taskTitle) C")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        // Phones have no modifier keys, so selecting starts from the More menu.
        XCTAssertTrue(app.buttons["More"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["More"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Select tasks"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Select tasks"].tap()
        app.buttons["Select \(taskTitle) A"].tap()
        app.buttons["Select \(taskTitle) B"].tap()
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Select \(taskTitle) A"].isSelected)
        app.buttons["Priority"].tap()
        XCTAssertTrue(app.buttons["Urgent"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Urgent"].tap()
        var priorities: [String: Int] = [:]
        for _ in 0..<10 {
            let tasks = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
            for task in tasks { if let id = task["id"] as? String { priorities[id] = task["priority"] as? Int } }
            if priorities[ids["B"]!] == 1 { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertEqual(priorities[ids["A"]!], 1)
        XCTAssertEqual(priorities[ids["B"]!], 1)
        XCTAssertEqual(priorities[ids["C"]!], 4, "Unselected tasks keep their priority")
        // The selection survives the change, so it can be deleted next.
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Delete"].tap()
        let confirm = app.buttons["Delete 2 tasks"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["2 selected"].waitForNonExistence(timeout: 10), "Selection ends when its tasks are gone: " + app.debugDescription)
        let remaining = (try await request("/api/v1/tasks?limit=200") as! [[String:Any]]).compactMap { $0["id"] as? String }
        XCTAssertFalse(remaining.contains(ids["A"]!))
        XCTAssertFalse(remaining.contains(ids["B"]!))
        XCTAssertTrue(remaining.contains(ids["C"]!))
        // A task's own menu can start a selection too.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(taskTitle) C")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Select"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Select"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForExistence(timeout: 5), app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "iOS selection"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["1 selected"].waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Complete \(taskTitle) C"].exists, app.debugDescription)
    }
    /// A list from the Lists section, with a heading and an item that stays in view when checked until Uncheck all.
    @MainActor func testListKeepsCheckedItemsUntilUncheckAll() async throws {
        let app = try await signedInApp()
        let listName = "\(taskTitle) packing"
        let item = "\(taskTitle) socks"
        // On iPhone the sidebar is the Browse tab.
        if app.tabBars.buttons["Browse"].exists { app.tabBars.buttons["Browse"].tap() }
        let addList = app.buttons["Add list"]
        if !addList.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(addList.waitForExistence(timeout: 5), app.debugDescription)
        addList.tap()
        let name = app.textFields["List name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        name.tap(); name.typeText(listName)
        // An icon in place of the pie. The pie stays beside the item count on the list's page.
        let suitcase = app.buttons["project-icon-suitcase"]
        XCTAssertTrue(suitcase.waitForExistence(timeout: 5), app.debugDescription)
        suitcase.tap()
        app.buttons["Save list"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10), app.debugDescription)
        let projects = try await request("/api/v1/projects") as! [[String: Any]]
        let list = try XCTUnwrap(projects.first { $0["name"] as? String == listName }, "The list was not created")
        let listID = try XCTUnwrap(list["id"] as? String)
        XCTAssertEqual(list["kind"] as? String, "list")
        XCTAssertEqual(list["icon"] as? String, "suitcase")

        // Open it from the Lists section.
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", listName)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let addHeading = app.buttons["Add heading"].firstMatch
        XCTAssertTrue(addHeading.waitForExistence(timeout: 5), app.debugDescription)
        addHeading.tap()
        let headingField = app.alerts.textFields.firstMatch
        XCTAssertTrue(headingField.waitForExistence(timeout: 5), app.debugDescription)
        headingField.tap(); headingField.typeText("Clothes")
        app.alerts.buttons["Add"].tap()
        XCTAssertTrue(app.staticTexts["Clothes"].waitForExistence(timeout: 10), app.debugDescription)
        let headings = ((try await request("/api/v1/projects") as! [[String: Any]]).first { $0["id"] as? String == listID }?["headings"] as? [[String: Any]]) ?? []
        let headingID = try XCTUnwrap(headings.first { $0["name"] as? String == "Clothes" }?["id"] as? String)

        // Each heading has its own add row, which files the item under it.
        app.buttons["Add item to Clothes"].tap()
        let title = app.textViews["composerTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        title.tap(); title.typeText(item)
        app.buttons["composerSubmit"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        let saved = try await task(titled: item)
        let created = try XCTUnwrap(saved, "The item was not saved")
        let id = try XCTUnwrap(created["id"] as? String)
        XCTAssertEqual(created["project_id"] as? String, listID)
        XCTAssertEqual(created["heading_id"] as? String, headingID)

        // Checked items stay in view in a list.
        let complete = app.buttons["Complete \(item)"]
        XCTAssertTrue(complete.waitForExistence(timeout: 10), app.debugDescription)
        complete.tap()
        try await waitForSaved(id) { $0["completed"] as? Bool == true }
        XCTAssertTrue(app.buttons["Restore \(item)"].waitForExistence(timeout: 10), "A checked item should stay in the list: " + app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "iOS list"; screenshot.lifetime = .keepAlways; add(screenshot)

        // Uncheck all, from the page's menu.
        app.buttons["More"].firstMatch.tap()
        let uncheck = app.buttons["Uncheck all"]
        XCTAssertTrue(uncheck.waitForExistence(timeout: 5), app.debugDescription)
        uncheck.tap()
        try await waitForSaved(id) { $0["completed"] as? Bool == false }
        XCTAssertTrue(app.buttons["Complete \(item)"].waitForExistence(timeout: 10), app.debugDescription)
        _ = try await request("/api/v1/projects/\(listID)", method: "DELETE")
    }
    /// The stub stands in for the microphone, the speech model and the server's model key. Saving is real.
    @MainActor func testVoiceDraftsAreReviewedBeforeAdding() async throws {
        let app = try await signedInApp(arguments: ["-voice-stub"])
        let voice = app.buttons["Add by voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5), app.debugDescription)
        voice.tap()
        XCTAssertTrue(app.staticTexts["Live transcript"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Stop"].tap()
        let titles = app.textFields.matching(identifier: "Draft title")
        XCTAssertTrue(titles.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(titles.count, 2)
        XCTAssertTrue(app.textViews["Transcript"].exists, app.debugDescription)
        replace(titles.element(boundBy: 0), with: taskTitle)
        app.buttons["Leave out Buy stamps"].tap()
        let review = XCTAttachment(screenshot: app.screenshot())
        review.name = "Voice review"; review.lifetime = .keepAlways; add(review)
        let add = app.buttons["Add 1 task"]
        XCTAssertTrue(add.waitForExistence(timeout: 3), app.debugDescription)
        add.tap()
        XCTAssertTrue(titles.firstMatch.waitForNonExistence(timeout: 10), app.debugDescription)
        let tasks = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
        let task = try XCTUnwrap(tasks.first { $0["title"] as? String == taskTitle })
        XCTAssertNotNil(task["due_date"] as? String)
        XCTAssertFalse(tasks.contains { $0["title"] as? String == "Buy stamps" })
        let row = app.buttons.containing(.staticText, identifier: taskTitle).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "The added task should show without a manual refresh")
    }
    @MainActor func testQuickEntryAndPersistence() async throws {
        continueAfterFailure = false
        _ = try await request("/auth/dev", method: "POST")
        let token = try XCTUnwrap(temporarySession)
        let app = XCUIApplication()
        app.launch()
        if app.alerts.firstMatch.waitForExistence(timeout: 2) { app.alerts.buttons["OK"].tap() }
        let server = serverField(app)
        XCTAssertTrue(server.exists, app.debugDescription)
        replace(server, with: base)
        app.buttons["Local development"].tap()
        let tokenField = app.secureTextFields.firstMatch
        XCTAssertTrue(tokenField.waitForExistence(timeout: 3))
        tokenField.tap(); tokenField.typeText(token)
        app.buttons["Use development token"].tap()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), app.debugDescription)
        dismissSavePassword(app)
        // Today has the toolbar button and the list's own "Add task" row; either opens the composer.
        app.buttons["Add task"].firstMatch.tap()
        let field = app.textViews["composerTitle"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText(taskTitle + " Friday afternoon")
        // The words read from the name are highlighted, and the name is saved without them.
        XCTAssertTrue(app.buttons["composerKeepText"].waitForExistence(timeout: 10), app.debugDescription)
        let composer = XCTAttachment(screenshot: app.screenshot())
        composer.name = "Composer with detected details"
        composer.lifetime = .keepAlways
        add(composer)
        app.buttons["composerSubmit"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        let tasks = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
        let task = try XCTUnwrap(tasks.first { $0["title"] as? String == taskTitle })
        XCTAssertEqual(task["due_time"] as? String, "15:00")
        XCTAssertEqual(task["reminder_minutes"] as? Int, 0)
        XCTAssertNotNil(task["due_date"] as? String)
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 15), "Session should survive relaunch")
        search(app, for: taskTitle)
        let row = app.buttons.containing(.staticText, identifier: taskTitle).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.textFields["Task title"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.textFields["Task title"].value as? String, taskTitle)
        let description = app.textFields["Description"]
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        description.tap(); description.typeText("Edited on iPhone")
        // The details follow the content on a phone.
        let reminder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reminder")).firstMatch
        if !reminder.isHittable { app.swipeUp() }
        XCTAssertTrue(reminder.waitForExistence(timeout: 5), app.debugDescription)
        reminder.tap()
        app.buttons["15 minutes before"].tap()
        let details = XCTAttachment(screenshot: app.screenshot())
        details.name = "Task view details"; details.lifetime = .keepAlways; add(details)
        app.buttons["Close task"].tap()
        XCTAssertTrue(app.textFields["Task title"].waitForNonExistence(timeout: 10), app.debugDescription)
        try await waitForSaved(task["id"] as! String) { $0["description"] as? String == "Edited on iPhone" && $0["reminder_minutes"] as? Int == 15 }
        let afterEdit = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
        let edited = try XCTUnwrap(afterEdit.first { $0["id"] as? String == task["id"] as? String })
        XCTAssertEqual(edited["description"] as? String, "Edited on iPhone")
        XCTAssertEqual(edited["reminder_minutes"] as? Int, 15)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "iOS workspace"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["Complete \(taskTitle)"].tap()
        XCTAssertTrue(app.buttons["Restore \(taskTitle)"].waitForExistence(timeout: 10))
        let afterCompletion = try await request("/api/v1/tasks?limit=200") as! [[String:Any]]
        let completed = try XCTUnwrap(afterCompletion.first { $0["id"] as? String == task["id"] as? String })
        XCTAssertEqual(completed["completed"] as? Bool, true)
        if app.buttons["close"].exists { app.buttons["close"].tap() }
        app.tabBars.buttons["Browse"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Settings"].tap()
        app.buttons["Enable notifications"].tap()
        XCTAssertTrue(app.alerts.staticTexts["Apple push needs to be configured on the server."].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        // Notification preferences are saved on the server for every device.
        // The morning summary is now the Daily check-in: one notification, one time.
        let summary = app.switches.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dailyCheckin", "Daily check-in")).firstMatch
        if !summary.isHittable { app.swipeUp() }
        XCTAssertTrue(summary.waitForExistence(timeout: 5), app.debugDescription)
        let summarySwitch = summary.switches.firstMatch
        (summarySwitch.exists ? summarySwitch : summary).tap()
        // The check-in section grew (time, Start checks, Stuck, Almost done), so the picker may start below the fold.
        let overdue = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Overdue follow-up")).firstMatch
        for _ in 0..<3 where !overdue.exists { app.swipeUp() }
        XCTAssertTrue(overdue.waitForExistence(timeout: 5), app.debugDescription)
        var saved: [String: Any] = [:]
        for _ in 0..<10 {
            saved = try await request("/api/v1/notifications/settings") as! [String: Any]
            if saved["summary_time"] as? String != nil { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertEqual(saved["summary_time"] as? String, "08:00")
        let remove = app.buttons["Remove local session"]
        for _ in 0..<3 where !remove.exists || !remove.isHittable { app.swipeDown() }
        remove.tap()
        XCTAssertTrue(signInTitle(app).waitForExistence(timeout: 5))
    }
    /// Deep think in the everyday views: a goal's next step leads Today with its goal line, waiting tasks stay out of Today,
    /// and completing the step says what moved and what is next.
    @MainActor func testGoalNextStepLeadsTodayAndCompletionSaysWhatIsNext() async throws {
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        _ = try await request("/auth/dev", method: "POST")
        let before = (try? await request("/api/v1/planning/settings") as? [String: Any])?["phase"] as? Int ?? 0
        _ = try await request("/api/v1/planning/settings", method: "PUT", body: ["phase": 2])
        // Put the phase back even when an assertion stops the test. tearDown deletes the test's tasks.
        addTeardownBlock { _ = try? await self.request("/api/v1/planning/settings", method: "PUT", body: ["phase": before]) }
        let goalName = "\(taskTitle) goal"
        let project = try await request("/api/v1/projects", method: "POST", body: ["name": goalName, "color": "#2563eb", "space": "personal"]) as! [String: Any]
        let projectID = try XCTUnwrap(project["id"] as? String)
        addTeardownBlock { _ = try? await self.request("/api/v1/projects/\(projectID)", method: "DELETE") }
        let step = try await request("/api/v1/tasks", method: "POST", body: ["title": "\(taskTitle) draft the outline", "project_id": projectID]) as! [String: Any]
        let final = try await request("/api/v1/tasks", method: "POST", body: ["title": "\(taskTitle) send the report", "project_id": projectID]) as! [String: Any]
        _ = try await request("/api/v1/tasks", method: "POST", body: ["title": "\(taskTitle) hear back", "due_date": today, "labels": ["waiting"], "space": "personal"])
        _ = try await request("/api/v1/projects/\(projectID)", method: "PATCH", body: [
            "state": "active", "outcome": "The report is sent", "why": "So the client can decide", "final_task_id": final["id"] as! String, "next_task_id": step["id"] as! String])
        // The app signs in with a session of its own.
        _ = try await request("/auth/logout", method: "POST")
        let app = try await signedInApp()
        if app.buttons["Personal"].exists { app.buttons["Personal"].tap() }
        if app.tabBars.buttons["Today"].exists { app.tabBars.buttons["Today"].tap() }

        XCTAssertTrue(app.staticTexts["Next steps"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Complete \(taskTitle) draft the outline"].exists, app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Goal \(goalName), So the client can decide")).firstMatch.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Complete \(taskTitle) hear back"].exists, "A waiting task should stay out of Today")
        XCTAssertTrue(app.buttons["waiting-in-today"].exists, app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Next steps in Today"; screenshot.lifetime = .keepAlways; add(screenshot)

        app.buttons["Complete \(taskTitle) draft the outline"].tap()
        let line = app.staticTexts["\(goalName): 1 of 2 done. Next: \(taskTitle) send the report"]
        XCTAssertTrue(line.waitForExistence(timeout: 10), app.debugDescription)
        // The final task is now the next step.
        XCTAssertTrue(app.buttons["Complete \(taskTitle) send the report"].waitForExistence(timeout: 10), app.debugDescription)

    }

    /// Deep think against the in-app stub (the conversation server is separate work): a plan from a project,
    /// then unstick from a stuck task's detail. Screenshots are attached; TASKS_TEST_APPEARANCE=dark takes them dark.
    @MainActor func testDeepThinkPlanFromProjectAndUnstickFromTask() async throws {
        let calendar = Calendar.current
        func day(_ offset: Int) -> String {
            ISO8601DateFormatter.string(from: calendar.date(byAdding: .day, value: offset, to: Date())!, timeZone: .current, formatOptions: [.withFullDate])
        }
        _ = try await request("/auth/dev", method: "POST")
        let projectName = "\(taskTitle) taxes"
        let project = try await request("/api/v1/projects", method: "POST", body: ["name": projectName, "color": "#2563eb", "space": "personal"]) as! [String: Any]
        let projectID = try XCTUnwrap(project["id"] as? String)
        addTeardownBlock { _ = try? await self.request("/api/v1/projects/\(projectID)", method: "DELETE") }
        _ = try await request("/api/v1/tasks", method: "POST", body: ["title": "\(taskTitle) find last year's return", "project_id": projectID])
        // Pushed back three times: each move of the due date to a later day counts.
        var stuck = try await request("/api/v1/tasks", method: "POST", body: ["title": "\(taskTitle) call the accountant", "project_id": projectID, "due_date": day(0)]) as! [String: Any]
        for offset in 1...3 {
            stuck = try await request("/api/v1/tasks/\(stuck["id"] as! String)", method: "PATCH", body: ["due_date": day(offset), "version": stuck["version"] as! Int]) as! [String: Any]
        }
        _ = try await request("/auth/logout", method: "POST")
        let appearance = ProcessInfo.processInfo.environment["TASKS_TEST_APPEARANCE"] ?? "light"
        // Flags go last: a flag followed by another argument takes that argument as its value.
        let app = try await signedInApp(arguments: ["-appearance", appearance, "-deep-think-stub", "YES"])
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "\(name) (\(appearance))"; attachment.lifetime = .keepAlways; add(attachment)
        }
        if app.buttons["Personal"].exists { app.buttons["Personal"].tap() }
        if app.tabBars.buttons["Browse"].exists { app.tabBars.buttons["Browse"].tap() }
        let row = app.staticTexts[projectName]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.staticTexts["Pushed 3 times"].waitForExistence(timeout: 10), app.debugDescription)
        shot("Project with a stuck task")

        // Plan conversation from the project toolbar.
        let open = app.buttons["project-deep-think"]
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        open.tap()
        XCTAssertTrue(app.staticTexts["What will be true when this is finished?"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The plan appears here as you talk."].exists || app.buttons["Plan"].exists, app.debugDescription)
        // A vertical TextField reports itself as a text field or a text view depending on the OS, so match any type.
        let input = app.descendants(matching: .any).matching(identifier: "deep-think-input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), app.debugDescription)
        input.tap(); input.typeText("The return is filed")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.otherElements["typing-indicator"].waitForExistence(timeout: 3) || app.staticTexts["typing-indicator"].exists || app.buttons["Want to"].exists)
        XCTAssertTrue(app.buttons["Want to"].waitForExistence(timeout: 10), app.debugDescription)
        shot("Deep think quick replies")
        app.buttons["Want to"].tap()
        XCTAssertTrue(app.buttons["7 of 10"].waitForExistence(timeout: 10), app.debugDescription)
        shot("Deep think confidence")
        app.buttons["7 of 10"].tap()
        XCTAssertTrue(app.buttons["Not enough time"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Not enough time"].tap()
        XCTAssertTrue(app.buttons["Looks right"].waitForExistence(timeout: 10), app.debugDescription)
        shot("Deep think plan proposed")

        // The Plan: final task, three steps, two milestones; four tasks to add.
        let planTab = app.buttons["Plan (4)"]
        if planTab.exists { planTab.tap() }
        // The first step's quiet line: Next, its cue and the effort guess, whose spaces do not break.
        let nextLine = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label MATCHES %@", "Next", ".*about.20.min.\\(guess\\)$")).firstMatch
        XCTAssertTrue(nextLine.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["New goal in Personal"].exists || app.staticTexts["Adds to \(projectName)"].exists, app.debugDescription)
        shot("Deep think plan")
        app.buttons["Leave out Download the bank statements"].tap()
        XCTAssertTrue(app.buttons["Add 3 tasks"].waitForExistence(timeout: 3), app.debugDescription)
        app.buttons["Add 3 tasks"].tap()
        XCTAssertTrue(app.staticTexts["\(projectName): goal set"].waitForExistence(timeout: 10), app.debugDescription)
        // Added items stay in the Plan, and the conversation stays open with a closing message.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Added")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        if app.buttons["Conversation"].exists { app.buttons["Conversation"].tap() }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The tasks are in")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        shot("Deep think plan added")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Resume deep think"].waitForExistence(timeout: 10), app.debugDescription)

        // Unstick from the chip on the stuck task's row.
        let chip = app.staticTexts["Pushed 3 times"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), app.debugDescription)
        chip.tap()
        XCTAssertTrue(app.staticTexts["This has moved 3 times. What's the hard part?"].waitForExistence(timeout: 10), app.debugDescription)
        shot("Unstick")
        app.buttons["Not sure what to say"].tap()
        XCTAssertTrue(app.buttons["copy-draft"].waitForExistence(timeout: 10), app.debugDescription)
        shot("Unstick drafted message")
        app.buttons["Close"].tap()

        // The task detail's Stuck line resumes the same conversation.
        // The title, not the row's center: the center is close enough to the chip to reopen the conversation.
        let task = app.staticTexts["\(taskTitle) call the accountant"].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5), app.debugDescription)
        task.tap()
        let talk = app.buttons["talk-it-through"]
        XCTAssertTrue(talk.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.switches["waitingToggle"].exists, app.debugDescription)
        shot("Task detail stuck line")
        talk.tap()
        XCTAssertTrue(app.buttons["copy-draft"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Close"].tap()
    }
}
