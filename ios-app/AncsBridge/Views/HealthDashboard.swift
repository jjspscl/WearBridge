import Charts
import Combine
import SwiftUI

struct HealthDashboard: View {
    @ObservedObject var directory: WatchDirectory
    let health: HealthSyncManager
    let selected: Bool
    @State private var historyRefresh = UUID()
    @Environment(\.scenePhase) private var scene

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let watch = directory.selected, let nonce = watch.nonce {
                        InstallationHistory(directory: directory, watch: watch, nonce: nonce, health: health,
                                            selected: selected, refresh: $historyRefresh)
                    } else {
                        ContentUnavailableView("Waiting for a watch", systemImage: "applewatch",
                            description: Text("Select a watch on Home and reconnect it to link its health history."))
                    }
                    Text("Sync status").font(.title2.bold())
                    HealthSyncCard(health: health)
                    Text("Open Device Status on your watch to check pending records and choose Sync Now. Records awaiting a save expire after 14 days. Battery readings are display only.")
                    Text("Review write permissions in Health → profile → Apps and Services → WearBridge.")
                }.padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Health")
            .refreshable { health.refreshAuthorization(); historyRefresh = UUID() }
            .privacySensitive()
        }
        // A change of watch or reinstall must also dismiss any open detail page.
        .id(directory.selected?.nonce)
        .overlay {
            if scene != .active {
                Color(.systemBackground).ignoresSafeArea()
                    .overlay { Label("Health", systemImage: "heart.fill").foregroundStyle(.secondary) }
            }
        }
    }
}

private struct InstallationHistory: View {
    @ObservedObject var directory: WatchDirectory
    let watch: WatchDirectory.Watch
    let nonce: UInt32
    let health: HealthSyncManager
    let selected: Bool
    @Environment(\.scenePhase) private var scene
    @State private var range = HistoryRange.week
    @State private var metric = HistoryMetric.steps
    @State private var snapshot: HistorySnapshot?
    @Binding var refresh: UUID
    @State private var loading = false
    @State private var failed = false
    @State private var loadedSave: Date?
    @State private var needsRefresh = false
    @State private var selectedDate: Date?
    private struct Request: Equatable {
        let range: HistoryRange
        let refresh: UUID
        let active: Bool
    }

