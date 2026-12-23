import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Only these rollups can cross the share sheet. Never encode a HealthKit sample,
/// a route, the watch directory or the coach's persistence model directly.
struct HealthExport: Encodable {
    struct Day: Encodable {
        let date: String
        var steps, flights, meters: Double?
        var sleep: Sleep?
        var heart, overnightHeart: Heart?
        var workouts: [Workout]?
        var checkIn: CoachCheckIn?
    }

    struct Sleep: Encodable {
        let startLocal, endLocal: String
        let asleepMinutes: Int
        let detected: Bool
    }

    struct Heart: Encodable {
        let minimumBpm, averageBpm, maximumBpm: Double
        let count: Int

        init?(_ samples: [HistorySample]) {
            let values = samples.map(\.value).filter { $0.isFinite && $0 > 0 }
            guard let low = values.min(), let high = values.max() else { return nil }
            minimumBpm = low
            maximumBpm = high
            count = values.count
            averageBpm = (values.reduce(0, +) * 10 / Double(count)).rounded() / 10
        }
    }

    struct Workout: Encodable {
        let minutes: Int
        let activeKcal, meters: Double?
    }

    let version = 1
    let days: [Day]

    /// One immutable UTF-8 buffer for both preview and sharing, with no intermediate file.
    struct Payload: Transferable {
        let data: Data
        var preview: String { String(decoding: data, as: UTF8.self) }
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .json) { $0.data }
                .suggestedFileName("wearbridge-health.json")
        }
    }

    func payload() throws -> Payload {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try Payload(data: encoder.encode(self))
    }

    static func load(nonce: UInt32, days: Int, includeCheckIns: Bool,
                     now: Date = Date(), calendar: Calendar = .current) async throws -> Payload {
        let today = calendar.startOfDay(for: now)
        // Include the previous evening for the first wake day. Activity and workouts
        // are still strictly scoped to the requested days.
        guard [7, 14, 30].contains(days),
              let start = calendar.date(byAdding: .day, value: 1 - days, to: today),
              let previous = calendar.date(byAdding: .day, value: -1, to: start) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let result = try await HealthHistoryReader().load(nonce: nonce,
            interval: DateInterval(start: previous, end: now), includeHeartSeries: true)
        try Task.checkCancellation()
        guard result.unavailable.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        let coach = includeCheckIns ? try CoachStore.read(nonce: nonce) : nil
        return try build(result, nonce: nonce, interval: DateInterval(start: start, end: now),
                         calendar: calendar) { day in
            coach?.checkIn(day: day, calendar: calendar)
        }.payload()
    }

    static func build(_ history: HistoryResult, nonce: UInt32, interval: DateInterval,
                      calendar: Calendar, checkIn: (Date) -> CoachCheckIn?) -> HealthExport {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = Calendar(identifier: .gregorian)
        date.timeZone = calendar.timeZone
        date.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.locale = date.locale
        time.calendar = date.calendar
        time.timeZone = date.timeZone
        time.dateFormat = "yyyy-MM-dd'T'HH:mm"

        var seen = Set<String>()
        let samples = history.samples.filter {
            $0.start < interval.end && $0.end <= interval.end &&
            HistorySummary.matches($0.syncID, nonce: nonce, metric: $0.metric) &&
            seen.insert($0.syncID).inserted
        }
        let nights = SleepNight.build(samples: samples, nonce: nonce, calendar: calendar)
        let hearts = Dictionary(grouping: samples.filter { $0.metric == .heartRate }) {
            calendar.startOfDay(for: $0.start)
        }
        let workouts = Dictionary(grouping: history.workouts.filter {
            $0.start >= interval.start && $0.start < interval.end && $0.end <= interval.end &&
            $0.duration.isFinite && (0...604_800).contains($0.duration) &&
            HistorySummary.matches($0.id, nonce: nonce, metric: .workouts) &&
            seen.insert($0.id).inserted
        }) { calendar.startOfDay(for: $0.start) }
        func totals(_ metric: HistoryMetric) -> [HistoryBucket] {
            HistorySummary.buckets(samples, nonce: nonce, metric: metric, interval: interval, calendar: calendar)
        }
        let steps = totals(.steps), flights = totals(.flights), meters = totals(.meters)
        let days = steps.enumerated().map { index, bucket in
            let day = bucket.date
            var row = Day(date: date.string(from: day), steps: bucket.value,
                          flights: flights[index].value, meters: meters[index].value)
            if let night = nights.first(where: { $0.day == day }) {
                row.sleep = Sleep(startLocal: time.string(from: night.start), endLocal: time.string(from: night.end),
                                  asleepMinutes: Int((night.duration / 60).rounded()), detected: night.detected)
                row.overnightHeart = Heart(night.heart)
            }
            row.heart = Heart(hearts[day] ?? [])
            row.workouts = workouts[day]?.map {
                Workout(minutes: Int(($0.duration / 60).rounded()), activeKcal: $0.activeKcal, meters: $0.meters)
            }
            row.checkIn = checkIn(day)
            return row
        }
        return HealthExport(days: days)
    }
}
