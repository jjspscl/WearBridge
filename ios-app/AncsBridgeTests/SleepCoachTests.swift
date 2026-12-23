import XCTest
@testable import AncsBridge

final class SleepCoachTests: XCTestCase {
    private var cal: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }
    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }
    private func night(_ day: Int, start: Date? = nil, detected: Bool = true) -> SleepNight {
        SleepNight(day: date(day), intervals: [DateInterval(start: start ?? date(day - 1, 23), end: date(day, 7))],
                   heart: [], awakeMinutes: nil, detected: detected)
    }

    func testEligibilityHonorsFourteenWakeDaysAndOnlyCompletedDistinctNights() {
        let now = date(17, 12)
        let nap = SleepNight(day: date(16), intervals: [DateInterval(start: date(16, 14), end: date(16, 15))],
                             heart: [], awakeMinutes: nil, detected: true)
        let partial = [night(3), night(4), night(4), night(8), nap, night(18)]
        XCTAssertEqual(SleepCoachEngine.eligibility(partial, now: now, calendar: cal), .needMore(have: 2, need: 3))
        XCTAssertEqual(SleepCoachEngine.eligibility(partial + [night(17, detected: false)], now: now, calendar: cal),
                       .eligible(nights: 3))
    }

    func testClockRegularityAndElapsedSleepAcrossSpringForward() throws {
        let metrics = SleepCoachEngine.metrics([night(7), night(8), night(9)], now: date(9, 11), calendar: cal)
        XCTAssertEqual(metrics.map(\.hours), [8, 7, 8])
        let axes = SleepCoachEngine.axes(metrics, survey: CoachSurvey(), satisfaction: [], energy: [])
        XCTAssertNil(axes.awake)
        XCTAssertNil(axes.satisfaction)
        XCTAssertEqual(axes.regularity, 100)
        XCTAssertEqual(CoachDayKey.date(CoachDayKey.make(date(8, 15), cal), cal), date(8))
    }

    func testBedtimeCrossesMidnightAndMovesGradually() throws {
        let nights = [night(10, start: date(9, 23, 55)), night(11, start: date(11, 0, 5)),
                      night(12, start: date(12, 0, 0))]
        let metrics = SleepCoachEngine.metrics(nights, now: date(12, 12), calendar: cal)
        var survey = CoachSurvey()
        survey.profileOverridden = true
        let guidance = try XCTUnwrap(SleepCoachEngine.guidance(metrics, survey: survey))
        XCTAssertEqual(guidance.currentBedtime, 0)
        XCTAssertEqual(guidance.targetBedtime, 22 * 60 + 45)
        XCTAssertEqual(guidance.stepMinutes, -15)
        XCTAssertEqual(guidance.nextBedtime, 23 * 60 + 45)
    }

    func testSelfRatedEnergyDoesNotChangeScoreOrFabricateAwakeTime() {
        let metrics = SleepCoachEngine.metrics([night(7), night(8), night(9)], now: date(9, 11), calendar: cal)
        let low = SleepCoachEngine.axes(metrics, survey: CoachSurvey(), satisfaction: [4], energy: [1])
        let high = SleepCoachEngine.axes(metrics, survey: CoachSurvey(), satisfaction: [4], energy: [5])
        XCTAssertEqual(low.overall, high.overall)
        XCTAssertNotEqual(low.energy, high.energy)
        XCTAssertNil(high.awake)
        XCTAssertNil(SleepCoachEngine.axes([], survey: CoachSurvey(), satisfaction: [], energy: []).overall)
    }

    func testLowAdherenceRepeatsAndCapsPlanAtEightWeeks() {
        let start = date(1)
        func status(_ weeks: Int, _ counts: [Date: Int]) -> SleepCoachEngine.PlanStatus {
            SleepCoachEngine.planStatus(start: start, habitsDone: counts,
                now: cal.date(byAdding: .day, value: weeks * 7, to: start)!, calendar: cal)
        }
        XCTAssertEqual(status(1, [:]).repeatedWeeks, 1)
        XCTAssertEqual(status(1, [:]).totalWeeks, 5)
        XCTAssertFalse(status(7, [:]).finished)
        XCTAssertTrue(status(8, [:]).finished)
        let full = Dictionary(uniqueKeysWithValues: (1...28).map { (date($0), 3) })
        XCTAssertFalse(status(3, full).finished)
        XCTAssertTrue(status(4, full).finished)
        XCTAssertEqual(status(4, full).repeatedWeeks, 0)
    }

    func testReminderAndSharingDefaults() {
        let state = CoachState()
        XCTAssertFalse(state.reminders.bedtimeOn)
        XCTAssertFalse(state.reminders.morningOn)
        XCTAssertFalse(state.reminders.detailed)
        XCTAssertTrue(state.days.isEmpty)
        XCTAssertEqual(Set(CoachProfile.allCases).count, 4)
        for profile in CoachProfile.allCases {
            var survey = CoachSurvey()
            survey.profile = profile
            let habits = SleepCoachEngine.habits(for: survey)
            XCTAssertEqual(Set(habits).count, habits.count)
            XCTAssertTrue((1...3).contains(habits.count))
        }
    }

    func testWeeklyBedtimeRemainsFixedWhenTargetChanges() {
        var state = CoachState()
        state.bedtimeAnchor = 5
        state.survey = CoachSurvey()
        state.advanceBedtime(metrics: [], advancedWeeks: 1)
        XCTAssertEqual(state.bedtimeAnchor, 23 * 60 + 50)
        state.survey?.wakeMinute = 10 * 60
        state.advanceBedtime(metrics: [], advancedWeeks: 1)
        XCTAssertEqual(state.bedtimeAnchor, 23 * 60 + 50)
        state.advanceBedtime(metrics: [], advancedWeeks: 2)
        XCTAssertEqual(state.bedtimeAnchor, 5)
    }

    func testSurveyPersonalizesDistinctFocusAndThreeHabits() {
        var survey = CoachSurvey()
        survey.variableWakeTime = true
        XCTAssertEqual(SleepCoachEngine.focusOrder(survey).first, .steadyBedtime)
        survey.goals = [.fewerWakeups]
        let order = SleepCoachEngine.focusOrder(survey)
        XCTAssertEqual(order.first, .fewerWakeups)
        XCTAssertEqual(Set(order).count, 4)
        for focus in order {
            let habits = SleepCoachEngine.habits(for: focus, survey: survey)
            XCTAssertEqual(habits.count, 3)
            XCTAssertEqual(Set(habits).count, 3)
            XCTAssertFalse(habits.contains(.alcoholLimit))
        }
        let short = (10...12).map { night($0, start: date($0, 1)) }
        let metrics = SleepCoachEngine.metrics(short, now: date(12, 8), calendar: cal)
        XCTAssertEqual(SleepCoachEngine.suggestedProfile(metrics), .catchUp)
    }

    func testStoredCheckInAndReport() throws {
        var state = CoachState()
        XCTAssertNil(state.checkIn(day: date(1), calendar: cal))
        state.days[CoachDayKey.make(date(8, 7), cal)] = CoachDay(energy: 6, satisfaction: 0, habits: [.windDown], score: 105)
        let copy = try JSONDecoder().decode(CoachState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(copy.checkIn(day: date(8), calendar: cal),
                       CoachCheckIn(satisfaction: 1, energy: 5, habitsDone: 1, score: 100))
        let status = SleepCoachEngine.planStatus(start: date(1), habitsDone: [:], now: date(60), calendar: cal)
        let report = SleepCoachEngine.finalReport(baselineScore: 73, end: .init(duration: 87), status: status)
        XCTAssertTrue(report.contains { $0.contains("73") && $0.contains("87") })
    }

    func testDeletingAlreadyRemovedSyntheticFileSucceeds() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("synthetic".utf8).write(to: url)
        XCTAssertTrue(CoachStore.remove(at: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(CoachStore.remove(at: url))
    }
}
