import ActivityKit
import WidgetKit
import SwiftUI

@main
struct WatchStatusWidget: Widget {
    private let tools = URL(string: "wearbridge://tools")!

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WatchStatusAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("WearBridge", systemImage: "applewatch")
                    Spacer()
                    Text(context.state.status(stale: context.isStale))
                }.font(.headline)
                HStack {
                    battery(context)
                    Spacer()
                    if let date = context.state.lastSync {
                        Text("Last sync \(date, style: .relative) ago")
                    }
                }.font(.caption)
                Label("Camera & Find Watch", systemImage: "camera")
                    .font(.subheadline.bold()).foregroundStyle(.blue)
            }.padding().widgetURL(tools)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("WearBridge") }
                DynamicIslandExpandedRegion(.trailing) { battery(context) }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.status(stale: context.isStale))
                    Link("Camera & Find Watch", destination: tools)
                }
            } compactLeading: {
                Image(systemName: "applewatch")
            } compactTrailing: {
                battery(context)
            } minimal: {
                Image(systemName: context.state.connected && !context.isStale ? "applewatch" : "questionmark.circle")
            }.widgetURL(tools)
        }
    }

    @ViewBuilder private func battery(_ context: ActivityViewContext<WatchStatusAttributes>) -> some View {
        if context.state.connected, !context.isStale, let charge = context.state.battery {
            Text("\(charge)%")
        } else {
            Text("—")
        }
    }
}
