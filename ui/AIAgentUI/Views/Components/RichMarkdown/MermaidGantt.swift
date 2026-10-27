//
//  MermaidGantt.swift
//  AIAgentUI
//
//  Mermaid Gantt charts drawn natively: sections, tasks as bars on a shared timeline,
//  milestones as diamonds. Only `YYYY-MM-DD` dates and d / w / h durations; anything that
//  would change what the dates mean (`excludes`, `inclusiveEndDates`, another date format) or
//  would be live (`click`) shows as code. Diagram source is model text.
//

import SwiftUI

struct MermaidGantt: Equatable, Sendable {
    enum State: Equatable, Sendable { case normal, done, active, critical, milestone }

    struct Task: Equatable, Sendable {
        let label: String
        /// Index into `sections`.
        let section: Int
        let start: Date
        let end: Date
        let state: State
    }

    var title: String?
    var sections: [String]
    var tasks: [Task]

    static let maxTasks = 120
    /// The longest chart (first start to last end) it draws: ten years.
    static let maxSpanDays: Double = 3660

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    /// `YYYY-MM-DD` (UTC), the way the source writes dates.
    static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              self.day(date) == text else { return nil }  // 2026-02-30 doesn't round-trip
        return date
    }

    /// `3d`, `2w`, `12h` (whole or decimal) in seconds; nil for any other unit.
    static func duration(_ text: String) -> TimeInterval? {
        guard let unit = text.last, let amount = Double(text.dropLast()), amount >= 0, amount.isFinite else { return nil }
        let seconds: Double
        switch unit {
        case "d": seconds = amount * 86_400
        case "w": seconds = amount * 7 * 86_400
        case "h": seconds = amount * 3_600
        default: return nil
        }
        return seconds <= maxSpanDays * 86_400 ? seconds : nil
    }

    private static let skipped = ["axisFormat ", "tickInterval ", "todayMarker ", "weekday ", "displayMode ", "topAxis"]
    private static let refused = ["excludes ", "includes ", "inclusiveEndDates", "click ", "call "]

    static func parse(_ source: String) -> MermaidGantt? {
        let statements = MermaidDiagram.statements(source)
        guard statements.first == "gantt" else { return nil }
        var gantt = MermaidGantt(title: nil, sections: [], tasks: [])
        var ends: [String: Date] = [:]
        for statement in statements.dropFirst() {
            if refused.contains(where: { statement.hasPrefix($0) }) { return nil }
            if skipped.contains(where: { statement.hasPrefix($0) }) { continue }
            if statement.hasPrefix("dateFormat ") {
                guard statement.dropFirst(11).trimmingCharacters(in: .whitespaces) == "YYYY-MM-DD" else { return nil }
                continue
            }
            if statement.hasPrefix("title ") {
                gantt.title = MermaidDiagram.shortened(String(statement.dropFirst(6)).trimmingCharacters(in: .whitespaces),
                                                       MermaidDiagram.maxTextCharacters)
                continue
            }
            if statement.hasPrefix("section ") {
                gantt.sections.append(MermaidDiagram.shortened(String(statement.dropFirst(8)).trimmingCharacters(in: .whitespaces),
                                                               MermaidDiagram.maxLabelCharacters))
                continue
            }
            guard let colon = statement.firstIndex(of: ":"), gantt.tasks.count < maxTasks else { return nil }
            let label = statement[..<colon].trimmingCharacters(in: .whitespaces)
            var items = statement[statement.index(after: colon)...].split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !label.isEmpty else { return nil }
            var tags: Set<String> = []
            while let first = items.first, ["done", "active", "crit", "milestone"].contains(first) {
                tags.insert(first)
                items.removeFirst()
            }
            var id: String?
            if items.count == 3 { id = items.removeFirst() }
            guard (1...2).contains(items.count) else { return nil }
            let start: Date
            if items.count == 2 {
                let from = items.removeFirst()
                if from.hasPrefix("after ") {
                    let after = from.dropFirst(6).split(separator: " ").map { ends[String($0)] }
                    guard !after.isEmpty, !after.contains(where: { $0 == nil }), let latest = after.compactMap({ $0 }).max() else {
                        return nil
                    }
                    start = latest
                } else {
                    guard let day = date(from) else { return nil }
                    start = day
                }
            } else {
                guard let previous = gantt.tasks.last?.end else { return nil }  // starts after the task before
                start = previous
            }
            let end: Date
            if let length = duration(items[0]) {
                end = start.addingTimeInterval(length)
            } else if let day = date(items[0]), day >= start {
                end = day
            } else {
                return nil
            }
            if gantt.sections.isEmpty { gantt.sections.append("") }  // tasks before any section
            let state: State = tags.contains("milestone") ? .milestone : tags.contains("crit") ? .critical
                : tags.contains("active") ? .active : tags.contains("done") ? .done : .normal
            gantt.tasks.append(Task(label: MermaidDiagram.shortened(label, MermaidDiagram.maxLabelCharacters),
                                    section: gantt.sections.count - 1, start: start, end: end, state: state))
            if let id {
                guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
                ends[id] = end
            }
        }
        guard let first = gantt.tasks.map(\.start).min(), let last = gantt.tasks.map(\.end).max(),
              last.timeIntervalSince(first) <= maxSpanDays * 86_400 else { return nil }
        return gantt
    }

    /// What VoiceOver reads: each section's tasks with their days and state.
    var summary: String {
        func phrase(_ task: Task) -> String {
            var text = task.label + ", " + (task.state == .milestone ? Self.day(task.start)
                                            : "\(Self.day(task.start)) to \(Self.day(task.end))")
            switch task.state {
            case .normal: break
            case .done: text += ", done"
            case .active: text += ", active"
            case .critical: text += ", critical"
            case .milestone: text += ", milestone"
            }
            return text
        }
        let parts = sections.indices.compactMap { index -> String? in
            let inSection = tasks.filter { $0.section == index }.map(phrase)
            guard !inSection.isEmpty else { return nil }
            return (sections[index].isEmpty ? "" : sections[index] + ": ") + inSection.joined(separator: "; ")
        }
        return "Gantt chart: " + (title.map { $0 + ". " } ?? "") + parts.joined(separator: ". ")
    }
}

