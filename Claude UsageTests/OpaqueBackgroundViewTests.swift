//
//  OpaqueBackgroundViewTests.swift
//  Claude UsageTests
//
//  Upstream #384: the macOS 26 opaque popover background must take its shade from its
//  own appearance (the menu bar's, for a popover), not the app's, or a dark
//  popover on a light-mode Mac renders white text on a light background.
//

import XCTest
@testable import Claude_Usage

final class OpaqueBackgroundViewTests: XCTestCase {

    /// Views are freed with the test case, not inside the test method: on macOS 14 and 15
    /// the back-deployed isolated deinit aborts there (see ThemeTests).
    private var keepAlive: [AnyObject] = []

    private func makeView() -> OpaqueBackgroundView {
        let view = OpaqueBackgroundView(dark: 0.12, light: 0.96)
        keepAlive.append(view)
        return view
    }

    private func whiteLevel(of view: NSView) -> CGFloat? {
        guard let cg = view.layer?.backgroundColor,
              let color = NSColor(cgColor: cg)?.usingColorSpace(.genericGray) else { return nil }
        return color.whiteComponent
    }

    func testDarkAppearanceGetsDarkShadeWhateverTheAppUses() {
        let view = makeView()
        view.appearance = NSAppearance(named: .darkAqua)
        view.updateLayer()
        XCTAssertEqual(whiteLevel(of: view) ?? -1, 0.12, accuracy: 0.01)
    }

    func testLightAppearanceGetsLightShade() {
        let view = makeView()
        view.appearance = NSAppearance(named: .aqua)
        view.updateLayer()
        XCTAssertEqual(whiteLevel(of: view) ?? -1, 0.96, accuracy: 0.01)
    }

    func testAppearanceChangeRepaints() {
        let view = makeView()
        view.appearance = NSAppearance(named: .aqua)
        view.updateLayer()
        view.appearance = NSAppearance(named: .darkAqua)
        view.updateLayer()
        XCTAssertEqual(whiteLevel(of: view) ?? -1, 0.12, accuracy: 0.01)
    }

    func testApplyUpdatesTonesOfAnOpaqueBackgroundView() {
        let view = makeView()
        view.appearance = NSAppearance(named: .darkAqua)
        OpaqueBackground.apply(to: view, dark: 0.09, light: 0.92)
        view.updateLayer()
        XCTAssertEqual(whiteLevel(of: view) ?? -1, 0.09, accuracy: 0.01)
    }
}
