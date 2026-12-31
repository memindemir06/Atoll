import XCTest

// Never write a scripted workout to an existing handset or developer store.
#if targetEnvironment(simulator)
@MainActor
final class WorkoutUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchEnvironment["ATOLL_TEST_STORE"] = UUID().uuidString
        app.launch()
    }

    private func tap(_ label: String) {
        let button = app.buttons[label].firstMatch
        for _ in 0..<3 where !button.waitForExistence(timeout: 2) {
            app.swipeUp()
        }
        XCTAssertTrue(button.exists, "Missing \(label)")
        if !button.isHittable { app.swipeUp() }
        button.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func say(_ command: String, expect reply: String) {
        let input = app.descendants(matching: .any)["coachInput"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        input.tap()
        input.typeText(command)
        tap("Send")
        let answer = app.staticTexts.matching(NSPredicate(format: "identifier == 'coachReply' AND label CONTAINS[c] %@", reply)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5), "Expected \(reply) in reply to \(command). \(app.staticTexts.allElementsBoundByIndex.map(\.label))")
    }

    func testUnplannedWorkout() {
        capture("Home")
        tap("Type instead")
        say("Back day, starting with pulldowns", expect: "Lat Pulldown")
        say("70 for twelve", expect: "70 kg × 12")
        say("Same weight, ten", expect: "70 kg × 10")
        say("Actually, nine", expect: "70 kg × 9")
        say("Eight, last two partials", expect: "2 partial")
        say("Drop to 40 and do another eight", expect: "40 kg × 8")
        say("Give me another thirty seconds", expect: "30 seconds")
        capture("Conversation")
        tap("Done")
        capture("Workout")
        tap("Chat")
        say("Switch to cable rows", expect: "Cable Row")
        say("Twenty per side", expect: "20 kg per side")
        say("Left ten, right twelve", expect: "Right 20 kg per side")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Unfinished workout"].waitForExistence(timeout: 6))
        capture("Recovery")
        tap("Resume")
        tap("Chat")
        say("Finish workout", expect: "saved")
        tap("Done")
        XCTAssertTrue(app.staticTexts["Saved on this iPhone"].waitForExistence(timeout: 5))
        capture("Summary")
        tap("Done")
        tap("History")
        XCTAssertTrue(app.staticTexts["Sessions"].waitForExistence(timeout: 5) || app.staticTexts["SESSIONS"].exists)
        capture("History")
        app.terminate()
        app.launch()
        tap("Type instead")
        say("Back day, starting with pulldowns", expect: "Last time")
        say("What did I do last time?", expect: "70 kg × 9")
        say("Finish workout", expect: "saved")
    }

    func testPreferencesAndManual() {
        tap("Settings")
        capture("Settings")
        tap("Voice and audio")
        capture("Audio")
        app.navigationBars["Voice and audio"].buttons.element(boundBy: 0).tap()
        tap("Memory and exercise preferences")
        tap("Add memory")
        let field = app.descendants(matching: .any).matching(
            NSPredicate(format: "(elementType == %d OR elementType == %d)",
                        XCUIElement.ElementType.textField.rawValue,
                        XCUIElement.ElementType.textView.rawValue)
        ).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("Shoulder strength")
        tap("Save")
        XCTAssertTrue(app.staticTexts["Shoulder strength"].waitForExistence(timeout: 3))
        app.terminate()
        app.launch()
        tap("Type instead")
        say("What are my goals?", expect: "Shoulder strength")
        say("Start a workout", expect: "Which exercise")
        tap("Done")
        let exercise = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Choose an exercise'")).firstMatch
        XCTAssertTrue(exercise.waitForExistence(timeout: 3))
        exercise.tap()
        app.textFields["Exercise name"].tap()
        app.textFields["Exercise name"].typeText("Bent over rows")
        tap("Use this exercise")
        tap("Add set")
        capture("Set editor")
        let reps = app.textFields.matching(NSPredicate(format: "label CONTAINS 'Total reps'")).firstMatch
        XCTAssertTrue(reps.waitForExistence(timeout: 3))
        reps.tap()
        reps.typeText("8")
        tap("Save")
        tap("Chat")
        say("Make that nine reps", expect: "9 reps")
        say("Undo that", expect: "Undone")
        say("Finish workout", expect: "saved")
    }
}
#endif
