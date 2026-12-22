import SwiftUI

struct HistoryCalendarView: View {
    @Binding var selectedDay: Date
    let availableDays: Set<Date> // startOfDay dates

    @State private var monthAnchor: Date = Date()
    private let calendar = Calendar.current

    init(selectedDay: Binding<Date>, availableDays: Set<Date>) {
        _selectedDay = selectedDay
        self.availableDays = availableDays
        _monthAnchor = State(initialValue: selectedDay.wrappedValue)
    }

    var body: some View {
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: monthAnchor))!
        let days = gridDays(forMonthStarting: monthStart)

        VStack(alignment: .leading, spacing: 10) {
            header(monthStart: monthStart)

            HStack(spacing: 0) {
                ForEach(weekdaySymbols, id: \.self) { sym in
                    Text(sym)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                ForEach(days, id: \.self) { day in
                    dayCell(day: day, monthStart: monthStart)
                }
            }

            HStack {
                Button {
                    selectedDay = Date()
                    monthAnchor = selectedDay
                } label: {
                    Label("Today", systemImage: "calendar")
                }
                Spacer()
            }
            .padding(.top, 4)
        }
        .padding(12)
        .frame(width: 320)
    }

    private var weekdaySymbols: [String] {
        // Start of week in current locale
        var symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        if first > 0 {
            symbols = Array(symbols[first...]) + Array(symbols[..<first])
        }
        return symbols
    }

    @ViewBuilder
    private func header(monthStart: Date) -> some View {
        HStack {
            Button {
                monthAnchor = calendar.date(byAdding: .month, value: -1, to: monthAnchor) ?? monthAnchor
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.plain)

            Spacer()

            Text(monthStart, format: Date.FormatStyle().month(.wide).year())
                .font(.headline)

            Spacer()

            Button {
                monthAnchor = calendar.date(byAdding: .month, value: 1, to: monthAnchor) ?? monthAnchor
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.plain)
        }
    }

    private func gridDays(forMonthStarting monthStart: Date) -> [Date] {
        let range = calendar.range(of: .day, in: .month, for: monthStart)!
        let firstOfMonth = monthStart

        // Determine leading padding to align with firstWeekday.
        let weekdayOfFirst = calendar.component(.weekday, from: firstOfMonth) // 1..7
        let firstWeekday = calendar.firstWeekday // 1..7
        var leading = weekdayOfFirst - firstWeekday
        if leading < 0 { leading += 7 }

        var days: [Date] = []
        days.reserveCapacity(42)

        if leading > 0 {
            for i in stride(from: leading, to: 0, by: -1) {
                if let d = calendar.date(byAdding: .day, value: -i, to: firstOfMonth) {
                    days.append(d)
                }
            }
        }

        for day in range {
            if let d = calendar.date(byAdding: .day, value: day - 1, to: firstOfMonth) {
                days.append(d)
            }
        }

        while days.count % 7 != 0 { // fill to whole weeks
            if let last = days.last, let next = calendar.date(byAdding: .day, value: 1, to: last) {
                days.append(next)
            } else {
                break
            }
        }

        // Cap to 6 rows for stable layout.
        while days.count < 42 {
            if let last = days.last, let next = calendar.date(byAdding: .day, value: 1, to: last) {
                days.append(next)
            } else {
                break
            }
        }

        return days
    }

    @ViewBuilder
    private func dayCell(day: Date, monthStart: Date) -> some View {
        let start = calendar.startOfDay(for: day)
        let isInMonth = calendar.isDate(day, equalTo: monthStart, toGranularity: .month)
        let isSelected = calendar.isDate(start, inSameDayAs: selectedDay)
        let hasData = availableDays.contains(start)
        let dataColor = Color(nsColor: .systemGreen)

        Button {
            selectedDay = start
        } label: {
            Text(String(calendar.component(.day, from: day)))
                .fontWeight(hasData ? .semibold : .regular)
                .foregroundStyle(
                    isSelected
                        ? .primary
                        : (hasData && isInMonth ? dataColor : (isInMonth ? .primary : .secondary))
                )
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isSelected
                                ? Color.accentColor.opacity(0.22)
                                : (hasData && isInMonth ? dataColor.opacity(0.18) : Color.clear)
                        )
                )
        }
        .buttonStyle(.plain)
        .help(hasData ? "Has data" : "")
    }
}

