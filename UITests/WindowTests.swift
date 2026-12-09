import XCTest

@MainActor
final class WindowTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testNavigationAndLiveLanguageSwitch() {
        let app = launch()
        XCTAssertTrue(app.buttons["nav-settings"].waitForExistence(timeout: 10))
        app.buttons["nav-settings"].click()
        tryClick("language-ru", or: "Русский", in: app)
        XCTAssertTrue(app.staticTexts["Внешний вид и язык"].waitForExistence(timeout: 4))
        attachWindow(app, name: "Settings in Russian")
        for (section, heading) in [
            ("overview", "Обзор"), ("services", "Сервисы"), ("speed", "Проверка скорости"),
            ("diagnostics", "Диагностика"), ("profiles", "Профили соединений"),
            ("comparison", "Сравнение"), ("history", "История"), ("help", "Справка")
        ] {
            let button = app.buttons["nav-" + section]
            XCTAssertEqual(button.label, heading)
            button.click()
            let page = app.descendants(matching: .any)["page-" + section].firstMatch
            expectVisible(page, in: app, description: heading)
        }
        let profileControl = app.buttons["profile-control"]
        XCTAssertTrue(profileControl.waitForExistence(timeout: 5))
        profileControl.click()
        let explanation = app.descendants(matching: .any)["profile-explanation"].firstMatch
        expectVisible(explanation, in: app, description: "Active profile explanation")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(explanation.waitForNonExistence(timeout: 5))

        app.buttons["nav-settings"].click()
        tryClick("language-en", or: "English", in: app)
        XCTAssertTrue(app.staticTexts["Appearance and language"].waitForExistence(timeout: 4))
        attachWindow(app, name: "Settings in English")
    }

    func testCatalogEditorAndItsValidation() {
        let app = launch()
        app.buttons["nav-services"].click()
        app.buttons["service-add"].click()
        let name = app.textFields["service-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        app.buttons["service-save"].firstMatch.click()
        let editor = app.sheets.firstMatch
        expectVisible(text(containing: "valid HTTPS URL", in: editor), in: app, description: "Invalid service URL")
        editor.buttons["Cancel"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))

        let row = app.outlines["service-list"].descendants(matching: .outlineRow).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()

        let edit = app.buttons["service-edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        edit.click()
        let enabled = app.descendants(matching: .any)["service-enabled"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 4))
        let originalValue = String(describing: enabled.value)
        enabled.click()
        let editedValue = String(describing: enabled.value)
        XCTAssertNotEqual(originalValue, editedValue)
        app.buttons["service-save"].firstMatch.click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))

        edit.click()
        XCTAssertTrue(enabled.waitForExistence(timeout: 4))
        XCTAssertEqual(String(describing: enabled.value), editedValue)
        editor.buttons["Cancel"].click()
    }

    func testThroughputRequiresExplicitConfirmation() {
        let app = launch()
        app.buttons["nav-speed"].click()
        let start = app.buttons["speed-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        start.click()
        let prompt = app.sheets.firstMatch
        expectVisible(text(containing: "Run a bandwidth measurement?", in: prompt),
            in: app, description: "Speed test confirmation")
        prompt.buttons["Cancel"].click()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 4))
        XCTAssertTrue(start.isEnabled)
    }

    private func tryClick(_ identifier: String, or label: String, in app: XCUIApplication) {
        let exact = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if exact.exists { exact.click() }
        else { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.click() }
    }

    private func text(containing fragment: String, in root: XCUIElement) -> XCUIElement {
        root.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", fragment, fragment)).firstMatch
    }

    private func expectVisible(_ element: XCUIElement, in app: XCUIApplication, description: String) {
        guard !element.waitForExistence(timeout: 5) else { return }
        if app.windows.firstMatch.exists {
            attachWindow(app, name: description)
        }
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = description
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        XCTFail("Missing element: \(description)")
    }

    private func attachWindow(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["MLEM_UI_TESTING"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "Main window did not appear.")
        return app
    }
}
