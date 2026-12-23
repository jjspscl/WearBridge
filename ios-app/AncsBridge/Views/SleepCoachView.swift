import SwiftUI

/// iPhone sleep coach. Wellness guidance only; not medical advice.
struct SleepCoachView: View {
    let nights: [SleepNight]
    let nonce: UInt32

    @State private var state = CoachState()
    @State private var draft = CoachSurvey()
    @State private var loaded = false
    @State private var notice: String?
    @State private var confirmReset = false
    @State private var editingAnswers = false

    private var calendar: Calendar { .current }

    var body: some View {
        let now = Date()
        let eligible = isEligible(now: now)
        List {
            Section {
                Text("Wellness guidance from your watch data. Not medical advice. Talk to a clinician about persistent sleep problems.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !eligible {
                notEnoughSection
            } else if state.survey == nil {
                answersSection(now: now)
            } else {
                planSection(now: now)
                finalSection(now: now)
                checkInSection(now: now)
                energySection(now: now)
                scoreSection(now: now)
                guidanceSection(now: now)
                axesSection(now: now)
                insightsSection(now: now)
                reportSection(now: now)
                answersSection(now: now)
            }

            remindersSection(eligible: eligible && state.survey != nil)

            if let notice {
                Section { Text(notice).foregroundStyle(.secondary) }
            }

            Section {
                Button("Delete coach data", role: .destructive) { confirmReset = true }
            }
        }
        .navigationTitle("Sleep coach")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            load()
            draft = state.survey ?? CoachSurvey()
            editingAnswers = state.survey == nil
        }
        .task(id: reconcileKey(now: now, eligible: eligible)) {
            await reconcile(now: Date(), eligible: isEligible(now: Date()))
        }
        .confirmationDialog("Delete all sleep coach data for this watch?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { reset() }
        }
    }

    // MARK: Sections

