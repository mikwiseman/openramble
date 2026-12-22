import SwiftUI
import WidgetKit

@main
struct RambleWatchWidgets: WidgetBundle {
    var body: some Widget { StartWidget() }
}

/// The red button on the watch face: one tap, and Ramble listens.
struct StartWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "is.waiwai.dictation.watch.start", provider: Always()) { _ in
            StartFace()
                .containerBackground(.clear, for: .widget)
                .widgetURL(URL(string: "openramble://dictate"))
        }
        .configurationDisplayName("Dictate")
        .description("Starts listening.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

private struct Always: TimelineProvider {
    struct Entry: TimelineEntry { let date = Date.now }
    func placeholder(in _: Context) -> Entry { Entry() }
    func getSnapshot(in _: Context, completion: @escaping (Entry) -> Void) { completion(Entry()) }
    func getTimeline(in _: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry()], policy: .never))
    }
}

private struct StartFace: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("Dictate", systemImage: "record.circle")
        case .accessoryCorner:
            disc.widgetLabel("Dictate").accessibilityLabel("Dictate")
        default:
            ZStack {
                AccessoryWidgetBackground()
                disc
            }
            .accessibilityLabel("Dictate")
        }
    }

    private var disc: some View {
        GeometryReader { place in
            let side = min(place.size.width, place.size.height) * 0.62
            Circle().fill(WatchPalette.dot).frame(width: side, height: side)
                .frame(width: place.size.width, height: place.size.height)
        }
        .widgetAccentable()
    }
}
