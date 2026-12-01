import XCTest

final class MemoAutosaveAlertUITests: XCTestCase {
    private let title = "Punish notes"
    private let body = "## Block\n- jab"

    @MainActor
    func test_returnToEditingRestoresRawInputAndAllowsSaving() {
        let app = launchApp()
        let alert = triggerAutosaveFailure(in: app)

        alert.buttons["Return to Editing"].tap()

        assertRestoredEditor(in: app)
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["memo.editor.body"].exists)
    }

    @MainActor
    func test_closeKeepsDraftAvailableFromListMenu() {
        let app = launchApp()
        let alert = triggerAutosaveFailure(in: app)

        alert.buttons["Close"].tap()

        let draftMenu = app.navigationBars.buttons["Memo Drafts"]
        XCTAssertTrue(draftMenu.waitForExistence(timeout: 5))
        XCTAssertFalse(alert.exists)
        XCTAssertFalse(app.textViews["memo.editor.body"].exists)
        draftMenu.tap()
        app.buttons[title].tap()
        assertRestoredEditor(in: app)
    }

    @MainActor
    private func launchApp() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-testMemoAutosaveFailure", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    @MainActor
    private func triggerAutosaveFailure(in app: XCUIApplication) -> XCUIElement {
        let compose = app.navigationBars.buttons["memo.list.compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        compose.tap()

        let titleField = app.textViews["memo.editor.title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText(title)

        let bodyField = app.textViews["memo.editor.body"]
        bodyField.tap()
        bodyField.typeText(body)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let alert = app.alerts["Could not save memo"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        return alert
    }

    @MainActor
    private func assertRestoredEditor(in app: XCUIApplication) {
        let bodyField = app.textViews["memo.editor.body"]
        XCTAssertTrue(bodyField.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["memo.editor.title"].value as? String, title)
        XCTAssertEqual(bodyField.value as? String, body)
        XCTAssertTrue(app.navigationBars.buttons["Done"].exists)
    }
}
