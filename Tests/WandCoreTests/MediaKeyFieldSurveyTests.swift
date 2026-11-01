import XCTest
import WandCore

/// CX-01 option B: the media-key field survey records the first three events per button and
/// source, numbers and values only.
final class MediaKeyFieldSurveyTests: XCTestCase {
    func testFirstThreePerButtonAndSourceThenStops() {
        var survey = MediaKeyFieldSurvey()
        let fields: [(Int, Int64)] = [(0, 0), (41, 1), (87, -5)]
        for i in 1...3 {
            XCTAssertEqual(survey.record(button: "mute", source: .remote, fields: fields),
                           "BUG-01 fields mute remote #\(i): 41=1 87=-5")
        }
        XCTAssertNil(survey.record(button: "mute", source: .remote, fields: fields))
        XCTAssertFalse(survey.wants(button: "mute", source: .remote))
        XCTAssertTrue(survey.wantsAny(button: "mute"))
        XCTAssertNotNil(survey.record(button: "mute", source: .system, fields: fields))
        XCTAssertNotNil(survey.record(button: "playPause", source: .remote, fields: fields))
    }

    func testOnlyIntegersAreWritten() {
        var survey = MediaKeyFieldSurvey(limit: 1)
        let line = survey.record(button: "volumeUp", source: .system, fields: [(9, 0), (42, 7)])
        XCTAssertEqual(line, "BUG-01 fields volumeUp system #1: 42=7")
    }
}