enum MermaidGanttLayout {
    static let rowHeight: CGFloat = 22
    static let axisHeight: CGFloat = 20
    static let labelGap: CGFloat = 12
    static let milestoneSize: CGFloat = 10

    struct Row: Equatable {
        let label: String
        let isSection: Bool
        let state: MermaidGantt.State?
        /// The bar (a milestone's diamond box) in the drawing's coordinates; nil for a section.
        let bar: CGRect?
        let y: CGFloat
    }

    struct Layout: Equatable {
        let rows: [Row]
        let timelineX: CGFloat
        let timelineWidth: CGFloat
        let size: CGSize
        /// Tick positions along the timeline with their dates.
        let ticks: [CGFloat]
        let tickDates: [Date]
    }

    static func layout(_ gantt: MermaidGantt) -> Layout {
        let start = gantt.tasks.map(\.start).min() ?? Date(timeIntervalSince1970: 0)
        let end = gantt.tasks.map(\.end).max() ?? start
        let span = max(end.timeIntervalSince(start), 3_600)
        let days = span / 86_400
        let longest = (gantt.sections + gantt.tasks.map(\.label)).map(\.count).max() ?? 0
        let labelWidth = min(180, max(60, CGFloat(longest) * 6.6))
        let timelineX = labelWidth + labelGap
        let timelineWidth = min(720, max(240, CGFloat(days) * 24))
        func x(_ date: Date) -> CGFloat { timelineX + CGFloat(date.timeIntervalSince(start) / span) * timelineWidth }
        var rows: [Row] = []
        var y = axisHeight
        for (index, section) in gantt.sections.enumerated() {
            if !section.isEmpty {
                rows.append(Row(label: section, isSection: true, state: nil, bar: nil, y: y))
                y += rowHeight
            }
            for task in gantt.tasks where task.section == index {
                let bar: CGRect
                if task.state == .milestone {
                    let center = min(max(x(task.start), timelineX + milestoneSize / 2), timelineX + timelineWidth - milestoneSize / 2)
                    bar = CGRect(x: center - milestoneSize / 2, y: y + (rowHeight - milestoneSize) / 2,
                                 width: milestoneSize, height: milestoneSize)
                } else {
                    let left = x(task.start)
                    bar = CGRect(x: left, y: y + 4, width: max(2, min(x(task.end), timelineX + timelineWidth) - left),
                                 height: rowHeight - 8)
                }
                rows.append(Row(label: task.label, isSection: false, state: task.state, bar: bar, y: y))
                y += rowHeight
            }
        }
        let fractions: [Double] = [0, 0.25, 0.5, 0.75, 1]
        return Layout(rows: rows, timelineX: timelineX, timelineWidth: timelineWidth,
                      size: CGSize(width: timelineX + timelineWidth, height: y),
                      ticks: fractions.map { timelineX + CGFloat($0) * timelineWidth },
                      tickDates: fractions.map { start.addingTimeInterval(span * $0) })
    }
}

