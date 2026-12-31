import AppKit
import XCTest
@testable import AgentUsage

@MainActor
final class AppFontTests: XCTestCase {
    /// 글꼴을 찾지 못하면 macOS는 알리지 않고 다른 글꼴로 그린다.
    func testTheBundledFontIsUsedInEveryWeight() {
        let widths = [NSFont.Weight.regular, .medium, .semibold, .bold].map { weight in
            let font = AppDesign.Typography.measuringFont(13, weight)
            XCTAssertEqual(font.familyName, "Pretendard Variable")
            return ("한글 68%" as NSString).size(withAttributes: [.font: font]).width
        }
        XCTAssertEqual(Set(widths).count, 4, "굵기마다 다른 글자")
    }
}
