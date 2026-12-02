import Foundation
import Testing
@testable import TracksCore

@MainActor
struct DriveReadingsOrderTests {
    /// As `DriveDetector` takes Core Motion's readings: yielded from a serial queue, taken by
    /// one main-actor task. A still reading must never land before the car reading it follows.
    @Test func `readings from a serial queue are taken in the order they came`() async {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let (stream, feed) = AsyncStream.makeStream(of: DriveSense.Reading.self)
        var sense = DriveSense()
        var taken: [Date] = []
        let taking = Task {
            for await reading in stream {
                taken.append(reading.date)
                _ = sense.take(reading)
            }
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        for minute in 0..<500 {
            queue.addOperation {
                feed.yield(DriveSense.Reading(date: start.addingTimeInterval(Double(minute) * 60), isAutomotive: minute < 499))
            }
        }
        queue.addOperation { feed.finish() }
        await taking.value
        #expect(taken.count == 500)
        #expect(taken == taken.sorted())
        #expect(sense.isDriving)
        #expect(sense.endsAt == start.addingTimeInterval(499 * 60 + DriveSense.lingering))
    }
}
