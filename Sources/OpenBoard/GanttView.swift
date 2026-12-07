import OpenBoardCore
import SwiftUI

/// How much time the Gantt chart shows at once.
enum GanttScale: String, CaseIterable, Identifiable {
    case day, week, month, quarter, year

    var id: Self { self }

    var title: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .quarter: "Quarter"
        case .year: "Year"
        }
    }

    /// The period holding `date`.
    func period(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .day: return calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86_400)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: date) ?? DateInterval(start: date, duration: 7 * 86_400)
        case .month: return calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 31 * 86_400)
        case .year: return calendar.dateInterval(of: .year, for: date) ?? DateInterval(start: date, duration: 365 * 86_400)
        case .quarter:
            var parts = calendar.dateComponents([.year, .month], from: date)
            parts.month = ((parts.month ?? 1) - 1) / 3 * 3 + 1
            parts.day = 1
            let start = calendar.date(from: parts) ?? date
            let end = calendar.date(byAdding: .month, value: 3, to: start) ?? start
            return DateInterval(start: start, end: end)
        }
    }

    /// The period `steps` periods away from the one holding `date`.
    func shift(_ date: Date, by steps: Int, calendar: Calendar = .current) -> Date {
        let (component, size): (Calendar.Component, Int) = switch self {
        case .day: (.day, 1)
        case .week: (.weekOfYear, 1)
        case .month: (.month, 1)
        case .quarter: (.month, 3)
        case .year: (.year, 1)
        }
        return calendar.date(byAdding: component, value: steps * size, to: period(containing: date).start) ?? date
    }

    /// The period's columns: where each starts, and its label.
    func columns(in period: DateInterval, calendar: Calendar = .current) -> [(start: Date, label: String)] {
        let (component, size): (Calendar.Component, Int) = switch self {
        case .day: (.hour, 6)
        case .week, .month: (.day, 1)
        case .quarter: (.weekOfYear, 1)
        case .year: (.month, 1)
        }
        // Quarter columns are calendar weeks; the first one starts with the quarter.
        var start = self == .quarter ? (calendar.dateInterval(of: .weekOfYear, for: period.start)?.start ?? period.start) : period.start
        var columns: [(Date, String)] = []
        while start < period.end {
            let shown = max(start, period.start)
            let label = switch self {
            case .day: shown.formatted(.dateTime.hour())
            case .week: shown.formatted(.dateTime.weekday(.abbreviated).day())
            case .month: shown.formatted(.dateTime.day())
            case .quarter: shown.formatted(.dateTime.month(.abbreviated).day())
            case .year: shown.formatted(.dateTime.month(.abbreviated))
            }
            columns.append((shown, label))
            guard let next = calendar.date(byAdding: component, value: size, to: start), next > start else { break }
            start = next
        }
        return columns
    }

    func title(of period: DateInterval, calendar: Calendar = .current) -> String {
        let last = period.end.addingTimeInterval(-1)
        switch self {
        case .day:
            return period.start.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        case .week:
            return "\(period.start.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))"
        case .month:
            return period.start.formatted(.dateTime.month(.wide).year())
        case .quarter:
            let month = calendar.component(.month, from: period.start)
            return "Q\((month - 1) / 3 + 1) \(calendar.component(.year, from: period.start))"
        case .year:
            return period.start.formatted(.dateTime.year())
        }
    }
}

/// A work item's days on the timeline: from the day it was created to the day it was finished, or
/// to its due date, or (open, with no due date) to today. Both ends count as whole days.
struct GanttSpan {
    let start: Date
    let end: Date

    init(task: TaskItem, today: Date = .now, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(task.createdAt) / 1000))
        let last: Date
        if task.status == .done, let completedAt = task.completedAt {
            last = Date(timeIntervalSince1970: TimeInterval(completedAt) / 1000)
        } else if let due = Day.date(from: task.dueDate) {
            last = due
        } else {
            last = today
        }
        let lastDay = max(calendar.startOfDay(for: last), start)
        self.start = start
        end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
    }

    func overlaps(_ period: DateInterval) -> Bool {
        start < period.end && end > period.start
    }
}

/// The work items on a timeline, one row each, for a day, week, month, quarter, or year.
struct GanttView: View {
    @Bindable var model: AppModel
    @AppStorage(SettingKey.ganttScale) private var scale: GanttScale = .month
    @ViewState private var anchor = Date.now
    @ViewState private var timelineWidth: CGFloat = 0

    static let corner: CGFloat = 50
    private let listWidth: CGFloat = 260
    private let rowHeight: CGFloat = 34

    private var period: DateInterval {
        scale.period(containing: anchor)
    }

    /// Open and done work items that fall in the period, in board order, with the board's filters.
    private var rows: [(task: TaskItem, span: GanttSpan)] {
        let period = period
        return model.lanes.flatMap { model.tasks(in: $0) }
            .filter(model.matchesFilters)
            .map { ($0, GanttSpan(task: $0)) }
            .filter { $0.1.overlaps(period) }
    }

