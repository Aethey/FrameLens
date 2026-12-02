import Foundation
import SwiftUI

struct HistoryCalendar: View {
    let calendar: Calendar
    let availableDays: Set<Date>
    let selectedDay: Date?
    let onSelect: (Date) -> Void

    @Environment(\.locale) private var locale
    @State private var month: Date

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    init(calendar: Calendar, availableDays: Set<Date>, selectedDay: Date?, onSelect: @escaping (Date) -> Void) {
        self.calendar = calendar
        self.availableDays = availableDays
        self.selectedDay = selectedDay
        self.onSelect = onSelect

        let today = Date.now
        let hasCurrentMonthRecords = availableDays.contains { calendar.isDate($0, equalTo: today, toGranularity: .month) }
        let defaultDate = hasCurrentMonthRecords ? today : (availableDays.max() ?? today)
        let date = selectedDay ?? defaultDate
        _month = State(initialValue: calendar.dateInterval(of: .month, for: date)?.start ?? date)
    }

    var body: some View {
        let weekdays = weekdayLabels
        let days = monthDays

        VStack(spacing: 11) {
            monthHeading
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    ForEach(weekdays.indices, id: \.self) { index in
                        Text(weekdays[index])
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WindowGlass.muted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 20)
                    }
                }
                .accessibilityHidden(true)

                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(days.indices, id: \.self) { index in
                        if let day = days[index] {
                            dayButton(day)
                        } else {
                            Color.clear.frame(height: 34).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 298)
        .background(WindowGlass.background)
    }

    private var monthHeading: some View {
        HStack(spacing: 8) {
            Button {
                moveMonth(by: -1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(CaptureGlassButtonStyle(compact: true))
            .help(L10n.historyCalendarPreviousMonth)
            .accessibilityLabel(Text(L10n.historyCalendarPreviousMonth))

            Text(month, format: dateFormat.year().month(.wide))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WindowGlass.highlight)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)

            Button {
                moveMonth(by: 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(CaptureGlassButtonStyle(compact: true))
            .help(L10n.historyCalendarNextMonth)
            .accessibilityLabel(Text(L10n.historyCalendarNextMonth))
        }
    }

    private var dateFormat: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    private var weekdayLabels: [String] {
        var displayCalendar = calendar
        displayCalendar.locale = locale
        let symbols = displayCalendar.veryShortStandaloneWeekdaySymbols
        let start = calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    private var monthDays: [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let firstWeekday = calendar.component(.weekday, from: interval.start)
        let leadingBlanks = (firstWeekday - calendar.firstWeekday + 7) % 7
        return (0..<42).map { slot in
            guard slot >= leadingBlanks,
                  let date = calendar.date(byAdding: .day, value: slot - leadingBlanks, to: interval.start),
                  date < interval.end else { return nil }
            return calendar.startOfDay(for: date)
        }
    }

    private func dayButton(_ day: Date) -> some View {
        let hasRecords = availableDays.contains(day)
        let isSelected = selectedDay.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let number = calendar.component(.day, from: day).formatted(.number.locale(locale))

        return HistoryCalendarDay(
            number: number, hasRecords: hasRecords, isSelected: isSelected,
            isToday: calendar.isDateInToday(day), onSelect: { onSelect(day) }
        )
        .accessibilityLabel(Text(day, format: dateFormat.weekday(.wide).year().month(.wide).day()))
        .accessibilityValue(Text(hasRecords ? L10n.historyCalendarHasRecords : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func moveMonth(by offset: Int) {
        guard let date = calendar.date(byAdding: .month, value: offset, to: month) else { return }
        month = calendar.dateInterval(of: .month, for: date)?.start ?? date
    }
}

private struct HistoryCalendarDay: View {
    let number: String
    let hasRecords: Bool
    let isSelected: Bool
    let isToday: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        let tint = isSelected ? WindowGlass.background : WindowGlass.highlight
        let surface = RoundedRectangle(cornerRadius: 8)

        Button(action: onSelect) {
            VStack(spacing: 3) {
                Text(number)
                    .font(.callout.weight(isSelected || isToday ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(tint)
                Circle()
                    .fill(hasRecords ? tint : .clear)
                    .frame(width: 4, height: 4)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(isSelected ? WindowGlass.highlight : (isHovered ? WindowGlass.panelRaised : .clear), in: surface)
            .overlay {
                if isToday && !isSelected {
                    surface.strokeBorder(WindowGlass.edge)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(surface)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
