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
            XCTAssertTrue(app.staticTexts[heading].firstMatch.exists, heading)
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
        name.click()
        name.typeText("Fixture service")
        let url = app.textFields["endpoint-url"].firstMatch
        url.click()
        url.typeText("http://example.invalid")
        app.buttons["service-save"].firstMatch.click()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "valid HTTPS URL")).firstMatch.exists)
        url.click()
        url.typeKey("a", modifierFlags: .command)
        url.typeText("https://example.invalid/endpoint")
        app.buttons["service-save"].firstMatch.click()
        let search = app.textFields["service-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.click()
        search.typeText("Fixture service")
        let hits = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Fixture service"))
        XCTAssertTrue(hits.firstMatch.exists)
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
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 12), "Main window did not appear.")
        return app
    }
}
