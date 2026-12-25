import SwiftUI
import WidgetKit

private let lime = Color(red: 0.843, green: 1.0, blue: 0.0)
private let limeInk = Color(red: 0.039, green: 0.047, blue: 0.0)
private let surfaceDark = Color(red: 0.071, green: 0.071, blue: 0.082)
private let surfaceChecked = Color(red: 0.090, green: 0.110, blue: 0.027)
private let trackDark = Color(red: 0.145, green: 0.145, blue: 0.173)
private let textPrimary = Color(red: 0.961, green: 0.961, blue: 0.969)
private let textSecondary = Color(red: 0.612, green: 0.612, blue: 0.655)
private let textTertiary = Color(red: 0.400, green: 0.400, blue: 0.443)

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

// MARK: - Palette: obsidian dark + restrained acid-lime accent (matches Web/index.html)

private struct Palette {
    let bg, text, dim, accent, off, badgeBg, border: Color

    init(checkedIn: Bool) {
        bg = checkedIn ? surfaceChecked : surfaceDark
        text = textPrimary
        dim = checkedIn ? lime.opacity(0.78) : textSecondary
        accent = lime
        off = checkedIn ? lime.opacity(0.18) : trackDark
        badgeBg = checkedIn ? lime.opacity(0.16) : Color.white.opacity(0.08)
        border = checkedIn ? lime.opacity(0.28) : Color.white.opacity(0.08)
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

private struct StatusPill: View {
    let text: String
    let checkedIn: Bool
    let inProgress: Bool
    let palette: Palette

    var body: some View {
        HStack(spacing: 4) {
            if checkedIn {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
            } else {
                Circle()
                    .fill(inProgress ? palette.accent : textTertiary)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(checkedIn || inProgress ? palette.accent : textSecondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(checkedIn || inProgress ? lime.opacity(0.14) : palette.badgeBg)
        )
    }
}

/// Rounded segmented progress bar — one capsule per exercise.
private struct Segments: View {
    let day: WidgetSnapshot.Day
    let palette: Palette

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<max(day.items.count, 1), id: \.self) { i in
                Capsule()
                    .fill(day.checkedIn || i < day.done ? palette.accent : palette.off)
            }
        }
        .frame(height: 5)
    }
}

private struct Score: View {
    let day: WidgetSnapshot.Day
    let palette: Palette
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(day.done)")
                .font(.system(size: size, weight: .bold))
                .monospacedDigit()
                .foregroundColor(palette.accent)
            Text("/\(day.items.count)")
                .font(.system(size: size * 0.44, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(textTertiary)
        }
        .minimumScaleFactor(0.65)
        .lineLimit(1)
    }
}

private struct CheckSquare: View {
    let done: Bool
    let palette: Palette

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(done ? palette.accent : Color.white.opacity(0.06))
                .frame(width: 15, height: 15)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(limeInk)
            } else {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1.2)
                    .frame(width: 15, height: 15)
            }
        }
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
            empty.widgetBackground(isAccessory ? .clear : surfaceDark)
        }
    }

    private func badgeText(_ day: WidgetSnapshot.Day) -> String {
        if day.checkedIn { return "Done" }
        return day.done > 0 ? "Active" : "Up next"
    }

    private func footerText(_ day: WidgetSnapshot.Day) -> String {
        if day.checkedIn { return "Checked in" }
        let left = max(day.items.count - day.done, 0)
        return left == 0 ? "All done" : "\(left) remaining"
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "dumbbell.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(lime)
            Text(entry.snapshot == nil ? "Open Lift once" : "No plan yet")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(textPrimary)
            if entry.snapshot == nil {
                Text(WidgetStore.status())
                    .font(.system(size: 10.5))
                    .foregroundColor(textSecondary)
                    .lineLimit(3)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func small(_ day: WidgetSnapshot.Day, _ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                StatusPill(
                    text: badgeText(day),
                    checkedIn: day.checkedIn,
                    inProgress: !day.checkedIn && day.done > 0,
                    palette: p
                )
                Spacer(minLength: 0)
            }
            Text(day.session)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(p.text)
                .lineLimit(1)
                .padding(.top, 9)
            Spacer(minLength: 4)
            Score(day: day, palette: p, size: 42)
            Segments(day: day, palette: p)
                .padding(.top, 7)
            Text(footerText(day))
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(p.dim)
                .lineLimit(1)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func medium(_ day: WidgetSnapshot.Day, _ p: Palette) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                StatusPill(
                    text: badgeText(day),
                    checkedIn: day.checkedIn,
                    inProgress: !day.checkedIn && day.done > 0,
                    palette: p
                )
                Text(day.session)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(p.text)
                    .lineLimit(1)
                    .padding(.top, 9)
                Spacer(minLength: 4)
                Score(day: day, palette: p, size: 42)
                Segments(day: day, palette: p)
                    .padding(.top, 7)
                Text(footerText(day))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(p.dim)
                    .lineLimit(1)
                    .padding(.top, 6)
            }
            .frame(width: 114, alignment: .leading)

            Rectangle()
                .fill(p.border)
                .frame(width: 1)
                .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(day.items.prefix(4).enumerated()), id: \.offset) { _, item in
                    let isDone = item.done || day.checkedIn
                    HStack(spacing: 8) {
                        CheckSquare(done: isDone, palette: p)
                        Text(item.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(isDone ? textTertiary : p.text)
                            .strikethrough(isDone, color: textTertiary)
                            .lineLimit(1)
                    }
                }
                if day.items.count > 4 {
                    Text("+\(day.items.count - 4) more")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(textSecondary)
                        .padding(.leading, 23)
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
                .monospacedDigit()
        }
        .gaugeStyle(.accessoryCircularCapacity)
    }

    private func rectangular(_ day: WidgetSnapshot.Day) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(day.session)
                .font(.headline)
                .lineLimit(1)
            Text(day.checkedIn ? "Checked in" : "\(day.done) of \(day.items.count) done")
                .font(.caption)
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
