import SwiftUI
import WidgetKit

private let neon = Color(red: 0.843, green: 1.0, blue: 0.0)
private let ink = Color(white: 0.067)

enum WidgetDay {
    private static let keyFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func key(_ date: Date) -> String { keyFormat.string(from: date) }
}

// MARK: - Timeline

struct LiftEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct LiftProvider: TimelineProvider {
    func placeholder(in context: Context) -> LiftEntry {
        LiftEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (LiftEntry) -> Void) {
        completion(LiftEntry(date: Date(), snapshot: context.isPreview ? .sample : WidgetStore.read()))
    }

    /// One entry now and one at each of the next midnights. The widget works out each new day from the snapshot,
    /// so it rolls over on its own. The app only needs to run when something changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<LiftEntry>) -> Void) {
        let calendar = Calendar.current, now = Date(), snapshot = WidgetStore.read()
        let midnight = calendar.startOfDay(for: now)
        var entries = [LiftEntry(date: now, snapshot: snapshot)]
        for offset in 1...3 {
            if let day = calendar.date(byAdding: .day, value: offset, to: midnight) {
                entries.append(LiftEntry(date: day, snapshot: snapshot))
            }
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - Look: black with a neon score, flooded neon once you are checked in (the same rule as the app)

private struct Palette {
    let bg, text, dim, accent, off: Color

    init(checkedIn: Bool) {
        bg = checkedIn ? neon : ink
        text = checkedIn ? .black : .white
        dim = checkedIn ? Color.black.opacity(0.55) : Color.white.opacity(0.55)
        accent = checkedIn ? .black : neon
        off = checkedIn ? Color.black.opacity(0.18) : Color.white.opacity(0.14)
    }
}

private extension View {
    @ViewBuilder
    func widgetBackground(_ color: Color) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(color, for: .widget)
        } else {
            background(color)
        }
    }
}

private func label(_ text: String, _ color: Color, size: CGFloat = 11) -> some View {
    Text(text.uppercased())
        .font(.system(size: size, weight: .bold, design: .monospaced))
        .tracking(1)
        .foregroundColor(color)
        .lineLimit(1)
}

/// One notch per exercise.
private struct Segments: View {
    let day: WidgetSnapshot.Day
    let palette: Palette

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<max(day.items.count, 1), id: \.self) { i in
                Rectangle().fill(day.checkedIn || i < day.done ? palette.accent : palette.off)
            }
        }
        .frame(height: 6)
    }
}

private struct Score: View {
    let day: WidgetSnapshot.Day
    let palette: Palette
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(day.done)")
                .font(.system(size: size, weight: .black))
                .italic()
                .foregroundColor(palette.accent)
            Text("/\(day.items.count)")
                .font(.system(size: size * 0.38, weight: .black))
                .italic()
                .foregroundColor(palette.dim)
        }
        .minimumScaleFactor(0.6)
        .lineLimit(1)
    }
}

struct LiftWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LiftEntry

    private var day: WidgetSnapshot.Day? { entry.snapshot?.day(WidgetDay.key(entry.date)) }
    private var isAccessory: Bool { family == .accessoryCircular || family == .accessoryRectangular }

    var body: some View {
        if let day, !day.session.isEmpty {
            let palette = Palette(checkedIn: day.checkedIn)
            Group {
                switch family {
                case .systemMedium: medium(day, palette)
                case .accessoryCircular: circular(day)
                case .accessoryRectangular: rectangular(day)
                default: small(day, palette)
                }
            }
            .widgetBackground(isAccessory ? .clear : palette.bg)
        } else {
            empty.widgetBackground(isAccessory ? .clear : ink)
        }
    }

    private func status(_ day: WidgetSnapshot.Day) -> String {
        day.checkedIn ? "Checked in" : "\(day.items.count - day.done) to go"
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text(entry.snapshot == nil ? "OPEN LIFT ONCE" : "NO PLAN YET")
                .font(.system(size: 13, weight: .black))
                .italic()
                .foregroundColor(neon)
            if entry.snapshot == nil {
                Text(WidgetStore.status()).font(.system(size: 10)).foregroundColor(Color.white.opacity(0.55)).lineLimit(3)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func small(_ day: WidgetSnapshot.Day, _ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            label(day.session, p.text)
            Spacer(minLength: 0)
            Score(day: day, palette: p, size: 66)
            Spacer(minLength: 6)
            Segments(day: day, palette: p)
            label(status(day), p.dim, size: 10).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func medium(_ day: WidgetSnapshot.Day, _ p: Palette) -> some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                label(day.session, p.text)
                Spacer(minLength: 0)
                Score(day: day, palette: p, size: 66)
                Spacer(minLength: 6)
                Segments(day: day, palette: p)
                label(status(day), p.dim, size: 10).padding(.top, 8)
            }
            .frame(width: 120, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(day.items.prefix(4).enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 8) {
                        Rectangle()
                            .fill(item.done || day.checkedIn ? p.accent : p.off)
                            .frame(width: 12, height: 12)
                        Text(item.name)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(item.done ? p.dim : p.text)
                            .strikethrough(item.done, color: p.dim)
                            .lineLimit(1)
                    }
                }
                if day.items.count > 4 {
                    label("+\(day.items.count - 4) more", p.dim, size: 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func circular(_ day: WidgetSnapshot.Day) -> some View {
        Gauge(value: day.progress) {
            Image(systemName: "dumbbell.fill")
        } currentValueLabel: {
            Text(day.checkedIn ? "✓" : "\(day.done)")
        }
        .gaugeStyle(.accessoryCircularCapacity)
    }

    private func rectangular(_ day: WidgetSnapshot.Day) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(day.session).font(.headline).lineLimit(1)
            Text(day.checkedIn ? "Checked in" : "\(day.done) of \(day.items.count) done").font(.caption)
            ProgressView(value: day.progress)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@main
struct LiftWidget: Widget {
    let kind = "LiftWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LiftProvider()) { entry in
            LiftWidgetView(entry: entry)
        }
        .configurationDisplayName("Lift")
        .description("Today's workout and check-in.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}
