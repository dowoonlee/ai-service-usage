import AppKit
import SwiftUI
import XCTest
@testable import ClaudeUsage

final class NewYearPouchTests: XCTestCase {
    func testOrdinaryRewardsUseUpdatedAmountsAndExistingOdds() {
        let small = NewYearPouch.Prize.smallCoins
        let large = NewYearPouch.Prize.largeCoins
        XCTAssertEqual(small.map(\.title), ["코인 2,999", "코인 3,001", "코인 3,072", "코인 3,141"])
        XCTAssertEqual(large.map(\.title), ["코인 4,999", "코인 5,001", "코인 5,007", "코인 5,120"])
        XCTAssertEqual(small.map(\.weight), [80, 80, 80, 80])
        XCTAssertEqual(large.map(\.weight), [55, 55, 55, 55])
        XCTAssertEqual(Set((small + large).map(\.flavorText)).count, 8)
        let prizes = NewYearPouch.Prize.allCases.filter {
            !$0.limited && $0.weight > 0 && !(small + large).contains($0)
        }
        XCTAssertEqual(prizes.map(\.title), [
            "강화용 VP 3,000", "일반 펫 뽑기권 10장", "강화용 VP 5,000", "프리미엄 펫 뽑기권 5장",
        ])
        XCTAssertEqual(prizes.map(\.weight), [200, 100, 80, 40])
    }

    func testEveryPrizeHasItsOwnRevealLine() {
        let prizes = NewYearPouch.Prize.allCases
        XCTAssertTrue(prizes.allSatisfy { !$0.flavorText.isEmpty })
        XCTAssertEqual(Set(prizes.map(\.flavorText)).count, prizes.count)
    }

    func testCalendarWindows() {
        XCTAssertEqual(NewYearPouch.phase(on: "2026-12-31"), .upcoming)
        XCTAssertEqual(NewYearPouch.phase(on: "2027-01-01"), .collecting)
        XCTAssertEqual(NewYearPouch.phase(on: "2027-01-31"), .collecting)
        XCTAssertEqual(NewYearPouch.phase(on: "2027-02-01"), .redeeming)
        XCTAssertEqual(NewYearPouch.phase(on: "2027-02-07"), .redeeming)
        XCTAssertEqual(NewYearPouch.phase(on: "2027-02-08"), .closed)
    }

    func testGapsAndSinglePaymentPerMilestone() {
        let earlier = (1...7).map { String(format: "2027-01-%02d", $0) }
        let later = (9...15).map { String(format: "2027-01-%02d", $0) }
        let days = Set(earlier + later + ["2026-12-31", "2027-02-01"])
        let gap = NewYearPouch.progress(activityDays: days, through: "2027-01-09")
        XCTAssertEqual(gap.current, 1)
        XCTAssertEqual(gap.best, 7)
        XCTAssertEqual(gap.earned, 7)
        XCTAssertEqual(NewYearPouch.progress(activityDays: days, through: "2027-01-15").earned, 7)
    }

    func testTodayIsNotMissedUntilTomorrow() {
        let days: Set<String> = ["2027-01-01", "2027-01-02", "2027-01-03"]
        XCTAssertEqual(NewYearPouch.progress(activityDays: days, through: "2027-01-04").current, 3)
        XCTAssertEqual(NewYearPouch.progress(activityDays: days, through: "2027-01-05").current, 0)
    }

    @MainActor
    func testPreviewUsesAndMarksTicketsWithoutCreditingWallet() throws {
        let preview = NewYearPouchPreview()
        let settings = Settings.shared
        let balance = settings.coins
        XCTAssertEqual(preview.tickets, 1)
        XCTAssertTrue(preview.unread)
        preview.markRead()
        XCTAssertFalse(preview.unread)
        let result = try XCTUnwrap(preview.open())
        XCTAssertEqual(result.id, 7)
        XCTAssertTrue(result.guaranteed)
        XCTAssertEqual(preview.tickets, 0)
        XCTAssertNil(preview.open())
        XCTAssertEqual(settings.coins, balance)
    }

    @MainActor
    func testRenderNativePreview() throws {
        let renderer = ImageRenderer(content: NewYearPouchView().page.frame(width: 560, height: 490, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor)))
        renderer.proposedSize = ProposedViewSize(width: 560, height: 490)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 1120)
        XCTAssertEqual(image.height, 980)
        if let path = ProcessInfo.processInfo.environment["AIUSAGE_NEW_YEAR_SNAPSHOT"] {
            let bitmap = NSBitmapImageRep(cgImage: image)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
    }

    func testFullStreakAndCutoff() {
        let january = Set((1...31).map { String(format: "2027-01-%02d", $0) })
        XCTAssertEqual(NewYearPouch.progress(activityDays: january, through: "2027-01-31").earned, 23)
        XCTAssertEqual(NewYearPouch.progress(activityDays: january, through: "2027-01-01").earned, 1)
        XCTAssertEqual(NewYearPouch.progress(activityDays: january, through: "2027-02-07").best, 31)
    }

    func testGuaranteesAreDistinctAndConvertDuplicatesAfterCollection() {
        var rng = SystemRandomNumberGenerator()
        var owned: Set<NewYearPouch.Prize> = []
        for number in [7, 14, 21] {
            let result = NewYearPouch.draw(number: number, owned: owned, using: &rng)
            XCTAssertTrue(result.guaranteed)
            XCTAssertTrue(result.prize.limited)
            XCTAssertTrue(owned.insert(result.prize).inserted)
        }
        XCTAssertEqual(NewYearPouch.draw(number: 21, owned: owned, using: &rng).prize, .duplicateVP)
        XCTAssertFalse(NewYearPouch.draw(number: 8, owned: owned, using: &rng).guaranteed)
        XCTAssertEqual(NewYearPouch.Prize.allCases.reduce(0) { $0 + $1.weight }, 1_000)
    }
}
