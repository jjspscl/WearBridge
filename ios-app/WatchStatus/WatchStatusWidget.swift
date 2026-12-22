import ActivityKit
import WidgetKit
import SwiftUI

@main
struct WatchStatusBundle: WidgetBundle {
    var body: some Widget {
        WatchStatusWidget()
        WatchStatusLiveActivity()
        FindControl()
        CameraControl()
    }
}

private struct StatusEntry: TimelineEntry {
    let date: Date
    let snapshot: BridgeWidgetSnapshot?
}

private struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        let now = Date()
        return StatusEntry(date: now, snapshot: BridgeWidgetSnapshot(connected: true, signal: now, battery: 72,
                                                                     batteryDate: now, updated: now))
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : StatusEntry(date: Date(), snapshot: BridgeWidgetStore.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let now = Date()
        let snapshot = BridgeWidgetStore.read()
        let dates = [now] + (snapshot?.refreshDates(after: now) ?? [])
        // The app requests a reload when new data arrives. Expiration entries
        // still age out cached data if the phone app is no longer running.
        completion(Timeline(entries: dates.map { StatusEntry(date: $0, snapshot: snapshot) }, policy: .never))
    }
}

struct WatchStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: BridgeWidgetStore.kind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(URL(string: "wearbridge://home"))
        }
        .configurationDisplayName("Watch status")
        .description("Check the last connection and battery reading. Open camera and find controls from the medium widget.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

private struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry
    private var status: String { entry.snapshot?.status(at: entry.date) ?? "Open WearBridge" }
    private var charge: String { entry.snapshot?.charge(at: entry.date).map { "\($0)%" } ?? "—" }
    private var batteryLabel: String {
        guard let snapshot = entry.snapshot, let value = snapshot.lastCharge(at: entry.date) else { return "—" }
        return snapshot.charge(at: entry.date) == nil ? "Last \(value)%" : "\(value)%"
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            VStack(spacing: 1) {
                Image(systemName: status == "Connected" ? "applewatch" : "questionmark.circle")
                Text(charge).font(.caption.bold()).minimumScaleFactor(0.7)
            }.accessibilityElement(children: .ignore).accessibilityLabel("Watch: \(status), battery \(charge)")
        case .accessoryInline:
            Label("\(status) · \(charge)", systemImage: "applewatch")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(status, systemImage: "applewatch").font(.headline)
                Text("Battery · \(batteryLabel)").font(.caption)
                updated
            }
        default:
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("WearBridge", systemImage: "applewatch").font(.caption.bold()).foregroundStyle(.teal)
                    Text(status).font(.headline).minimumScaleFactor(0.75)
                    Spacer(minLength: 2)
                    if let value = entry.snapshot?.charge(at: entry.date) {
                        Gauge(value: Double(value), in: 0...100) {
                            Text(batteryLabel).monospacedDigit()
                        }.tint(.teal).accessibilityLabel("Watch battery").accessibilityValue(batteryLabel)
                    } else { Text(batteryLabel).font(.headline) }
                    if let sample = entry.snapshot?.batteryDate, batteryLabel != "—" {
                        Text("Battery \(sample, style: .relative) ago").font(.caption2).foregroundStyle(.secondary)
                    }
                    updated
                }.frame(maxWidth: .infinity, alignment: .leading)
                if family == .systemMedium {
                    Divider()
                    VStack(alignment: .leading) {
                        Link(destination: URL(string: "wearbridge://camera")!) {
                            Label("Camera", systemImage: "camera").frame(minHeight: 44)
                        }
                        Link(destination: URL(string: "wearbridge://find")!) {
                            Label("Find watch", systemImage: "bell").frame(minHeight: 44)
                        }
                    }.font(.subheadline.bold())
                }
            }
        }
    }

    @ViewBuilder private var updated: some View {
        if let date = entry.snapshot?.updated {
            Text("Updated \(date, style: .relative) ago").font(.caption2).foregroundStyle(.secondary)
        } else { Text("No shared status").font(.caption2).foregroundStyle(.secondary) }
    }
}

struct FindControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "WearBridge.find") {
            ControlWidgetButton(action: OpenBridgeTool(.find)) {
                Label("Find Watch", systemImage: "bell")
            }
        }.displayName("Find Watch")
    }
}

struct CameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "WearBridge.camera") {
            ControlWidgetButton(action: OpenBridgeTool(.camera)) {
                Label("Camera", systemImage: "camera")
            }
        }.displayName("Camera Controls")
    }
}

struct WatchStatusLiveActivity: Widget {
    private typealias Context = ActivityViewContext<WatchStatusAttributes>

    private func destination(_ context: Context) -> URL? {
        URL(string: context.attributes.purpose == .find ? "wearbridge://find" : "wearbridge://home")
    }

    private func title(_ context: Context) -> String {
        if context.isStale || context.attributes.purpose == nil { return "Open WearBridge" }
        return context.attributes.purpose == .find ? "Finding watch" : "Receiving transfer"
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WatchStatusAttributes.self) { context in
            HStack {
                Text(title(context)).font(.headline)
                Spacer()
                indicator(context)
            }.padding().widgetURL(destination(context))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("WearBridge") }
                DynamicIslandExpandedRegion(.trailing) { indicator(context) }
                DynamicIslandExpandedRegion(.bottom) { Text(title(context)) }
            } compactLeading: {
                Image(systemName: "applewatch")
            } compactTrailing: {
                indicator(context)
            } minimal: {
                Image(systemName: context.state.connected && !context.isStale ? "applewatch" : "questionmark.circle")
            }.widgetURL(destination(context))
        }
    }

    @ViewBuilder private func indicator(_ context: Context) -> some View {
        if !context.isStale, context.attributes.purpose == .find, let end = context.attributes.deadline {
            Text(timerInterval: end.addingTimeInterval(-30)...end, countsDown: true)
                .monospacedDigit().frame(width: 48)
        } else { Image(systemName: context.isStale ? "clock" : "arrow.down.circle") }
    }
}
