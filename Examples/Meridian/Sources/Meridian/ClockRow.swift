import SwiftUI

struct ClockRow: View {
    let city: City
    let instant: Date

    var body: some View {
        let hour = city.hour(at: instant)
        let work = city.workingHours(on: instant)
        let local = Date.FormatStyle(timeZone: city.zone)

        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(city.name).font(.headline)
                Text(instant, format: local.weekday().month().day())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 120, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(0..<24) { slot in
                        Capsule()
                            .fill(work.contains(slot) ? .teal : .secondary)
                            .opacity(slot == hour ? 1 : 0.4)
                            .frame(height: slot == hour ? 16 : 8)
                    }
                }
                .accessibilityHidden(true)

                Text(status(work, hour: hour))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(instant, format: local.hour().minute())
                .font(.system(.title2, design: .rounded))
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: 112, alignment: .trailing)
        }
        .environment(\.timeZone, city.zone)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func status(_ hours: Range<Int>, hour: Int) -> String {
        if hours.isEmpty { return "Weekend" }
        return hours.contains(hour) ? "Working hours" : "After hours"
    }
}
