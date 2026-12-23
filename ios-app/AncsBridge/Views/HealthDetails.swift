import Charts
import SwiftUI

/// Shared period label for trend buckets (day or month).
func historyPeriodLabel(_ date: Date, monthly: Bool) -> String {
    monthly ? date.formatted(.dateTime.month().year()) : date.formatted(date: .abbreviated, time: .omitted)
}

/// Asleep-time text, e.g. "7 hr 12 min".
func formatAsleep(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}

/// Clock time in the receiving iPhone's zone.
func timeText(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
}

/// Trend chart for one metric: selection readout, average, daily goal and day drill-down.
struct HealthTrendDetail: View {
    let snapshot: HistorySnapshot
    let watch: WatchDirectory.Watch
    @State private var metric: HistoryMetric
    @State private var selectedDate: Date?

    init(snapshot: HistorySnapshot, watch: WatchDirectory.Watch, metric: HistoryMetric) {
        self.snapshot = snapshot
        self.watch = watch
        _metric = State(initialValue: metric)
    }

    var body: some View {
        let buckets = snapshot.trends[metric] ?? []
        let monthly = snapshot.range == .year
        let unit: Calendar.Component = monthly ? .month : .day
        let values = buckets.compactMap(\.value)
        let average = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        // Goals are daily targets: never drawn against monthly totals.
        let goal = monthly ? nil : watch.goals?[metric.rawValue].map(Double.init)
        let picked = selectedDate.flatMap { date in
            buckets.first { Calendar.current.isDate($0.date, equalTo: date, toGranularity: unit) }
        }
        let axisEnd = Calendar.current.dateInterval(of: unit, for: snapshot.interval.end)?.end ?? snapshot.interval.end

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Metric", selection: $metric) {
                    ForEach(HistorySnapshot.chartMetrics, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)

                if values.isEmpty {
                    ContentUnavailableView("No synced data", systemImage: "chart.bar",
                        description: Text(snapshot.unavailable.contains(metric)
                            ? "Unavailable. Try refreshing." : "Nothing was saved for this period."))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if let picked, let value = picked.value {
                            Text("\(historyPeriodLabel(picked.date, monthly: monthly)): \(metric.format(value))")
                                .font(.headline.monospacedDigit())
                        } else {
                            Text("Drag across the chart or pick a day below to read a value.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let average {
                            Text("Average \(metric.format(average)) per \(monthly ? "month" : "day") with data")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                    Chart {
                        ForEach(buckets) { bucket in
                            if let value = bucket.value {
                                BarMark(x: .value("Period", bucket.date, unit: unit), y: .value(metric.unit, value))
                                    .foregroundStyle(picked?.id == bucket.id ? Color.teal : Color.teal.opacity(0.55))
                                    .accessibilityLabel(historyPeriodLabel(bucket.date, monthly: monthly))
                                    .accessibilityValue(metric.format(value))
                            }
                        }
                        if let goal, goal > 0 {
                            RuleMark(y: .value("Daily goal", goal))
                                .foregroundStyle(.orange)
                                .lineStyle(StrokeStyle(dash: [4, 3]))
                        }
                        if let average {
                            RuleMark(y: .value("Average", average))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartXSelection(value: $selectedDate)
                    .chartXScale(domain: snapshot.interval.start...axisEnd)
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                    .frame(height: 200)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(metric.label) chart. Drag to read values, or use the day list below.")

                    Text("\(metric.format(values.reduce(0, +))) across \(values.count) of \(buckets.count) \(monthly ? "months" : "days") with data. The current period is incomplete.")
                        .font(.footnote).foregroundStyle(.secondary)

                    Text(monthly ? "Months" : "Days").font(.headline)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(buckets.reversed()) { bucket in
                            NavigationLink {
                                DayDetail(date: bucket.date, monthly: monthly, snapshot: snapshot)
                            } label: {
                                LabeledContent(historyPeriodLabel(bucket.date, monthly: monthly),
                                               value: bucket.value.map(metric.format) ?? "No data")
                                    .padding(.vertical, 6)
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Trends")
        .background(Color(.systemGroupedBackground))
    }
}

/// Drill-down for one period: every chart metric for that day or month.
private struct DayDetail: View {
    let date: Date
    let monthly: Bool
    let snapshot: HistorySnapshot

    var body: some View {
        List {
            Section {
                ForEach(HistorySnapshot.chartMetrics, id: \.self) { item in
                    let bucket = snapshot.trends[item]?.first {
                        Calendar.current.isDate($0.date, equalTo: date, toGranularity: monthly ? .month : .day)
                    }
                    let value = bucket?.value
                    LabeledContent(item.label, value: value.map(item.format) ?? "No data")
                }
            } footer: {
                Text("Daily sleep totals split asleep periods at midnight. Nights group them by wake day. Watch-detected sleep has no stages.")
            }
        }
        .navigationTitle(historyPeriodLabel(date, monthly: monthly))
    }
}

struct HeartHistoryDetail: View {
    let snapshot: HistorySnapshot
    let nights: [SleepNight]
    let earliest: Date
    @State private var days = 7
    @State private var selection: Date?

    var body: some View {
        let daily = snapshot.heartByDay.suffix(days)
        let values = daily.compactMap(\.value)
        let selected = selection.flatMap { date in daily.first { Calendar.current.isDate($0.date, inSameDayAs: date) } }
        List {
            Section("Overnight") {
                if let night = nights.last, Calendar.current.isDateInToday(night.day) {
                    NavigationLink("Last night’s curve") { SleepNightDetail(night: night) }
                }
                NavigationLink("Browse nights") { SleepNightsDetail(nights: nights, earliest: earliest) }
            }
            Section("Last reading each day") {
                Picker("Period", selection: $days) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .pickerStyle(.segmented)
                .onChange(of: days) { selection = nil }
                if values.isEmpty {
                    Text(snapshot.unavailable.contains(.heartRate) ? "Couldn’t read heart rate. Try refreshing." :
                        "No readings for this period. Check sensor access and sync on the watch.")
                } else {
                    Chart(daily) { day in
                        if let bpm = day.value {
                            PointMark(x: .value("Day", day.date, unit: .day), y: .value("bpm", bpm))
                                .symbolSize(selected?.date == day.date ? 90 : 35)
                                .foregroundStyle(.pink)
                                .accessibilityLabel(historyPeriodLabel(day.date, monthly: false))
                                .accessibilityValue(HistoryMetric.heartRate.format(bpm))
                        }
                    }
                    .frame(height: 160)
                    .chartXScale(domain: (daily.first?.date ?? snapshot.interval.start)...snapshot.interval.end)
                    .chartXSelection(value: $selection)
                    if let selected {
                        LabeledContent(historyPeriodLabel(selected.date, monthly: false),
                                       value: selected.value.map(HistoryMetric.heartRate.format) ?? "No data")
                    }
                    LabeledContent("Average of last readings",
                                   value: HistoryMetric.heartRate.format(values.reduce(0, +) / Double(values.count)))
                    DisclosureGroup("Daily values") {
                        ForEach(daily.reversed()) { day in
                            LabeledContent(historyPeriodLabel(day.date, monthly: false),
                                           value: day.value.map(HistoryMetric.heartRate.format) ?? "No data")
                        }
                    }
                }
            }
        }
        .navigationTitle("Heart")
    }
}

/// Pick any wake day in the last 31 days, or browse every saved night.
struct SleepNightsDetail: View {
    let nights: [SleepNight]
    let earliest: Date
    @State private var pickedDay: Date

    init(nights: [SleepNight], earliest: Date, now: Date = Date()) {
        self.nights = nights
        self.earliest = earliest
        _pickedDay = State(initialValue: Calendar.current.startOfDay(for: now))
    }

    var body: some View {
        List {
            Section {
                DatePicker("Wake day", selection: $pickedDay, in: earliest...Date(), displayedComponents: .date)
            } footer: {
                Text("Choose any wake day in the last 31 days. Days without a saved night show no data.")
            }
            Section("Selected day") {
                if let night = nights.first(where: { Calendar.current.isDate($0.day, inSameDayAs: pickedDay) }) {
                    NavigationLink {
                        SleepNightDetail(night: night)
                    } label: {
                        LabeledContent(historyPeriodLabel(night.day, monthly: false), value: formatAsleep(night.duration))
                    }
                } else {
                    Text("No saved sleep for this wake day.").foregroundStyle(.secondary)
                }
            }
            Section("All saved nights") {
                if nights.isEmpty {
                    Text("No saved nights in the last 31 days.").foregroundStyle(.secondary)
                }
                ForEach(nights.reversed()) { night in
                    NavigationLink {
                        SleepNightDetail(night: night)
                    } label: {
                        LabeledContent(historyPeriodLabel(night.day, monthly: false), value: formatAsleep(night.duration))
                    }
                }
            }
        }
        .navigationTitle("Nights")
    }
}

/// One night: asleep timeline and stage lanes, heart curve, and tables for every value.
/// Both charts read by drag. The tables repeat the same values for assistive technology.
struct SleepNightDetail: View {
    let night: SleepNight
    @State private var selectedTime: Date?
    @State private var selectedHeartTime: Date?

    private static let lanes = ["Asleep", HistorySleepStage.light.label, HistorySleepStage.deep.label, HistorySleepStage.rem.label]

    var body: some View {
        List {
            Section {
                LabeledContent("Wake day", value: historyPeriodLabel(night.day, monthly: false))
                LabeledContent("Asleep", value: formatAsleep(night.duration))
                LabeledContent("Window", value: "\(timeText(night.start)) – \(timeText(night.end))")
                LabeledContent("Awake", value: night.awakeMinutes.map { "\(Int($0.rounded())) min" } ?? "Not measured")
                LabeledContent("Source", value: sourceLabel)
            } footer: {
                Text(sourceNote)
            }

            Section("Sleep timeline") {
                timelineChart
                    .frame(height: 170)
                Text(timelineReadout)
                    .font(.subheadline.monospacedDigit())
                    .accessibilityLabel("Selected period: \(timelineReadout)")
                DisclosureGroup("Periods as a table") {
                    ForEach(Array(night.intervals.enumerated()), id: \.offset) { _, span in
                        LabeledContent("Asleep", value: "\(timeText(span.start)) – \(timeText(span.end))")
                    }
                    ForEach(Array(night.stages.enumerated()), id: \.offset) { _, span in
                        LabeledContent(span.stage.label, value: "\(timeText(span.interval.start)) – \(timeText(span.interval.end))")
                    }
                }
            }

            if !night.stages.isEmpty {
                Section("Measured stage minutes") {
                    ForEach(HistorySleepStage.allCases, id: \.self) { stage in
                        let minutes = night.stages.filter { $0.stage == stage }.reduce(0.0) { $0 + $1.interval.duration / 60 }
                        if minutes > 0 {
                            LabeledContent(stage.label, value: "\(Int(minutes.rounded())) min")
                        }
                    }
                }
            }

            Section {
                if night.heart.isEmpty {
                    Text("No heart rate saved while asleep.").foregroundStyle(.secondary)
                } else {
                    heartChart
                        .frame(height: 170)
                    Text(heartReadout)
                        .font(.subheadline.monospacedDigit())
                    DisclosureGroup("Samples as a table") {
                        ForEach(night.heart, id: \.syncID) { sample in
                            LabeledContent(timeText(sample.start), value: HistoryMetric.heartRate.format(sample.value))
                        }
                    }
                }
            } header: {
                Text("Heart rate")
            } footer: {
                Text("Only samples inside asleep periods are shown. Gaps are left blank, not interpolated.")
            }
        }
        .navigationTitle("Night")
    }

    private var sourceLabel: String {
        switch night.sourceKind {
        case .measured: return "Measured sleep"
        case .detected: return "Detected by watch"
        case .mixed: return "Measured and detected"
        }
    }

    private var sourceNote: String {
        switch night.sourceKind {
        case .measured: return "Stages come from saved measured sleep records."
        case .detected: return "Detected by watch. No stages are shown. Apple Health controls how its source appears."
        case .mixed: return "Mixed sources. Stages cover only measured periods. Detected periods have no stages."
        }
    }

    private var timelineChart: some View {
        Chart {
            ForEach(Array(night.intervals.enumerated()), id: \.offset) { _, span in
                RectangleMark(
                    xStart: .value("Start", span.start),
                    xEnd: .value("End", span.end),
                    y: .value("Lane", Self.lanes[0]),
                    height: .ratio(0.8)
                )
                .foregroundStyle(.gray.opacity(0.45))
            }
            ForEach(Array(night.stages.enumerated()), id: \.offset) { _, span in
                RectangleMark(
                    xStart: .value("Start", span.interval.start),
                    xEnd: .value("End", span.interval.end),
                    y: .value("Lane", span.stage.label),
                    height: .ratio(0.8)
                )
                .foregroundStyle(Self.color(span.stage))
            }
            if let selectedTime {
                RuleMark(x: .value("Selected", selectedTime)).foregroundStyle(.primary.opacity(0.5))
            }
        }
        .chartYScale(domain: night.stages.isEmpty ? ["Asleep"] : Self.lanes)
        .chartXScale(domain: night.start...max(night.end, night.start.addingTimeInterval(1)))
        .chartXSelection(value: $selectedTime)
        .accessibilityLabel("Sleep timeline \(sourceLabel). Drag to read a period.")
    }

    private var timelineReadout: String {
        guard let time = selectedTime else { return "Drag across the timeline to read a period." }
        if let stage = night.stages.first(where: { $0.interval.start <= time && time < $0.interval.end }) {
            return "\(stage.stage.label) · \(timeText(stage.interval.start)) – \(timeText(stage.interval.end))"
        }
        if let span = night.intervals.first(where: { $0.start <= time && time < $0.end }) {
            return night.sourceKind == .detected
                ? "Detected asleep, no stages · \(timeText(span.start)) – \(timeText(span.end))"
                : "Asleep, no stage recorded · \(timeText(span.start)) – \(timeText(span.end))"
        }
        return "Outside asleep periods at \(timeText(time))"
    }

    private var heartChart: some View {
        let points = HeartCurvePoint.points(night.heart, intervals: night.intervals)
        return Chart {
            ForEach(points) { point in
                LineMark(x: .value("Time", point.date), y: .value("bpm", point.bpm),
                         series: .value("Segment", point.segment))
                    .foregroundStyle(.pink)
                PointMark(x: .value("Time", point.date), y: .value("bpm", point.bpm))
                    .foregroundStyle(.pink)
                    .symbolSize(12)
            }
            if let selectedHeartTime, let nearest = night.nearestHeart(to: selectedHeartTime) {
                RuleMark(x: .value("Selected", nearest.start)).foregroundStyle(.primary.opacity(0.5))
            }
        }
        .chartXScale(domain: night.start...max(night.end, night.start.addingTimeInterval(1)))
        .chartXSelection(value: $selectedHeartTime)
        .accessibilityLabel("Overnight heart rate curve. Drag to read a sample, or use the table below.")
    }

    private var heartReadout: String {
        guard let time = selectedHeartTime else { return "Drag across the curve to read a sample." }
        guard let sample = night.nearestHeart(to: time) else {
            return "No nearby asleep reading at \(timeText(time))."
        }
        return "\(HistoryMetric.heartRate.format(sample.value)) at \(timeText(sample.start))"
    }

    private static func color(_ stage: HistorySleepStage) -> Color {
        switch stage {
        case .light: return .indigo.opacity(0.6)
        case .deep: return .indigo
        case .rem: return .purple
        }
    }
}

/// One point on the heart-rate curve. `segment` changes at gaps and at sleep-interval
/// boundaries, so the line is never drawn across missing data or between asleep periods.
struct HeartCurvePoint: Identifiable {
    let id: Int
    let segment: Int
    let date: Date
    let bpm: Double

    /// Half-open asleep check `[start, end)`. Samples outside every interval are dropped.
    static func points(_ samples: [HistorySample], intervals: [DateInterval],
                       maxGap: TimeInterval = 20 * 60) -> [HeartCurvePoint] {
        var output: [HeartCurvePoint] = []
        var segment = 0
        var previousStart: Date?
        var previousIndex: Int?
        for sample in samples.sorted(by: { $0.start < $1.start }) {
            guard let index = intervals.firstIndex(where: { $0.start <= sample.start && sample.start < $0.end }) else {
                continue
            }
            if let prior = previousStart,
               sample.start.timeIntervalSince(prior) > maxGap || index != previousIndex {
                segment += 1
            }
            previousStart = sample.start
            previousIndex = index
            output.append(HeartCurvePoint(id: output.count, segment: segment, date: sample.start, bpm: sample.value))
        }
        return output
    }
}
