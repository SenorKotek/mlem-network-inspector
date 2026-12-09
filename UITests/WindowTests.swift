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
            ("comparison", "Сравнение"), ("history", "История")
        ] {
            app.buttons["nav-" + section].click()
            XCTAssertTrue(app.staticTexts[heading].firstMatch.waitForExistence(timeout: 5), heading)
        }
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
        let invalid = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "valid HTTPS URL")).firstMatch
        XCTAssertTrue(invalid.waitForExistence(timeout: 4))
        app.buttons["Cancel"].firstMatch.click()

        let search = app.textFields["service-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.click()
        search.typeText("GitHub")
        let github = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "GitHub")).firstMatch
        XCTAssertTrue(github.waitForExistence(timeout: 4))
        github.click()

        let edit = app.buttons["service-edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        edit.click()
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Fixture service")
        app.buttons["service-save"].firstMatch.click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 4))

        search.click()
        search.typeKey("a", modifierFlags: .command)
        search.typeText("Fixture service")
        let added = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Fixture service")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 4))
    }

    func testThroughputRequiresExplicitConfirmation() {
        let app = launch()
        app.buttons["nav-speed"].click()
        let start = app.buttons["speed-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        start.click()
        let prompt = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Run a bandwidth measurement?")).firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 4))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 4))
        XCTAssertTrue(start.isEnabled)
    }

    private func tryClick(_ identifier: String, or label: String, in app: XCUIApplication) {
        let exact = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if exact.exists { exact.click() }
        else { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.click() }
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