    var body: some View {
        VStack(spacing: 14) {
            toolbar
            chart
        }
        .padding(16)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            GlassTabs(selection: $scale, options: GanttScale.allCases.map { ($0, $0.title) })
                .frame(width: 380)
            Spacer()
            Text(scale.title(of: period))
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
            Button { anchor = scale.shift(anchor, by: -1) } label: { Image(systemName: "chevron.left") }
                .glassButton(circle: true)
                .help("Previous \(scale.title.lowercased())")
            Button("Today") { anchor = .now }
                .glassButton()
                .disabled(period.contains(.now))
            Button { anchor = scale.shift(anchor, by: 1) } label: { Image(systemName: "chevron.right") }
                .glassButton(circle: true)
                .help("Next \(scale.title.lowercased())")
        }
        .controlSize(.regular)
    }

    private var chart: some View {
        let period = period
        let columns = scale.columns(in: period)
        let rows = rows
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Work item")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: listWidth, alignment: .leading)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        Text(column.label)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(isToday(column.start) ? Color.accentColor : .secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .offset(x: x(column.start, in: period) + 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { timelineWidth = $0 }
            }
            .frame(height: 30)
            .padding(.horizontal, 28)
            .padding(.top, 22)
            Divider().padding(.horizontal, 28)

            if rows.isEmpty {
                ContentUnavailableView(
                    "Nothing this \(scale.title.lowercased())",
                    systemImage: "chart.bar.doc.horizontal",
                    description: Text("Work items show from the day they were created to their due date or the day they were done.")
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(rows, id: \.task.id) { row in
                            GanttRow(
                                model: model, task: row.task, span: row.span, period: period,
                                listWidth: listWidth, timelineWidth: timelineWidth, height: rowHeight
                            )
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.automatic)
                .background(alignment: .topLeading) { grid(columns: columns, period: period) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .fill(.quaternary.opacity(0.3))
        )
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedTaskID = nil }
    }

    /// Column lines behind the rows, and an accent line at today.
    private func grid(columns: [(start: Date, label: String)], period: DateInterval) -> some View {
        Canvas { context, size in
            let left = 28 + listWidth
            for column in columns.dropFirst() {
                let lineX = left + x(column.start, in: period)
                context.fill(Path(CGRect(x: lineX, y: 0, width: 1, height: size.height)), with: .color(.secondary.opacity(0.12)))
            }
            if period.contains(.now) {
                let todayX = left + x(.now, in: period)
                context.fill(Path(CGRect(x: todayX - 1, y: 0, width: 2, height: size.height)), with: .color(.accentColor.opacity(0.6)))
            }
        }
        .allowsHitTesting(false)
    }

    private func x(_ date: Date, in period: DateInterval) -> CGFloat {
        GanttRow.x(date, in: period, width: timelineWidth)
    }

    private func isToday(_ date: Date) -> Bool {
        scale != .day && scale != .year && scale != .quarter && Calendar.current.isDateInToday(date)
    }
}

private struct GanttRow: View {
    let model: AppModel
    let task: TaskItem
    let span: GanttSpan
    let period: DateInterval
    let listWidth: CGFloat
    let timelineWidth: CGFloat
    let height: CGFloat

    static func x(_ date: Date, in period: DateInterval, width: CGFloat) -> CGFloat {
        guard period.duration > 0 else { return 0 }
        let fraction = date.timeIntervalSince(period.start) / period.duration
        return CGFloat(min(max(fraction, 0), 1)) * width
    }

    private var isSelected: Bool {
        model.selectedTaskID == task.id
    }

    var body: some View {
        let start = Self.x(span.start, in: period, width: timelineWidth)
        let end = Self.x(span.end, in: period, width: timelineWidth)
        let isDone = task.status == .done
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                StatusIcon(status: task.status)
                    .font(.system(size: 12))
                Text(model.identifier(of: task))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(task.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, 10)
            .frame(width: listWidth, alignment: .leading)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(task.kind.color.opacity(isDone ? 0.35 : 0.85))
                    .overlay(alignment: .leading) {
                        if end - start > 64 {
                            Text(task.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                        }
                    }
                    .frame(width: max(end - start, 8), height: height - 12)
                    .offset(x: start)
            }
            .frame(width: timelineWidth, alignment: .leading)
        }
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: GanttView.corner, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selectedTaskID = task.id }
        .contextMenu { TaskMenu(model: model, task: task) }
        .help(helpText)
    }

    private var helpText: String {
        let last = span.end.addingTimeInterval(-1)
        return "\(model.identifier(of: task)) \(task.title)\n\(span.start.formatted(date: .abbreviated, time: .omitted)) – \(last.formatted(date: .abbreviated, time: .omitted))"
    }
}
