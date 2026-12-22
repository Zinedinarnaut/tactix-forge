import SwiftUI

struct WorldClockView: View {
    @State private var preview: Date?

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let instant = preview ?? clock.date

            VStack(spacing: 0) {
                timePicker(now: clock.date)
                    .padding(20)

                Divider()

                List(City.all) { city in
                    ClockRow(city: city, instant: instant)
                }
                .listStyle(.inset)
                .alternatingRowBackgrounds()
            }
        }
        .frame(minWidth: 500, minHeight: 420)
    }

    private func timePicker(now: Date) -> some View {
        let selection = Binding(
            get: { preview ?? now },
            set: { preview = $0 }
        )

        return HStack {
            DatePicker("Local time", selection: selection)
            Spacer()
            Button("Now", systemImage: "clock.arrow.circlepath") {
                preview = nil
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(preview == nil)
        }
    }
}
