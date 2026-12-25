import SwiftUI
import WidgetKit

private let green = Color(red: 0.188, green: 0.82, blue: 0.345)
private let card = Color(red: 0.11, green: 0.11, blue: 0.118)
private let dim = Color.white.opacity(0.6)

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

// MARK: - Views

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

private struct Ring: View {
    let progress: Double
    let line: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: line)
            Circle()
                .trim(from: 0, to: max(progress, 0.001))
                .stroke(green, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct LiftWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LiftEntry

    private var day: WidgetSnapshot.Day? { entry.snapshot?.day(WidgetDay.key(entry.date)) }

    var body: some View {
        Group {
            if let day, !day.session.isEmpty {
                switch family {
                case .systemMedium: medium(day)
                case .accessoryCircular: circular(day)
                case .accessoryRectangular: rectangular(day)
                default: small(day)
                }
            } else {
                empty
            }
        }
        .widgetBackground(isAccessory ? .clear : card)
    }

    private var isAccessory: Bool { family == .accessoryCircular || family == .accessoryRectangular }

    private func status(_ day: WidgetSnapshot.Day) -> String {
        day.checkedIn ? "Checked in" : "\(day.items.count - day.done) to go"
    }

    private func center(_ day: WidgetSnapshot.Day, size: CGFloat) -> some View {
        Group {
            if day.checkedIn {
                Image(systemName: "checkmark").font(.system(size: size * 0.9, weight: .bold)).foregroundColor(green)
            } else {
                Text("\(day.done)").font(.system(size: size, weight: .bold, design: .rounded)).foregroundColor(.white)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Text(entry.snapshot == nil ? "Open Lift once" : "No plan yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
            if entry.snapshot == nil {
                Text(WidgetStore.status()).font(.system(size: 10)).foregroundColor(dim).lineLimit(3)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func small(_ day: WidgetSnapshot.Day) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Ring(progress: day.progress, line: 9)
                center(day, size: 28)
            }
            .frame(width: 72, height: 72)
            Spacer(minLength: 6)
            Text(day.session).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).lineLimit(1)
            Text(status(day)).font(.system(size: 13)).foregroundColor(day.checkedIn ? green : dim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func medium(_ day: WidgetSnapshot.Day) -> some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    Ring(progress: day.progress, line: 9)
                    center(day, size: 30)
                }
                .frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 1) {
                    Text(day.session).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    Text(status(day)).font(.system(size: 13)).foregroundColor(day.checkedIn ? green : dim)
                }
            }
            .frame(width: 110, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(day.items.prefix(4).enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 8) {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16))
                            .foregroundColor(item.done ? green : Color.white.opacity(0.3))
                        Text(item.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(item.done ? dim : .white)
                            .lineLimit(1)
                    }
                }
                if day.items.count > 4 {
                    Text("+\(day.items.count - 4) more").font(.system(size: 12)).foregroundColor(dim)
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
