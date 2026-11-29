import SwiftUI

/// Hands its content the current time and redraws it each minute, so text that depends on the clock
/// (the date, the greeting, the streak's 4 am rollover) moves on while the screen stays open.
struct ClockReader<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        // A fixed start keeps the schedule the same across redraws and puts the ticks on whole minutes.
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: ScreenClock.interval)) { context in
            content(ScreenClock.now(context.date))
        }
    }
}

/// The time the screens show: the real time, except in a UI test run started with
/// `-uiTestClock yyyy-MM-ddTHH:mm:ss` (local time), where it starts there and redraws each second.
enum ScreenClock {
    static let interval: TimeInterval = offset == nil ? 60 : 1

    static func now(_ real: Date) -> Date { offset.map { real.addingTimeInterval($0) } ?? real }

    private static let offset: TimeInterval? = {
        #if DEBUG
        guard let text = UserDefaults.standard.string(forKey: "uiTestClock") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: text).map { $0.timeIntervalSinceNow }
        #else
        return nil
        #endif
    }()
}
