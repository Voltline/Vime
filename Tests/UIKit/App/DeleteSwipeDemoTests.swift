import SwiftUI
import XCTest
@testable import Vime

@MainActor
final class DeleteSwipeDemoTests: XCTestCase {
    /// Renders moments of the loop in both directions, light and dark, so
    /// every phase lays out and draws; the images stay in the local xcresult.
    func testDemoRendersEachPhase() throws {
        for swapped in [false, true] {
            for scheme in [ColorScheme.light, .dark] {
                for t in [0.0, 0.06, 0.2, 0.28, 0.45, 0.52, 0.7] {
                    let view = DeleteSwipeDemoView(swapped: swapped, frozenAt: t)
                        .frame(width: 338)
                        .padding(16)
                        .background(Color(.secondarySystemGroupedBackground))
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.uiImage)
                    XCTAssertGreaterThan(image.size.height, 200)
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "demo-\(swapped ? "up" : "left")-\(scheme == .dark ? "dark" : "light")-\(t)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
    }
}