    private var notEnoughSection: some View {
        let count = SleepCoachEngine.countedNights(nights, now: Date(), calendar: calendar).count
        return Section("Not enough nights") {
            Text("Found \(count) of \(SleepCoachEngine.minimumNights) completed nights in the last 14 days. Naps and unfinished sleep are not counted.")
            if state.survey != nil {
                Text("Your plan is saved. Turn reminders back on when enough nights are available.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func answersSection(now: Date) -> some View {
        let metrics = currentMetrics(now: now)
        let suggested = SleepCoachEngine.suggestedProfile(metrics)
        return Section {
            DisclosureGroup(state.survey == nil ? "Set up your coach" : "Edit your answers", isExpanded: $editingAnswers) {
                Toggle("Choose my own schedule type", isOn: $draft.profileOverridden)
                if draft.profileOverridden {
                    Picker("Schedule type", selection: $draft.profile) {
                        ForEach(CoachProfile.allCases) { Text($0.title).tag($0) }
                    }
                    Text(draft.profile.summary).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Suggested from your nights: \(suggested.title). \(suggested.summary)")
                        .font(.footnote)
                }
                DatePicker("Usual wake time", selection: wakeBinding, displayedComponents: .hourAndMinute)
                Stepper("Time to fall asleep: \(draft.latencyMinutes) min", value: $draft.latencyMinutes, in: 0...120, step: 5)
                Stepper("Wake-ups per night: \(draft.interruptions)", value: $draft.interruptions, in: 0...5)
                Stepper("Alcohol evenings per week: \(draft.alcoholEveningsPerWeek)", value: $draft.alcoholEveningsPerWeek, in: 0...7)
                Toggle("Caffeine after noon", isOn: $draft.caffeineAfterNoon)
                Toggle("My wake time varies by more than an hour", isOn: $draft.variableWakeTime)
                Stepper("Current satisfaction: \(draft.baselineSatisfaction) of 5", value: $draft.baselineSatisfaction, in: 1...5)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Goals").font(.subheadline.weight(.semibold))
                    ForEach(CoachGoal.allCases) { goal in
                        Toggle(goal.title, isOn: goalBinding(goal))
                    }
                }
                Button(state.survey == nil ? "Start plan" : "Save answers") { saveSurvey(now: now) }
            }
        } header: {
            Text("Your answers")
        } footer: {
            Text("Answers stay on this iPhone. Goals set the order of weekly focus.")
        }
    }

    private func planSection(now: Date) -> some View {
        let survey = state.survey?.normalized ?? CoachSurvey()
        let status = plan(now: now)
        let todayKey = CoachDayKey.make(now, calendar)
        return Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(status.finished ? "Plan complete" : "Week \(status.week) of \(status.totalWeeks)")
                    .font(.headline)
                Text("Focus: \(status.focus.title). \(status.focus.summary)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if status.repeatedWeeks > 0 && !status.finished {
                Text("A low-adherence week is repeated to build the habit.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Recommended lights out this week: \(Self.clockText(recommendedBedtime(now: now))).")
            ForEach(SleepCoachEngine.habits(for: status.focus, survey: survey)) { habit in
                Toggle(isOn: habitBinding(habit, key: todayKey, now: now)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(habit.title)
                        Text(habit.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(status.finished)
            }
            Text("Today: \(state.days[todayKey]?.habits.count ?? 0) of \(SleepCoachEngine.habitsPerDay) habits done.")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("Today's habits")
        }
    }

    private func finalSection(now: Date) -> some View {
        let status = plan(now: now)
        guard status.finished, state.survey != nil else {
            return AnyView(EmptyView())
        }
        let lines = SleepCoachEngine.finalReport(baselineScore: state.baselineScore,
                                                 end: currentAxes(now: now), status: status)
        return AnyView(Section {
            ForEach(lines, id: \.self) { Text($0) }
        } header: {
            Text("Final report")
        })
    }

    private func checkInSection(now: Date) -> some View {
        let key = CoachDayKey.make(now, calendar)
        let day = state.days[key] ?? CoachDay()
        return Section {
            Picker("Morning energy", selection: intBinding(key: key, \.energy, now: now)) {
                Text("Not set").tag(0)
                ForEach(1...5, id: \.self) { Text("\($0) of 5").tag($0) }
            }
            Picker("Satisfaction with sleep", selection: intBinding(key: key, \.satisfaction, now: now)) {
                Text("Not set").tag(0)
                ForEach(1...5, id: \.self) { Text("\($0) of 5").tag($0) }
            }
            if day.energy == nil && day.satisfaction == nil {
                Text("Log how you feel after waking. Energy is tracked separately from the sleep score.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Morning check-in")
        }
    }

    private func energySection(now: Date) -> some View {
        let weekStart = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        let energy = state.recentValues(since: weekStart, calendar).energy
        let average = SleepCoachEngine.mean(energy.map { (value: Int) -> Double in Double(value) })
        return Section {
            if let average {
                HStack(spacing: 6) {
                    ForEach(1...5, id: \.self) { step in
                        Image(systemName: Double(step) <= average.rounded() ? "circle.fill" : "circle")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                Text(String(format: "Average energy %.1f of 5 this week.", average))
            } else {
                Text("No energy check-ins this week.")
            }
        } header: {
            Text("Energy (self-rated)")
        } footer: {
            Text("Shown separately. Not part of the sleep score.")
        }
        .accessibilityElement(children: .contain)
    }

    private func scoreSection(now: Date) -> some View {
        let overall = currentAxes(now: now).overall
        return Section {
            if let overall {
                Text("\(overall) of 100")
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    .accessibilityLabel("Sleep score \(overall) out of 100")
                if let baseline = state.baselineScore {
                    Text("Start: \(baseline) of 100")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("Sleep score appears after enough data.")
            }
        } header: {
            Text("Sleep score")
        } footer: {
            Text("Average of available sleep measures. Energy is scored separately.")
        }
    }

    private func guidanceSection(now: Date) -> some View {
        let survey = state.survey?.normalized ?? CoachSurvey()
        let metrics = currentMetrics(now: now)
        let target = SleepCoachEngine.clockMinute(sinceNoon: SleepCoachEngine.targetBedtime(survey, metrics: metrics))
        return Section {
            Text("This week: lights out at \(Self.clockText(recommendedBedtime(now: now))).")
                .font(.headline)
            Text("Long-term target \(Self.clockText(target)) from wake time minus sleep need and time to fall asleep. Reached gradually, never more than 15 minutes per week.")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("Bedtime guidance")
        }
    }

    private func axesSection(now: Date) -> some View {
        let axes = currentAxes(now: now)
        return Section {
            axisRow("Duration", axes.duration)
            axisRow("Regularity", axes.regularity)
            axisRow("Measured awake time", axes.awake, unavailable: "Not measured by the watch")
            axisRow("Timing", axes.timing)
            axisRow("Satisfaction", axes.satisfaction)
        } header: {
            Text("Sleep measures")
        }
    }

    private func axisRow(_ title: String, _ value: Int?, unavailable: String = "Not enough data") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value.map { "\($0) of 100" } ?? unavailable)
                    .foregroundStyle(.secondary)
            }
            if let value {
                ProgressView(value: Double(value), total: 100)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value.map { "\($0) out of 100" } ?? unavailable)
    }

    private func insightsSection(now: Date) -> some View {
        let lines = SleepCoachEngine.insights(currentMetrics(now: now), axes: currentAxes(now: now),
                                              survey: state.survey ?? CoachSurvey())
        return Section("Morning insights") {
            if let night = nights.last, calendar.isDate(night.day, inSameDayAs: now),
               let low = night.heart.map(\.value).min() {
                let average = night.heart.map(\.value).reduce(0, +) / Double(night.heart.count)
                Text("While asleep: \(HistoryMetric.heartRate.format(low)) low, \(HistoryMetric.heartRate.format(average)) average. Heart rate does not affect your score.")
            }
            ForEach(lines, id: \.self) { Text($0) }
        }
    }

    private func reportSection(now: Date) -> some View {
        let today = calendar.startOfDay(for: now)
        let counts = state.habitCounts(calendar)
        let habitsDone: [Int] = (0..<7).compactMap { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
            guard day >= (state.planStart ?? today) else { return nil }
            return counts[calendar.startOfDay(for: day)] ?? 0
        }
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let recent = state.recentValues(since: weekStart, calendar)
        let weekMetrics = currentMetrics(now: now).filter { $0.day >= weekStart }
        let report = SleepCoachEngine.weeklyReport(
            metrics: weekMetrics,
            habitsDone: habitsDone,
            slots: SleepCoachEngine.habitsPerDay,
            energy: recent.energy,
            satisfaction: recent.satisfaction
        )
        return Section {
            ForEach(report.lines, id: \.self) { Text($0) }
        } header: {
            Text("This week")
        }
    }

    private func remindersSection(eligible: Bool) -> some View {
        Section {
            Toggle("Bedtime reminder", isOn: reminderBinding(.bedtime))
                .disabled(!eligible && !state.reminders.bedtimeOn)
            Toggle("Morning check-in reminder", isOn: reminderBinding(.morning))
                .disabled(!eligible && !state.reminders.morningOn)
            Toggle("Show times in reminders", isOn: detailBinding)
        } header: {
            Text("Reminders")
        } footer: {
            Text("Start a plan to enable reminders. Notifications are generic unless you show times. Opening the coach without enough nights turns reminders off.")
        }
    }

    // MARK: Bindings and actions

    private var wakeBinding: Binding<Date> {
        Binding(
            get: {
                calendar.date(bySettingHour: draft.wakeMinute / 60, minute: draft.wakeMinute % 60, second: 0, of: Date()) ?? Date()
            },
            set: { value in
                let c = calendar.dateComponents([.hour, .minute], from: value)
                draft.wakeMinute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }

    private func goalBinding(_ goal: CoachGoal) -> Binding<Bool> {
        Binding(
            get: { draft.goals.contains(goal) },
            set: { on in
                if on { draft.goals.insert(goal) } else { draft.goals.remove(goal) }
            }
        )
    }

    private func habitBinding(_ habit: CoachHabit, key: Int, now: Date) -> Binding<Bool> {
        Binding(
            get: { state.days[key]?.habits.contains(habit) ?? false },
            set: { on in
                let score = currentAxes(now: now).overall
                mutate { st in
                    var day = st.days[key] ?? CoachDay()
                    if on { day.habits.insert(habit) } else { day.habits.remove(habit) }
                    day.score = score
                    st.days[key] = day
                }
            }
        )
    }

    private func intBinding(key: Int, _ path: WritableKeyPath<CoachDay, Int?>, now: Date) -> Binding<Int> {
        Binding(
            get: { state.days[key]?[keyPath: path] ?? 0 },
            set: { value in
                mutate { st in
                    var day = st.days[key] ?? CoachDay()
                    day[keyPath: path] = value == 0 ? nil : min(5, max(1, value))
                    st.days[key] = day
                    let updatedScore = currentAxes(now: now, source: st).overall
                    st.days[key]?.score = updatedScore
                }
            }
        )
    }

    private func saveSurvey(now: Date) {
        let metrics = currentMetrics(now: now)
        var survey = draft.normalized
        if !survey.profileOverridden { survey.profile = SleepCoachEngine.suggestedProfile(metrics) }
        let overall = SleepCoachEngine.axes(metrics, survey: survey, satisfaction: [survey.baselineSatisfaction],
                                            energy: []).overall
        let anchor = SleepCoachEngine.anchorClock(survey, metrics: metrics)
        let startDay = calendar.startOfDay(for: now)
        mutate { st in
            st.survey = survey
            if st.planStart == nil { st.planStart = startDay }
            if st.baselineScore == nil { st.baselineScore = overall }
            if st.bedtimeAnchor == nil { st.bedtimeAnchor = anchor }
        }
        editingAnswers = false
    }

    private func setReminder(_ kind: CoachReminders.Kind, on: Bool) {
        Task {
            let ok = await CoachReminders.update(nonce: nonce, requestPermission: on) { prefs in
                if kind == .bedtime { prefs.bedtimeOn = on } else { prefs.morningOn = on }
            }
            load()
            notice = (on && !ok) ? "Notifications are off. Allow them in iOS Settings to use reminders." : nil
        }
    }

    private var detailBinding: Binding<Bool> {
        Binding(
            get: { state.reminders.detailed },
            set: { on in
                Task {
                    _ = await CoachReminders.update(nonce: nonce, requestPermission: false) { $0.detailed = on }
                    load()
                }
            }
        )
    }

    private func reminderBinding(_ kind: CoachReminders.Kind) -> Binding<Bool> {
        Binding(
            get: { kind == .bedtime ? state.reminders.bedtimeOn : state.reminders.morningOn },
            set: { on in setReminder(kind, on: on) }
        )
    }

    private func reset() {
        Task {
            guard await CoachReminders.deleteAll(nonce: nonce) else {
                notice = "Couldn’t delete coach data. Unlock your iPhone and try again."
                return
            }
            state = CoachState()
            draft = CoachSurvey()
            editingAnswers = true
            notice = nil
        }
    }

    /// Keeps bedtime/morning reminder times in step with the plan, anchors and
    /// baseline. Disables reminders when eligibility is lost.
    private func reconcile(now: Date, eligible: Bool) async {
        guard let fresh = try? CoachStore.read(nonce: nonce) else { return }
        if eligible, fresh.survey != nil {
            let metrics = currentMetrics(now: now)
            let overall = currentAxes(now: now).overall
            let weeks = plan(now: now).advancedWeeks
            if fresh.bedtimeAnchor == nil || weeks > fresh.bedtimeWeek || (fresh.baselineScore == nil && overall != nil) {
                mutate { st in
                    st.advanceBedtime(metrics: metrics, advancedWeeks: weeks)
                    if st.baselineScore == nil { st.baselineScore = overall }
                }
            }
        }

        guard let current = try? CoachStore.read(nonce: nonce) else { return }
        let bedtime = current.survey == nil ? current.reminders.bedtimeMinute : recommendedBedtime(now: now)
        let morning = current.survey?.wakeMinute ?? current.reminders.morningMinute
        let mustDisable = !eligible && (current.reminders.bedtimeOn || current.reminders.morningOn)
        let timesChanged = current.reminders.bedtimeMinute != bedtime || current.reminders.morningMinute != morning
        guard mustDisable || timesChanged else { load(); return }

        _ = await CoachReminders.update(nonce: nonce, requestPermission: false) { prefs in
            if !eligible {
                prefs.bedtimeOn = false
                prefs.morningOn = false
            }
            prefs.bedtimeMinute = bedtime
            prefs.morningMinute = morning
        }
        load()
    }

    private func reconcileKey(now: Date, eligible: Bool) -> String {
        "\(eligible)|\(plan(now: now).advancedWeeks)|\(state.survey?.wakeMinute ?? -1)|\(state.reminders.bedtimeOn)|\(state.reminders.morningOn)|\(state.bedtimeAnchor ?? -1)|\(state.survey == nil)"
    }

    // MARK: State and helpers

    private func load() {
        do {
            state = try CoachStore.read(nonce: nonce)
        } catch {
            notice = "Couldn’t read coach data. Unlock your iPhone and try again."
        }
    }

    /// Fresh load, change, save. Synchronous, so it never overwrites concurrent
    /// check-ins or reminder changes with stale in-memory state.
    private func mutate(_ change: (inout CoachState) -> Void) {
        guard var fresh = try? CoachStore.read(nonce: nonce) else {
            notice = "Couldn’t read coach data. No changes were saved."
            return
        }
        change(&fresh)
        if !CoachStore.save(fresh, nonce: nonce) {
            notice = "Could not save coach data. Your change is not stored."
            return
        }
        state = fresh
    }

    private func isEligible(now: Date) -> Bool {
        if case .eligible = SleepCoachEngine.eligibility(nights, now: now, calendar: calendar) { return true }
        return false
    }

    private func currentMetrics(now: Date) -> [SleepCoachEngine.NightMetric] {
        SleepCoachEngine.metrics(nights, now: now, calendar: calendar)
    }

    private func currentAxes(now: Date, source: CoachState? = nil) -> SleepCoachEngine.Axes {
        let state = source ?? self.state
        let windowStart = SleepCoachEngine.windowStart(now: now, calendar: calendar)
        let recent = state.recentValues(since: windowStart, calendar)
        return SleepCoachEngine.axes(currentMetrics(now: now), survey: state.survey ?? CoachSurvey(),
                                     satisfaction: recent.satisfaction, energy: recent.energy)
    }

    private func plan(now: Date) -> SleepCoachEngine.PlanStatus {
        SleepCoachEngine.planStatus(start: state.planStart, habitsDone: state.habitCounts(calendar),
                                    now: now, calendar: calendar, survey: state.survey)
    }

    private func recommendedBedtime(now: Date) -> Int {
        var copy = state
        copy.advanceBedtime(metrics: currentMetrics(now: now), advancedWeeks: plan(now: now).advancedWeeks)
        return copy.bedtimeAnchor ?? state.reminders.bedtimeMinute
    }

    static func clockText(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}
