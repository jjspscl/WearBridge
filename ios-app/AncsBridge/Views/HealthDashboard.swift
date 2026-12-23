import Charts
import Combine
import SwiftUI

struct HealthDashboard: View {
    @ObservedObject var directory: WatchDirectory
    let health: HealthSyncManager
    let selected: Bool
    @State private var historyRefresh = UUID()
    @State private var showingSync = false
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
                    Text("Open Device Status on your watch to check pending records and choose Sync Now. Records awaiting a save expire after 14 days. Battery readings are display only.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Health")
            .refreshable { health.refreshAuthorization(); historyRefresh = UUID() }
            .privacySensitive()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let nonce = directory.selected?.nonce {
                        NavigationLink { HealthExportView(nonce: nonce) } label: {
                            Label("Export", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button { showingSync = true } label: {
                        Label("Sync and permissions", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            .sheet(isPresented: $showingSync) { SyncSheet(health: health) }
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

/// Sync status, grants and write-permission guidance, opened from the toolbar.
private struct SyncSheet: View {
    let health: HealthSyncManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HealthSyncCard(health: health)
                    Text("Review write permissions in Health → profile → Apps and Services → WearBridge.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }
            .navigationTitle("Sync and permissions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct InstallationHistory: View {
    @ObservedObject var directory: WatchDirectory
    let watch: WatchDirectory.Watch
    let nonce: UInt32
    @ObservedObject var health: HealthSyncManager
    let selected: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var range = HistoryRange.week
    @State private var snapshot: HistorySnapshot?
    @State private var nights: [SleepNight] = []
    @Binding var refresh: UUID
    @State private var loading = false
    @State private var failed = false
    @State private var loadedSave: Date?
    @State private var needsRefresh = false

    /// Nights needed before the coach has enough data.
    static let coachMinimumNights = SleepCoachEngine.minimumNights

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
            rangePicker
            if let data = snapshot, data.range == range {
                todayCard(data)
                lastNightCard(data)
                heartCard(data)
                workoutsCard(data)
                coachCard
                NavigationLink { HealthTrendDetail(snapshot: data, watch: watch, metric: .steps) } label: {
                    Label("Trends and daily values", systemImage: "chart.bar.xaxis")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .historyCard()
                }
                .buttonStyle(.plain)
                Text("Updated \(data.interval.end.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if failed {
                Text("Couldn’t load history. Unlock your iPhone and try Refresh.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            snapshot = nil
            nights = []
            refresh = UUID()
        }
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
        // One coalesced read per request. Totals and nights come from the same result.
        .task(id: request) {
            guard request.active else { loading = false; return }
            loading = true
            failed = false
            loadedSave = health.lastSync
            needsRefresh = false
            do {
                let bundle = try await HistorySnapshot.loadBundle(nonce: nonce, range: request.range)
                try Task.checkCancellation()
                guard directory.selected?.nonce == nonce else { return }
                snapshot = bundle.snapshot
                nights = bundle.nights
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                snapshot = nil
                nights = []
                failed = true
            }
            loading = false
        }
    }

    /// Menu style at accessibility text sizes, so long labels never truncate.
    @ViewBuilder private var rangePicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("Date range", selection: $range) {
                ForEach(HistoryRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
        } else {
            Picker("Date range", selection: $range) {
                ForEach(HistoryRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Nights

    private var now: Date { Date() }

    /// Today and the preceding 30 wake days.
    private var earliestNightDay: Date {
        Calendar.current.date(byAdding: .day, value: -30, to: Calendar.current.startOfDay(for: now)) ?? now
    }

    private var lastNight: SleepNight? {
        nights.last { Calendar.current.isDateInToday($0.day) && $0.end <= now }
    }

    /// Coach receives at least the last 14 calendar days, even on the 7-day range.
    private var coachNights: [SleepNight] {
        SleepCoachEngine.countedNights(nights, now: now, calendar: .current)
    }

    // MARK: - Cards

    private func cardLabel<Content: View>(title: String, systemImage: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: systemImage).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            content()
        }
        .historyCard()
    }

    /// Active energy counts saved workouts only. Total calories are not imported.
    private func todayCard(_ data: HistorySnapshot) -> some View {
        let todays = data.workouts.filter { Calendar.current.isDateInToday($0.start) }
        let kcal = todays.compactMap(\.activeKcal).reduce(0, +)
        return NavigationLink {
            TodayDetail(directory: directory, watch: watch, snapshot: data, nonce: nonce)
        } label: {
            cardLabel(title: "Today", systemImage: "flame") {
                ForEach(HistorySnapshot.chartMetrics.filter { $0 != .sleep }, id: \.self) { item in
                    LabeledContent(item.label, value: data.today[item].map(item.format) ?? empty(item, data))
                }
                LabeledContent("Active energy (workouts)",
                               value: todays.contains { $0.activeKcal != nil } ? "\(Int(kcal.rounded())) kcal" : "None saved")
                if let latest = data.latestHeartRate, Calendar.current.isDateInToday(latest.start) {
                    LabeledContent("Latest heart rate", value: "\(HistoryMetric.heartRate.format(latest.value)) · \(timeText(latest.start))")
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens today's details")
    }

    private func lastNightCard(_ data: HistorySnapshot) -> some View {
        NavigationLink {
            SleepNightsDetail(nights: nights, earliest: earliestNightDay)
        } label: {
            cardLabel(title: "Last night", systemImage: "bed.double") {
                if let night = lastNight {
                    LabeledContent("Wake day", value: historyPeriodLabel(night.day, monthly: false))
                    LabeledContent("Asleep", value: formatAsleep(night.duration))
                    LabeledContent("Period", value: "\(timeText(night.start)) – \(timeText(night.end))")
                    LabeledContent("Awake", value: night.awakeMinutes.map { "\(Int($0.rounded())) min" } ?? "Not measured")
                    Text(sourceCaption(night)).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(empty(.sleep, data)). Open to pick an older night.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func sourceCaption(_ night: SleepNight) -> String {
        switch night.sourceKind {
        case .measured: return "Measured sleep"
        case .detected: return "Detected by watch · no stages"
        case .mixed: return "Measured and detected · stages for measured periods only"
        }
    }

    private func heartCard(_ data: HistorySnapshot) -> some View {
        let overnight = lastNight?.heart ?? []
        let values = overnight.map(\.value)
        return NavigationLink {
            HeartHistoryDetail(snapshot: data, nights: nights, earliest: earliestNightDay)
        } label: {
            cardLabel(title: "Heart", systemImage: "heart") {
                if let low = values.min(), let high = values.max() {
                    let average = values.reduce(0, +) / Double(values.count)
                    LabeledContent("Overnight low", value: HistoryMetric.heartRate.format(low))
                    LabeledContent("Average", value: HistoryMetric.heartRate.format(average))
                    LabeledContent("High", value: HistoryMetric.heartRate.format(high))
                    Text("\(overnight.count) asleep samples. Curve gaps mean nothing was saved then.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(data.latestHeartRate == nil ? empty(.heartRate, data) : "No overnight heart rate for last night.")
                        .foregroundStyle(.secondary)
                }
                if let latest = data.latestHeartRate {
                    LabeledContent("Latest (24 h)", value: "\(HistoryMetric.heartRate.format(latest.value)) · \(timeText(latest.start))")
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func workoutsCard(_ data: HistorySnapshot) -> some View {
        NavigationLink {
            WorkoutsDetail(workouts: data.workouts, unavailable: data.unavailable.contains(.workouts),
                           watchTitle: watch.title, nonce: nonce, directory: directory)
        } label: {
            cardLabel(title: "Workouts", systemImage: "figure.run") {
                if let latest = data.workouts.first {
                    LabeledContent("Count", value: "\(data.workouts.count)")
                    Text("Latest: \(latest.title), \(latest.start.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(empty(.workouts, data)).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var coachCard: some View {
        let count = coachNights.count
        let ready = count >= Self.coachMinimumNights
        let label = cardLabel(title: "Coach", systemImage: "sparkles") {
            ProgressView(value: Double(min(count, Self.coachMinimumNights)), total: Double(Self.coachMinimumNights))
                .tint(.teal)
                .accessibilityLabel("Saved nights progress")
                .accessibilityValue("\(min(count, Self.coachMinimumNights)) of \(Self.coachMinimumNights)")
            Text(ready
                ? "\(count) completed nights in the last 14 days."
                : "Needs \(Self.coachMinimumNights) saved nights in the last 14 days. You have \(count).")
                .font(.caption).foregroundStyle(.secondary)
        }
        return NavigationLink { SleepCoachView(nights: coachNights, nonce: nonce) } label: { label }
            .buttonStyle(.plain)
    }

    private func empty(_ item: HistoryMetric, _ data: HistorySnapshot) -> String {
        if data.unavailable.contains(item) { return "Unavailable · try refreshing" }
        let permission: HealthMetric = switch item {
        case .steps: .steps
        case .meters: .distanceWalkingRunning
        case .flights: .floors
        case .heartRate: .heartRate
        case .sleep, .awake: .sleep
        case .workouts: .workout
        }
        if health.deniedMetrics.contains(permission) { return "Check write access in Sync and permissions" }
        switch item {
        case .sleep: return "No saved night yet. Sleep detection needs watch support and Physical activity access"
        case .heartRate: return "No recent reading. Check background sensor access on the watch"
        case .workouts: return "No saved workouts. Import requires Health Connect on the watch"
        default: return "No synced data"
        }
    }
}

/// Every saved workout in the range: duration chart with drag selection, then list and routes.
private struct WorkoutsDetail: View {
    let workouts: [HistoryWorkout]
    let unavailable: Bool
    let watchTitle: String
    let nonce: UInt32
    @ObservedObject var directory: WatchDirectory
    @State private var selectedDate: Date?

    var body: some View {
        List {
            if workouts.isEmpty {
                Section {
                    ContentUnavailableView("No workouts in this range", systemImage: "figure.run",
                        description: Text(unavailable
                            ? "Workouts could not be read. Try refreshing."
                            : "Workouts saved by WearBridge appear here."))
                }
            } else {
                Section {
                    Chart(workouts) { workout in
                        BarMark(x: .value("Day", workout.start, unit: .day),
                                y: .value("Minutes", workout.duration / 60))
                            .foregroundStyle(picked(workout) ? Color.teal : Color.teal.opacity(0.55))
                            .accessibilityLabel("\(workout.title), \(workout.start.formatted(date: .abbreviated, time: .omitted))")
                            .accessibilityValue("\(Int((workout.duration / 60).rounded())) minutes")
                    }
                    .chartXSelection(value: $selectedDate)
                    .frame(height: 170)
                    if let readout = readout {
                        Text(readout).font(.subheadline.monospacedDigit())
                    } else {
                        Text("Drag across a day to see its workouts. Bars show each workout’s duration in minutes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Workouts") {
                    ForEach(workouts) { workout in
                        NavigationLink {
                            WorkoutDetail(workout: workout, watchTitle: watchTitle, nonce: nonce, directory: directory)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(workout.title).font(.headline)
                                Text(workout.start.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Workouts")
    }

    private func picked(_ workout: HistoryWorkout) -> Bool {
        guard let selectedDate else { return false }
        return Calendar.current.isDate(workout.start, inSameDayAs: selectedDate)
    }

    private var readout: String? {
        guard selectedDate != nil else { return nil }
        let selected = workouts.filter(picked)
        if selected.isEmpty { return "No workouts saved on this day." }
        return selected.map { workout in
            "\(workout.title) · \(Int((workout.duration / 60).rounded())) min · \(workout.start.formatted(date: .abbreviated, time: .shortened))"
        }.joined(separator: "\n")
    }
}

/// One workout's saved statistics and its route link (route loads only when opened).
private struct WorkoutDetail: View {
    let workout: HistoryWorkout
    let watchTitle: String
    let nonce: UInt32
    @ObservedObject var directory: WatchDirectory

    var body: some View {
        List {
            Section("WearBridge · \(watchTitle)") {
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
        }
        .navigationTitle(workout.title)
    }
}

/// Today's passive totals, latest heart rate, workout energy, trend links and goals.
private struct TodayDetail: View {
    @ObservedObject var directory: WatchDirectory
    let watch: WatchDirectory.Watch
    let snapshot: HistorySnapshot
    let nonce: UInt32

    init(directory: WatchDirectory, watch: WatchDirectory.Watch, snapshot: HistorySnapshot, nonce: UInt32) {
        self.directory = directory
        self.watch = watch
        self.snapshot = snapshot
        self.nonce = nonce
    }

    var body: some View {
        let todays = snapshot.workouts.filter { Calendar.current.isDateInToday($0.start) }
        let kcal = todays.compactMap(\.activeKcal).reduce(0, +)
        List {
            Section {
                ForEach(HistorySnapshot.chartMetrics.filter { $0 != .sleep }, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(item.label, value: snapshot.today[item].map(item.format) ?? "No synced data")
                        if let target = watch.goals?[item.rawValue], target > 0 {
                            if let value = snapshot.today[item] {
                                ProgressView(value: min(1, value / Double(target))).tint(.teal)
                                    .accessibilityLabel("\(item.label) goal")
                            }
                            Text("Daily goal: \(item.format(Double(target)))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Active energy from workouts",
                               value: todays.contains { $0.activeKcal != nil } ? "\(Int(kcal.rounded())) kcal" : "None saved")
                if let latest = snapshot.latestHeartRate {
                    LabeledContent("Latest heart rate",
                                   value: "\(HistoryMetric.heartRate.format(latest.value)) · \(timeText(latest.start))")
                } else {
                    LabeledContent("Latest heart rate", value: "None in 24 hours")
                }
            } footer: {
                Text("Total calories are not imported. Active energy counts saved workouts only.")
            }
            Section("Trends") {
                ForEach(HistorySnapshot.chartMetrics, id: \.self) { item in
                    NavigationLink(item.label) {
                        HealthTrendDetail(snapshot: snapshot, watch: watch, metric: item)
                    }
                }
            }
            Section {
                NavigationLink("Edit goals") { GoalEditor(directory: directory, watch: watch) }
            }
        }
        .navigationTitle("Today")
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

extension HistoryMetric {
    var unit: String {
        switch self {
        case .meters: return "Meters"
        case .sleep, .awake: return "Hours"
        default: return label
        }
    }

    func format(_ value: Double) -> String {
        switch self {
        case .meters: return "\(value.formatted(.number.precision(.fractionLength(0...2)))) m"
        case .sleep, .awake: return formatAsleep(value * 3600)
        case .heartRate: return "\(value.formatted()) bpm"
        default: return value.formatted()
        }
    }
}

extension View {
    func historyCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}
