import XCTest
@testable import HermesMobile

final class ImageLightboxGesturePolicyTests: XCTestCase {
    func testDismissDragStartsOnlyDownwardAtFitScale() {
        let rows: [(scale: CGFloat, velocity: CGPoint, begins: Bool)] = [
            (1, CGPoint(x: 0, y: 600), true),
            (2.5, CGPoint(x: 0, y: 600), false),
            (1, CGPoint(x: 0, y: -600), false),
            (1, CGPoint(x: 900, y: 200), false),
            (1, CGPoint(x: -900, y: 200), false)
        ]
        for row in rows {
            XCTAssertEqual(
                ImageLightboxGesturePolicy.canBeginDismiss(zoomScale: row.scale, minimumZoomScale: 1, velocity: row.velocity),
                row.begins, "\(row)"
            )
        }
    }

    func testClosesOnDistanceOrSpeed() {
        XCTAssertTrue(ImageLightboxGesturePolicy.shouldDismiss(translation: 160, velocity: 40))
        XCTAssertTrue(ImageLightboxGesturePolicy.shouldDismiss(translation: 30, velocity: 1_400))
        XCTAssertFalse(ImageLightboxGesturePolicy.shouldDismiss(translation: 30, velocity: 40))
        XCTAssertFalse(ImageLightboxGesturePolicy.shouldDismiss(translation: -400, velocity: -1_400))
    }
}