    var body: some View {
        let request = Request(range: range, refresh: refresh, active: selected && scene == .active)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(watch.title, systemImage: "applewatch").font(.headline)
                Spacer()
                if loading { ProgressView().accessibilityLabel("Updating history") }
                Button { refresh = UUID() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(loading)
            }
            Text("Only records saved to Apple Health by WearBridge for this watch installation. Gaps can occur after restarts or while sync is pending.")
                .font(.footnote).foregroundStyle(.secondary)
            if let data = snapshot, data.range == range {
                today(data)
            }
            Text("History").font(.title2.bold())
            Picker("Date range", selection: $range) {
                ForEach(HistoryRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if let data = snapshot, data.range == range {
                trend(data)
                workouts(data)
                Text("Updated \(data.interval.end.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if failed {
                Text("Couldn’t load history. Unlock your iPhone and try Refresh.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            snapshot = nil
            refresh = UUID()
        }
        .onChange(of: metric) { _, _ in selectedDate = nil }
        .onChange(of: range) { _, _ in selectedDate = nil }
        // Schedule at most one follow-up per burst. A continuous stream of
        // successful saves cannot cancel a running query or postpone it forever.
        .onReceive(health.$lastSync.removeDuplicates()) { saved in
            if request.active && !needsRefresh && saved != loadedSave { needsRefresh = true }
        }
        .task(id: request.active && !loading && needsRefresh) {
            guard request.active, !loading, needsRefresh else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled else { return }
            refresh = UUID()
        }
        .task(id: request) {
            guard request.active else { loading = false; return }
            loading = true
            failed = false
            loadedSave = health.lastSync
            needsRefresh = false
            do {
                let next = try await HistorySnapshot.load(nonce: nonce, range: request.range)
                try Task.checkCancellation()
                guard directory.selected?.nonce == nonce else { return }
                snapshot = next
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                snapshot = nil
                failed = true
            }
            loading = false
        }
    }

    private func today(_ data: HistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Today").font(.title2.bold())
                Spacer()
                NavigationLink("Edit goals") { GoalEditor(directory: directory, watch: watch) }
            }
            ForEach(HistorySnapshot.chartMetrics, id: \.self) { item in
                let value = data.today[item]
                VStack(alignment: .leading, spacing: 5) {
                    LabeledContent(item.label, value: value.map(item.format) ?? empty(item, data))
                    if let target = watch.goals?[item.rawValue], target > 0 {
                        if let value {
                            ProgressView(value: min(1, value / Double(target))).tint(.teal)
                                .accessibilityLabel("\(item.label) goal")
                        }
                        Text("Daily goal: \(item.format(Double(target)))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            if let reading = data.latestHeartRate {
                LabeledContent("Latest heart rate", value: HistoryMetric.heartRate.format(reading.value))
                Text("Measured \(reading.start.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                LabeledContent("Heart rate · 24 hours", value: empty(.heartRate, data))
            }
            Text("Sleep counts measured core, deep and REM time since local midnight. Passive distance excludes workout samples.")
                .font(.footnote).foregroundStyle(.secondary)
        }.historyCard()
    }

    private func trend(_ data: HistorySnapshot) -> some View {
        let buckets = data.trends[metric] ?? []
        let monthly = data.range == .year
        let values = buckets.compactMap(\.value)
        let axisEnd = Calendar.current.dateInterval(of: monthly ? .month : .day, for: data.interval.end)?.end ?? data.interval.end
        let picked = selectedDate.flatMap { date in
            buckets.first { Calendar.current.isDate($0.date, equalTo: date, toGranularity: monthly ? .month : .day) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            Picker("Metric", selection: $metric) {
                ForEach(HistorySnapshot.chartMetrics, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.menu)
            if values.isEmpty {
                Text(empty(metric, data)).foregroundStyle(.secondary)
            } else {
                Text("\(monthly ? "Monthly" : "Daily") totals · \(metric.unit)").font(.subheadline.bold())
                if let picked, let value = picked.value {
                    Text("\(period(picked.date, monthly: monthly)): \(metric.format(value))")
                        .font(.subheadline.monospacedDigit())
                } else {
                    Text("Drag across the chart to read a value.").font(.caption).foregroundStyle(.secondary)
                }
                Chart(buckets) { bucket in
                    if let value = bucket.value {
                        BarMark(x: .value("Period", bucket.date, unit: monthly ? .month : .day),
                                y: .value(metric.unit, value))
                            .foregroundStyle(picked?.id == bucket.id ? Color.teal : Color.teal.opacity(0.55))
                            .accessibilityLabel(period(bucket.date, monthly: monthly))
                            .accessibilityValue(metric.format(value))
                    }
                }
                .chartXSelection(value: $selectedDate)
                .chartXScale(domain: data.interval.start...axisEnd)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .frame(height: 170)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(metric.label) chart. Drag to read values, or use the list below.")
                Text("\(metric.format(values.reduce(0, +))) across \(values.count) of \(buckets.count) \(monthly ? "months" : "days") with data. The current period is incomplete.")
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("Show values") {
                    ForEach(buckets.reversed()) { bucket in
                        LabeledContent(period(bucket.date, monthly: monthly), value: bucket.value.map(metric.format) ?? "No data")
                    }
                }
            }
        }.historyCard()
    }

    private func workouts(_ data: HistorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Workouts").font(.title2.bold())
            if data.workouts.isEmpty { Text(empty(.workouts, data)).foregroundStyle(.secondary) }
            ForEach(data.workouts.prefix(5)) { workout in workoutLink(workout) }
            if data.workouts.count > 5 {
                NavigationLink("All \(data.workouts.count) workouts") {
                    List(data.workouts) { workoutLink($0) }.navigationTitle("Workouts")
                }
            }
        }.historyCard()
    }

    private func workoutLink(_ workout: HistoryWorkout) -> some View {
        NavigationLink {
            List {
                Section("WearBridge · \(watch.title)") {
                    LabeledContent("Started", value: workout.start.formatted())
                    LabeledContent("Ended", value: workout.end.formatted())
                    LabeledContent("Duration", value: Duration.seconds(workout.duration).formatted(.time(pattern: .hourMinuteSecond)))
                    LabeledContent("Active energy", value: workout.activeKcal.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) kcal" } ?? "Unavailable")
                    LabeledContent("Distance", value: workout.meters.map(HistoryMetric.meters.format) ?? "Unavailable")
                }
                Section {
                    NavigationLink {
                        WorkoutRouteView(workout: workout, nonce: nonce, directory: directory)
                    } label: { Label("View saved route", systemImage: "map") }
                } footer: {
                    Text("Loads the saved GPS track only when opened. No live location required.")
                }
                Text("Only saved workout statistics are shown. Walking, running and hiking distance may be recorded separately as passive distance.")
            }.navigationTitle(workout.title)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(workout.title).font(.headline)
                    Text(workout.start.formatted()).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
        }
    }

    private func period(_ date: Date, monthly: Bool) -> String {
        monthly ? date.formatted(.dateTime.month().year()) : date.formatted(date: .abbreviated, time: .omitted)
    }

    private func empty(_ item: HistoryMetric, _ data: HistorySnapshot) -> String {
        data.unavailable.contains(item) ? "Unavailable · try refreshing" : "No synced data"
    }
}

private struct GoalEditor: View {
    @ObservedObject var directory: WatchDirectory
    let watch: WatchDirectory.Watch
    @Environment(\.dismiss) private var dismiss
    @State private var targets: [HistoryMetric: String]
    private let metrics: [HistoryMetric] = [.steps, .flights, .meters]

    init(directory: WatchDirectory, watch: WatchDirectory.Watch) {
        self.directory = directory
        self.watch = watch
        _targets = State(initialValue: Dictionary(uniqueKeysWithValues: metrics.map {
            ($0, watch.goals?[$0.rawValue].map(String.init) ?? "")
        }))
    }

    var body: some View {
        Form {
            Section {
                ForEach(metrics, id: \.self) { metric in
                    LabeledContent(metric.unit) {
                        TextField("Off", text: Binding(get: { targets[metric] ?? "" }, set: { targets[metric] = $0 }))
                            .accessibilityLabel(metric.unit).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                }
            } header: { Text(watch.title) } footer: {
                Text("Enter a whole number from 1 to 100,000. Leave a field empty to turn off that goal. Goals are saved on this iPhone for this watch.")
            }
        }
        .navigationTitle("Daily goals")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    for metric in metrics {
                        directory.setGoal(Int(targets[metric] ?? ""), for: metric, watch: watch.id)
                    }
                    dismiss()
                }.disabled(targets.values.contains { !$0.isEmpty && !(1...100_000).contains(Int($0) ?? 0) })
            }
        }
    }
}

private extension HistoryMetric {
    var unit: String {
        switch self {
        case .meters: return "Meters"
        case .sleep: return "Hours"
        default: return label
        }
    }

    func format(_ value: Double) -> String {
        switch self {
        case .meters: return "\(value.formatted(.number.precision(.fractionLength(0...2)))) m"
        case .sleep: return Duration.seconds(value * 3600).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        case .heartRate: return "\(value.formatted()) bpm"
        default: return value.formatted()
        }
    }
}

private extension View {
    func historyCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}