struct MermaidGanttView: View {
    let gantt: MermaidGantt
    /// False for Copy as Image: ImageRenderer can't draw an AppKit scroll view.
    var scrolls = true

    var body: some View {
        let layout = MermaidGanttLayout.layout(gantt)
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let title = gantt.title {
                Text(verbatim: title).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
            }
            if scrolls {
                ScrollView(.horizontal, showsIndicators: false) { drawing(layout) }
            } else {
                drawing(layout)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: gantt.summary))
    }

    static func color(_ state: MermaidGantt.State) -> Color {
        switch state {
        case .normal: return Theme.accent.opacity(0.55)
        case .active: return Theme.accent
        case .done: return Theme.fg3
        case .critical: return Theme.danger
        case .milestone: return Theme.fg1
        }
    }

    private func drawing(_ layout: MermaidGanttLayout.Layout) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for x in layout.ticks {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: MermaidGanttLayout.axisHeight - 4))
                    line.addLine(to: CGPoint(x: x, y: layout.size.height))
                    context.stroke(line, with: .color(Theme.fg3.opacity(0.35)), lineWidth: 1)
                }
                for row in layout.rows {
                    guard let bar = row.bar, let state = row.state else { continue }
                    if state == .milestone {
                        var diamond = Path()
                        diamond.move(to: CGPoint(x: bar.midX, y: bar.minY))
                        diamond.addLine(to: CGPoint(x: bar.maxX, y: bar.midY))
                        diamond.addLine(to: CGPoint(x: bar.midX, y: bar.maxY))
                        diamond.addLine(to: CGPoint(x: bar.minX, y: bar.midY))
                        diamond.closeSubpath()
                        context.fill(diamond, with: .color(Self.color(state)))
                    } else {
                        context.fill(Path(roundedRect: bar, cornerRadius: 3), with: .color(Self.color(state)))
                    }
                }
            }
            ForEach(Array(layout.tickDates.enumerated()), id: \.offset) { index, date in
                // The chart's days are UTC midnights: shown in UTC, so Oct 1 never reads Sep 30.
                Text(date, format: Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day())
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.fg3)
                    .fixedSize()
                    .position(x: layout.ticks[index], y: MermaidGanttLayout.axisHeight / 2 - 2)
            }
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, row in
                Text(verbatim: row.label)
                    .font(row.isSection ? Theme.Fonts.capsLabel : Theme.Fonts.secondaryBody)
                    .foregroundStyle(row.isSection ? Theme.fg3 : Theme.fg1)
                    .lineLimit(1)
                    .frame(width: layout.timelineX - MermaidGanttLayout.labelGap, alignment: .leading)
                    .position(x: (layout.timelineX - MermaidGanttLayout.labelGap) / 2,
                              y: row.y + MermaidGanttLayout.rowHeight / 2)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .padding(.trailing, Theme.Spacing.m)  // room for the last tick's date
    }
}
