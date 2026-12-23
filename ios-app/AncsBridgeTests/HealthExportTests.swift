import XCTest
@testable import AncsBridge

final class HealthExportTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 5, day: day, hour: hour))!
    }

    func testPreviewIsSharedBufferAndMatchesConnectorFixture() throws {
        let sample = { (id: Int, metric: HistoryMetric, at: Date, value: Double) in
            HistorySample(syncID: "watch-bridge-42-\(id)", metric: metric, start: at, end: at, value: value)
        }
        let history = HistoryResult(samples: [
            sample(1, .steps, date(2, 9), 1234), sample(1, .steps, date(2, 9), 1234),
            sample(2, .flights, date(2, 9), 3), sample(3, .meters, date(2, 9), 123.45),
            sample(4, .heartRate, date(1, 23), 58), sample(5, .heartRate, date(2, 3), 62),
            sample(6, .heartRate, date(2, 12), 80), sample(7, .steps, date(1, 20), 1234),
            HistorySample(syncID: "watch-bridge-42-8", metric: .sleep, start: date(1, 23),
                          end: date(2, 7), value: 0, detected: true),
            HistorySample(syncID: "watch-bridge-43-1", metric: .heartRate, start: date(2, 2),
                          end: date(2, 2), value: 200)
        ], workouts: [
            HistoryWorkout(id: "watch-bridge-42-9", title: "Private workout title", start: date(2, 10),
                           end: date(2, 11), duration: 1800, activeKcal: 125, meters: 500),
            HistoryWorkout(id: "watch-bridge-43-9", title: "Other install", start: date(2, 10),
                           end: date(2, 11), duration: 3600, activeKcal: nil, meters: nil)
        ])
        let data = try HealthExport.build(history, nonce: 42, interval: DateInterval(start: date(2), end: date(3, 10)),
                                          calendar: calendar) { day in
            day == date(2) ? CoachCheckIn(satisfaction: 5, energy: 4, habitsDone: 2, score: 80) : nil
        }.payload()
        XCTAssertEqual(Data(data.preview.utf8), data.data)
        let fixture = WireFixtures.repoRoot.appendingPathComponent("docs/health/fixtures/export-v1.json")
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? NSDictionary
        XCTAssertEqual(try JSONSerialization.jsonObject(with: data.data) as? NSDictionary, expected)
        for forbidden in ["watch-bridge", "nonce", "route", "coordinate", "Private", "Other install"] {
            XCTAssertFalse(data.preview.contains(forbidden))
        }
    }

    func testMissingMeasurementsAndUnselectedCheckInsAreOmitted() throws {
        let history = HistoryResult(samples: [HistorySample(syncID: "watch-bridge-1-1", metric: .steps,
                                                           start: date(2), end: date(2), value: 0)])
        let payload = try HealthExport.build(history, nonce: 1, interval: DateInterval(start: date(2), end: date(3)),
                                              calendar: calendar) { _ in nil }.payload()
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: payload.data) as? [String: Any])
        let row = try XCTUnwrap((root["days"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(row.keys), ["date", "steps"])
        XCTAssertEqual(row["steps"] as? Int, 0)
    }
}
