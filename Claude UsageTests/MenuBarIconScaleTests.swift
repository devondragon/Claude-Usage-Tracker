import XCTest
import AppKit
@testable import Claude_Usage

/// Menu bar icons are drawn on demand so each screen gets them at its own backing scale
/// (upstream #374). These tests render the icons at 1x and 2x and check that the output
/// has the pixel size of that scale and is not blank.
final class MenuBarIconScaleTests: XCTestCase {

    /// Main-actor objects created in a test are kept here so they are freed with the test
    /// case, not inside the test method. On macOS 14 and 15 the back-deployed isolated
    /// deinit aborts when it runs inside XCTest's task-local scope (seen in CI).
    private var keepAlive: [AnyObject] = []

    private func makeRenderer() -> MenuBarIconRenderer {
        let renderer = MenuBarIconRenderer(theme: AppThemeID.system.theme)
        keepAlive.append(renderer)
        return renderer
    }

    private var sampleUsage: ClaudeUsage {
        var usage = ClaudeUsage.empty
        usage.sessionPercentage = 62
        usage.weeklyPercentage = 35
        usage.sessionResetTime = Date().addingTimeInterval(2 * 60 * 60)
        usage.weeklyResetTime = Date().addingTimeInterval(3 * 24 * 60 * 60)
        return usage
    }

    /// Draws `image` into a bitmap of `scale` pixels per point.
    private func rasterize(_ image: NSImage, scale: CGFloat) -> NSBitmapImageRep? {
        let pixelsWide = Int((image.size.width * scale).rounded(.up))
        let pixelsHigh = Int((image.size.height * scale).rounded(.up))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = image.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: image.size))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func visiblePixelCount(_ rep: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                if let alpha = rep.colorAt(x: x, y: y)?.alphaComponent, alpha > 0.05 {
                    count += 1
                }
            }
        }
        return count
    }

    private func assertRendersAtScales(_ image: NSImage, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(image.size.width, 0, name, file: file, line: line)
        XCTAssertGreaterThan(image.size.height, 0, name, file: file, line: line)
        XCTAssertTrue(image.representations.first is NSCustomImageRep,
                      "\(name) should be drawn on demand, not rasterized once", file: file, line: line)

        var visibleAt1x = 0
        for scale in [CGFloat(1), CGFloat(2)] {
            // AppKit asks a drawing-handler image for a bitmap at the requested scale.
            var rect = NSRect(origin: .zero, size: image.size)
            let hints: [NSImageRep.HintKey: Any] = [.ctm: NSAffineTransform(transform: AffineTransform(scale: scale))]
            let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: hints)
            XCTAssertNotNil(cgImage, "\(name) @\(scale)x", file: file, line: line)
            if let cgImage {
                XCTAssertEqual(cgImage.width, Int((image.size.width * scale).rounded(.up)), "\(name) @\(scale)x width", file: file, line: line)
                XCTAssertEqual(cgImage.height, Int((image.size.height * scale).rounded(.up)), "\(name) @\(scale)x height", file: file, line: line)
            }

            guard let rep = rasterize(image, scale: scale) else {
                XCTFail("\(name) @\(scale)x: could not create bitmap", file: file, line: line)
                continue
            }
            let visible = visiblePixelCount(rep)
            XCTAssertGreaterThan(visible, 0, "\(name) @\(scale)x is blank", file: file, line: line)
            if scale == 1 {
                visibleAt1x = visible
            } else {
                // Four times the pixels per point squared; allow for antialiased edges.
                XCTAssertGreaterThan(visible, visibleAt1x * 2, "\(name) @2x has too few drawn pixels", file: file, line: line)
            }
        }
    }

    func testSingleProfileIconStylesRenderAtEachScale() {
        let renderer = makeRenderer()
        for style in MenuBarIconStyle.allCases {
            for dark in [true, false] {
                let image = renderer.createImage(
                    for: .session,
                    config: MetricIconConfig(metricType: .session, isEnabled: true, iconStyle: style),
                    globalConfig: MenuBarIconConfiguration(),
                    usage: sampleUsage,
                    apiUsage: nil,
                    isDarkMode: dark,
                    colorMode: .multiColor,
                    singleColorHex: "#00BFFF",
                    showIconName: true,
                    showNextSessionTime: true
                )
                assertRendersAtScales(image, "\(style) dark=\(dark)")
            }
        }
    }

    func testMultiProfileIconsRenderAtEachScale() {
        let renderer = makeRenderer()
        assertRendersAtScales(
            renderer.createConcentricIcon(
                sessionPercentage: 62, weekPercentage: 35,
                sessionStatus: .moderate, weekStatus: .safe,
                profileInitial: "W", monochromeMode: false, isDarkMode: true,
                sessionTimeMarker: 0.4, weekTimeMarker: 0.6
            ),
            "concentric"
        )
        assertRendersAtScales(
            renderer.createMultiProfileProgressBar(
                sessionPercentage: 62, weekPercentage: 35,
                sessionStatus: .moderate, weekStatus: .safe,
                profileName: "Work", monochromeMode: false, isDarkMode: false
            ),
            "multi-profile progress bar"
        )
        assertRendersAtScales(
            renderer.createMultiProfilePercentage(
                sessionPercentage: 62, weekPercentage: 35,
                sessionStatus: .moderate, weekStatus: .safe,
                profileName: "Work", monochromeMode: false, isDarkMode: true
            ),
            "multi-profile percentage"
        )
        assertRendersAtScales(
            renderer.createCompactDot(
                percentage: 62, status: .moderate, profileInitial: "W",
                monochromeMode: false, isDarkMode: true
            ),
            "compact dot"
        )
        assertRendersAtScales(renderer.createDefaultAppLogo(isDarkMode: true), "default logo")
    }
}
