import XCTest
@testable import ClaudeUsage

@MainActor
final class TrainerCardCollectionLayoutTests: XCTestCase {
    func testEveryCollectionFitsAllSupportedCardWidths() {
        for width: CGFloat in [440, 460, 480] {
            for count in 0...PetCollection.allCases.count {
                let layout = TrainerCardView.collectionDotLayout(count: count, width: width)
                XCTAssertGreaterThanOrEqual(layout.size, 9)
                let occupied = CGFloat(layout.perRow) * layout.size + CGFloat(layout.perRow - 1) * 5
                XCTAssertLessThanOrEqual(occupied, width - 130 + 0.001)
            }
            XCTAssertLessThan(TrainerCardView.collectionDotLayout(count: PetCollection.allCases.count, width: width).perRow,
                              PetCollection.allCases.count)
        }
    }
}
