import XCTest
@testable import PeekDock

final class ZoomWindowMatcherTests: XCTestCase {
    func testMeetingTitlesEnglish() {
        for title in ["Zoom Meeting", "zoom meeting", "ZOOM MEETING", "Zoom Webinar",
                      "Alice's screen share", "Zoom Meeting 40-Minutes"] {
            XCTAssertTrue(ZoomWindowMatcher.isMeetingTitle(title), title)
        }
    }

    func testMeetingTitlesJapanese() {
        for title in ["Zoom ミーティング", "Zoom ウェビナー", "佐藤さんの画面共有", "定例会議"] {
            XCTAssertTrue(ZoomWindowMatcher.isMeetingTitle(title), title)
        }
    }

    func testNonMeetingDialogsAreNotMeetings() {
        for title in ["Join Meeting", "Schedule Meeting", "Meeting Settings", "Preferences",
                      "ミーティングに参加する", "ミーティングをスケジュール", "ミーティング設定"] {
            XCTAssertFalse(ZoomWindowMatcher.isMeetingTitle(title), title)
        }
    }

    func testOtherTitlesAreNotMeetings() {
        for title in [nil, "", "Zoom", "Zoom Workplace", "ホーム", "Chat"] as [String?] {
            XCTAssertFalse(ZoomWindowMatcher.isMeetingTitle(title), String(describing: title))
        }
    }

    func testExcludedTitles() {
        for title in ["Zoom Workplace", "Home", "Team Chat", "Contacts", "Settings", "Join Meeting",
                      "Schedule Meeting", "ホーム", "チャット", "連絡先", "設定", "スケジュール", "ミーティングに参加する"] {
            XCTAssertTrue(ZoomWindowMatcher.isExcludedTitle(title), title)
        }
    }

    func testNotExcludedTitles() {
        for title in [nil, "", "Zoom", "Zoom Meeting", "Zoom ミーティング", "Zoom ウェビナー", "画面共有"] as [String?] {
            XCTAssertFalse(ZoomWindowMatcher.isExcludedTitle(title), String(describing: title))
        }
    }
}
