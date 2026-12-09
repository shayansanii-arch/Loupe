import XCTest

/// Walks through every control Shyno listed. Runs on the Simulator (fake camera photo) and on the iPhone.
final class LoupeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-uiTesting"]
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments += extra
        app.launch()
        allowCameraIfAsked()
    }

    /// On a real device the first camera use shows the system permission alert.
    private func allowCameraIfAsked() {
        addUIInterruptionMonitor(withDescription: "Camera") { alert in
            for l in ["Allow", "OK"] where alert.buttons[l].exists { alert.buttons[l].tap(); return true }
            return false
        }
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @discardableResult
    private func wait(_ id: String, _ t: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let e = el(id)
        XCTAssertTrue(e.waitForExistence(timeout: t), "\(id) did not appear", file: file, line: line)
        return e
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        // Rows of long lists only exist once scrolled to: look down, then back up.
        if !el(id).waitForExistence(timeout: 3) {
            for dir in ["up", "up", "up", "up", "down", "down", "down", "down", "down", "down"] {
                if dir == "up" { app.swipeUp() } else { app.swipeDown() }
                if el(id).waitForExistence(timeout: 1) { break }
            }
        }
        let e = wait(id, file: file, line: line)
        // The floating tab bar and camera button cover the bottom of the screen: bring low rows up first.
        if app.tabBars.firstMatch.exists, e.frame.maxY > app.windows.firstMatch.frame.maxY - 170, e.frame.height < 200 {
            app.swipeUp()
        }
        let p = NSPredicate(format: "hittable == true")
        // Long lists: scroll until the element can be tapped.
        for _ in 0..<5 where !e.isHittable {
            if XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 1.5) == .completed { break }
            app.swipeUp()
        }
        // The tap itself lets the interruption monitor answer a system alert first.
        if XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 8) != .completed {
            XCTFail("\(id) is on screen but cannot be tapped: \(e.frame)", file: file, line: line)
        }
        e.tap()
    }

    private func gone(_ id: String, _ t: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
        let p = NSPredicate(format: "exists == false")
        let r = XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: el(id))], timeout: t)
        XCTAssertEqual(r, .completed, "\(id) is still on screen", file: file, line: line)
    }

    private func assertTouchSize(_ ids: [String], min: CGFloat = 44, file: StaticString = #filePath, line: UInt = #line) {
        for id in ids {
            let f = wait(id, file: file, line: line).frame
            XCTAssertGreaterThanOrEqual(f.width + 0.5, min, "\(id) is too narrow to tap: \(f)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(f.height + 0.5, min, "\(id) is too short to tap: \(f)", file: file, line: line)
        }
    }

    private func label(_ id: String) -> String { el(id).label }

    private func waitLabel(_ id: String, contains s: String, _ t: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let p = NSPredicate(format: "label CONTAINS %@", s)
        let r = XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: el(id))], timeout: t)
        XCTAssertEqual(r, .completed, "\(id) label is “\(label(id))”, expected “\(s)”", file: file, line: line)
    }

    /// Camera → photo → corners → Next.
    private func shootPage() {
        tap("shutter")
        wait("cornersDone", 20)
        tap("cornersDone")
    }

    private func menuPick(_ menuID: String, _ item: String) {
        tap(menuID)
        let b = app.buttons[item].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5), "menu item \(item) missing")
        b.tap()
        let menuGone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: menuGone, evaluatedWith: b)], timeout: 5), .completed,
                       "menu did not close after choosing \(item)")
    }

    // MARK: - Tests

    /// X, Back and "?" on the camera all respond; every control is at least 44 pt.
    func test1_CameraExitBackHelp() {
        launch()
        assertTouchSize(["tool.scan", "tool.id", "tool.photos", "tool.files", "tool.text"], min: 56)
        assertTouchSize(["cameraButton"])

        tap("tool.scan")
        wait("shutter")
        assertTouchSize(["back", "close", "help", "flash", "edgeMode", "shutter", "cameraImport"])
        wait("cameraHint")

        tap("help")
        wait("helpDone")
        tap("helpDone")
        gone("helpDone")
        wait("shutter")

        tap("close")
        gone("shutter")
        wait("tool.scan")

        tap("cameraButton")
        wait("shutter")
        tap("back")
        gone("shutter")
        wait("tool.scan")
    }

    /// Flash has three modes and remembers the choice.
    func test2_FlashModes() {
        launch()
        tap("tool.scan")
        waitLabel("flash", contains: "Off")
        menuPick("flash", "On")
        waitLabel("flash", contains: "On")
        menuPick("flash", "Flash")
        waitLabel("flash", contains: "Flash Flash")
        tap("close")
        gone("shutter")
        tap("tool.scan")
        waitLabel("flash", contains: "Flash Flash")   // remembered
        menuPick("flash", "Off")
        waitLabel("flash", contains: "Off")
    }

    /// Auto edges, two pages (Add Page, Back from the second camera), filters, rotate, save, view, text, delete.
    func test3_MultiPageScanSaveViewDelete() {
        launch()
        tap("tool.scan")
        waitLabel("edgeMode", contains: "Auto")
        waitLabel("stepTitle", contains: "PAGE 1")
        tap("shutter")
        #if targetEnvironment(simulator)
        waitLabel("cornersSubtitle", contains: "Drag a corner", 20)   // edges of the sample page were found
        #else
        wait("cornersSubtitle", 20)   // a real photo: whatever is in front of the camera
        #endif
        assertTouchSize(["back", "close", "cornersAuto", "cornersFull", "cornersDone"])
        // Drag a corner a little (magnifier path) and put it back with Auto.
        let canvas = wait("cornerCanvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2))
            .press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25)))
        tap("cornersAuto")
        tap("cornersDone")

        waitLabel("reviewTitle", contains: "1 Page", 20)
        assertTouchSize(["close", "save", "addPage", "crop", "rotate", "deletePage"])

        // Add Page, then Back returns to the pages without adding one.
        tap("addPage")
        waitLabel("stepTitle", contains: "PAGE 2")
        wait("pagesButton")
        tap("back")
        waitLabel("reviewTitle", contains: "1 Page")

        tap("addPage")
        shootPage()
        waitLabel("reviewTitle", contains: "2 Pages", 20)
        waitLabel("pageIndicator", contains: "Page 2 of 2")

        el("filter.Original").swipeLeft()
        tap("filter.B&W")
        tap("rotate")
        // Re-crop the page and come back with Back.
        tap("crop")
        wait("cornersDone")
        tap("back")
        waitLabel("reviewTitle", contains: "2 Pages")

        tap("save")
        let field = wait("titleField")
        field.tap()
        field.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        field.typeText("Test Two Pages")
        tap("confirmSave")
        wait("toast", 20)
        gone("reviewTitle")

        let row = wait("scanRow", 10)
        XCTAssertTrue(row.label.contains("2 pages"), "row says: \(row.label)")
        row.tap()
        waitLabel("viewerPageIndicator", contains: "Page 1 of 2")
        app.swipeLeft()
        waitLabel("viewerPageIndicator", contains: "Page 2 of 2")

        tap("extractText")
        #if targetEnvironment(simulator)
        waitLabel("ocrText", contains: "Loupe", 60)
        #else
        wait("textDone", 10)
        let readDone = NSPredicate(format: "exists == false")
        _ = XCTWaiter().wait(for: [expectation(for: readDone, evaluatedWith: app.staticTexts["Reading text…"])], timeout: 60)
        #endif
        tap("textDone")

        tap("deleteScan")
        tap("confirmDeleteScan")
        wait("emptyState")
    }

    /// Manual: whole photo, corners set by hand; Cancel asks before throwing pages away.
    func test4_ManualEdgesAndDiscard() {
        launch()
        tap("tool.scan")
        menuPick("edgeMode", "Manual")
        waitLabel("edgeMode", contains: "Manual")
        tap("shutter")
        waitLabel("cornersSubtitle", contains: "Manual", 20)
        tap("cornersFull")
        tap("cornersDone")
        waitLabel("reviewTitle", contains: "1 Page", 20)
        tap("close")
        tap("discardScan")
        gone("reviewTitle")
        wait("tool.scan")

        // Retake: Back from the corners goes to the camera.
        tap("tool.scan")
        waitLabel("edgeMode", contains: "Manual")   // remembered
        tap("shutter")
        wait("cornersDone", 20)
        tap("back")
        wait("shutter")
        menuPick("edgeMode", "Auto")
        tap("close")
        tap("discardScan")
        wait("tool.scan")
    }

    /// ID card: front, back, one A4 page.
    func test5_IDCard() {
        launch()
        tap("tool.id")
        waitLabel("stepTitle", contains: "FRONT")
        shootPage()
        waitLabel("stepTitle", contains: "BACK", 20)
        // Back returns to the front's corners.
        tap("back")
        wait("cornersDone")
        tap("cornersDone")
        waitLabel("stepTitle", contains: "BACK", 20)
        shootPage()
        waitLabel("reviewTitle", contains: "1 Page", 20)
        tap("save")
        tap("confirmSave")
        let row = wait("scanRow", 20)
        XCTAssertTrue(row.label.contains("ID Card"), "row says: \(row.label)")
    }

    /// Import photos and a PDF (sample files stand in for the system pickers), text from photos, search.
    func test6_ImportsTextAndSearch() {
        launch(["-testImport"])
        tap("tool.photos")
        waitLabel("reviewTitle", contains: "2 Pages", 30)
        tap("close")
        tap("discardScan")

        tap("tool.files")
        waitLabel("reviewTitle", contains: "3 Pages", 30)
        tap("save")
        tap("confirmSave")
        let row = wait("scanRow", 20)
        XCTAssertTrue(row.label.contains("3 pages"), "row says: \(row.label)")

        tap("tool.text")
        waitLabel("ocrText", contains: "Loupe", 60)
        tap("textDone")

        // Search by recognized text (filled in the background after saving).
        let search = app.textFields["homeSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("sample page 3")
        wait("scanRow", 60)
        search.typeText("zzzz")
        wait("emptyState")
    }

    // MARK: - PDF tools

    private func saveCurrent(_ name: String) {
        tap("save")
        let field = wait("titleField")
        field.tap()
        field.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        field.typeText(name)
        tap("confirmSave")
        gone("reviewTitle", 20)
    }

    private func viewerMenu(_ item: String) {
        tap("viewerMore")
        let b = app.buttons[item].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5), "viewer menu item \(item) missing")
        b.tap()
    }

    /// Merge, reorder/delete, extract, sign, lock and compress, from Home, the viewer and the Tools page.
    func test7_PDFTools() {
        launch(["-testImport"])
        tap("tool.files")
        waitLabel("reviewTitle", contains: "3 Pages", 30)
        saveCurrent("Alpha")
        tap("tool.photos")
        waitLabel("reviewTitle", contains: "2 Pages", 30)
        saveCurrent("Beta")

        // Merge Beta then Alpha (Tools tab).
        tap("tool.all")
        tap("tools.merge")
        tap("merge.Beta")
        tap("merge.Alpha")
        let t = wait("mergeTitle")
        t.tap()
        t.typeText("Gamma")
        tap("mergeConfirm")
        waitLabel("viewerPageIndicator", contains: "of 5", 30)

        // Reorder: remove page 1, move the last page up.
        viewerMenu("Reorder Pages")
        wait("pageRow.1")
        // The red ⊖ sits at the left edge of the row.
        app.cells.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        let del = app.buttons["Delete"].firstMatch
        XCTAssertTrue(del.waitForExistence(timeout: 5))
        del.tap()
        tap("savePages")
        waitLabel("viewerPageIndicator", contains: "of 4", 30)

        // Extract two pages into a new document.
        viewerMenu("Extract Pages")
        wait("pageRow.1")
        app.cells.element(boundBy: 0).tap()
        app.cells.element(boundBy: 1).tap()
        waitLabel("extractPages", contains: "2")
        tap("extractPages")
        waitLabel("viewerPageIndicator", contains: "of 2", 30)

        // Sign page 1 with a signature drawn with a quick finger stroke (no hold first).
        viewerMenu("Sign")
        tap("newSignature")
        let pad = wait("signaturePad")
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.6))
            .press(forDuration: 0, thenDragTo: pad.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.35)))
        XCTAssertTrue(el("saveSignature").isEnabled, "a finger stroke should draw on the pad")
        tap("saveSignature")
        let sig = wait("placedSignature")
        // Move it with a finger and make it bigger with the corner handle.
        let f0 = sig.frame
        let c0 = sig.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        c0.press(forDuration: 0, thenDragTo: sig.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -80, dy: -120)))
        let f1 = el("placedSignature").frame
        XCTAssertLessThan(f1.midY, f0.midY - 60, "signature did not move")
        let handle = wait("resizeSignature")
        let h0 = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        h0.press(forDuration: 0, thenDragTo: handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 60, dy: 20)))
        XCTAssertGreaterThan(el("placedSignature").frame.width, f1.width + 40, "signature did not get bigger")
        tap("applySignature")
        waitLabel("viewerPageIndicator", contains: "of 2", 30)

        // Lock with a password.
        viewerMenu("Lock with Password")
        let pw = wait("lockPassword")
        pw.tap(); pw.typeText("1234")
        let again = wait("lockAgain")
        again.tap(); again.typeText("1234")
        tap("lockConfirm")
        wait("lockedOK", 20)
        wait("shareLocked")
        tap("lockDone")

        // Compress from the Tools page (pick a scan first).
        app.navigationBars.buttons.element(boundBy: 0).tap()
        wait("tools.compress")
        tap("tools.compress")
        tap("pick.Gamma")
        wait("size.Small", 30)
        wait("size.Original", 30)
        wait("shareCompressed")
        tap("compressDone")

        // Saved signature is offered next time.
        tap("tools.sign")
        tap("pick.Alpha")
        wait("placedSignature", 10)
        wait("savedSignature")
        // A signature from a photo (the paper is made transparent).
        let before = app.descendants(matching: .any).matching(identifier: "savedSignature").count
        tap("importSignature")
        let more = NSPredicate(format: "count > %d", before)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: more, evaluatedWith: app.descendants(matching: .any).matching(identifier: "savedSignature"))], timeout: 10), .completed, "imported signature missing")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "S1-sign-import"; a.lifetime = .keepAlways; add(a)
        tap("applySignature")
    }

    /// Tabs, To Word, To Excel, Translate and ID Photo.
    func test8_ConvertTranslateIDPhoto() {
        launch(["-testImport"])
        tap("tool.files")
        waitLabel("reviewTitle", contains: "3 Pages", 30)
        saveCurrent("Report")

        // The newest scan has quick actions on Home.
        tap("quick.view")
        waitLabel("viewerPageIndicator", contains: "of 3", 20)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Files tab lists it; Tools tab is there.
        app.tabBars.buttons["Files"].tap()
        wait("scanRow")
        app.tabBars.buttons["Tools"].tap()
        wait("tools.word")
        app.tabBars.buttons["Home"].tap()

        // To Word from Home opens the camera in To Word mode; a photo goes straight to the Word editor.
        tap("tool.word")
        wait("modeStrip", 20)
        XCTAssertTrue(el("mode.To Word").isSelected, "To Word should be the chosen camera mode")
        shootPage()
        wait("save", 20)
        saveCurrent("Shot")
        wait("wordPreview", 90)
        wait("exportOffice", 30)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Or pick a saved scan from the camera instead.
        tap("tool.word")
        tap("useSavedScan")
        tap("pick.Report")
        wait("wordPreview", 90)
        wait("exportOffice", 30)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // To Excel from the viewer: page 3 of "Report" has a table.
        let report = app.descendants(matching: .any).matching(identifier: "scanRow").matching(NSPredicate(format: "label CONTAINS 'Report'")).firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10), "Report row missing")
        report.tap()
        viewerMenu("To Excel")
        wait("tablesFound", 90)
        wait("tablePreview")
        wait("exportOffice", 30)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()

        // ID photo from a library photo (the sample has no face: placed by hand), then saved as a 2-page document.
        tap("tool.idPhoto")
        tap("idChoosePhoto")
        wait("idPreview", 30)
        wait("noFace")
        tap("bg.Blue")
        tap("idSave")
        waitLabel("viewerPageIndicator", contains: "of 2", 30)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Translate: shows the original and a language; translating needs the language downloaded by iOS.
        app.tabBars.buttons["Tools"].tap()
        tap("tools.translate")
        wait("modeStrip", 20)
        // Switch tools in the strip, then use a saved scan.
        tap("mode.To Excel")
        XCTAssertTrue(el("mode.To Excel").isSelected)
        tap("mode.Translate")
        tap("useSavedScan")
        tap("pick.Report")
        wait("originalText", 90)
        wait("targetLanguage")
        tap("translateButton")
        let done = NSPredicate(format: "exists == true")
        let r = XCTWaiter().wait(for: [expectation(for: done, evaluatedWith: el("translatedText")),
                                       expectation(for: done, evaluatedWith: el("translateError"))],
                                 timeout: 30, enforceOrder: false)
        print("TRANSLATE-RESULT:", r.rawValue, el("targetLanguage").label, el("targetLanguage").value ?? "", el("translatedText").exists, el("translateError").exists ? el("translateError").label : "-")
    }

    /// To Word and To Excel keep the look of the page: run with sample CV and form pages.
    func test9_LayoutWordExcel() {
        launch(["-testImport", "-sampleDocs"])
        tap("tool.files")
        waitLabel("reviewTitle", contains: "2 Pages", 30)
        saveCurrent("Docs")
        func shot(_ name: String) {
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        }
        tap("scanRow")
        viewerMenu("To Word")
        wait("wordPreview", 120)
        wait("docText", 30)
        sleep(1); shot("L1-word")
        app.swipeUp(); sleep(1); shot("L2-word-page2")
        app.swipeDown(); app.swipeDown()
        // Select a line, make it bold, edit it.
        app.descendants(matching: .any).matching(identifier: "docText").element(boundBy: 0).tap()
        tap("fmtBigger")
        tap("fmtEdit")
        let f = wait("editField0")
        f.typeText(" Edited")
        tap("editDone")
        sleep(1); shot("L3-word-edited")
        // Save: a new Word file in the library.
        tap("saveOffice")
        wait("officeSaved", 30)
        shot("L3b-word-saved")
        tap("exportOffice")
        sleep(2); shot("L4-word-share")
        app.swipeDown(velocity: .fast)
        sleep(1)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        viewerMenu("To Excel")
        wait("tablePreview", 120)
        sleep(1); shot("L5-excel")
        app.descendants(matching: .any).matching(identifier: "cell.A2").firstMatch.tap()
        tap("fmtBold")
        sleep(1); shot("L6-excel-selected")
        tap("exportOffice")
        let x = app.buttons["Excel (.xlsx)"].firstMatch
        XCTAssertTrue(x.waitForExistence(timeout: 5)); x.tap()
        sleep(3); shot("L7-excel-share")
        app.swipeDown(velocity: .fast); sleep(1)
        tap("saveOffice")
        wait("officeSaved", 30)
        // Back to Home: both files are listed and open straight in their editor, with the changes.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let wordRow = app.descendants(matching: .any).matching(identifier: "scanRow").matching(NSPredicate(format: "label CONTAINS 'Docs (Word)'")).firstMatch
        XCTAssertTrue(wordRow.waitForExistence(timeout: 10), "Word file not in the library")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "scanRow").matching(NSPredicate(format: "label CONTAINS 'Docs (Excel)'")).firstMatch.exists, "Excel file not in the library")
        shot("L8-home-files")
        wordRow.tap()
        wait("wordPreview", 30)
        let edited = app.descendants(matching: .any).matching(identifier: "docText").matching(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 20), "the saved Word file lost the edit")
    }

    /// Not a check: saves screenshots of the main screens (run on its own).
    func testZZ_Screenshots() {
        launch(["-testImport"])
        func shot(_ name: String) {
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        }
        sleep(1); shot("1-home-empty")
        tap("tool.photos")
        waitLabel("reviewTitle", contains: "2 Pages", 30)
        saveCurrent("Receipt")
        tap("tool.files")
        waitLabel("reviewTitle", contains: "3 Pages", 30)
        saveCurrent("Contract")
        sleep(2); shot("2-home")
        app.tabBars.buttons["Files"].tap(); sleep(1); shot("3-files")
        app.tabBars.buttons["Tools"].tap(); sleep(1); shot("4-tools")
        app.tabBars.buttons["Home"].tap()
        tap("quick.view"); sleep(2); shot("5-viewer")
        tap("viewerWord"); wait("wordPreview", 90); sleep(1); shot("6-word")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("tool.idPhoto"); sleep(1); shot("7-idphoto")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("tool.word"); wait("modeStrip", 20); sleep(2); shot("8-camera-word")
        tap("mode.To Excel"); tap("mode.Text"); tap("mode.Translate"); tap("useSavedScan"); tap("pick.Contract"); wait("originalText", 90); sleep(2); shot("9-translate")
    }
}
