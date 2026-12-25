import FormatChefCore
import Foundation
import Observation

/// Writes down what the list still has to do, a second after it changes, so that it is there again after a quit or a crash.
@MainActor
final class QueueStore {
    private struct Contents: Codable, Equatable {
        var version = 1
        var jobs: [SavedJob]
    }

    private let file: URL
    private let queue: ConversionQueue
    private var written: [SavedJob] = []
    private var isStopped = false

    init(file: URL, queue: ConversionQueue) {
        self.file = file
        self.queue = queue
    }

    /// Puts back what the last launch left, then keeps up with the list.
    func start() {
        if let contents = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(Contents.self, from: $0) }) {
            written = contents.jobs
            queue.restore(contents.jobs)
        }
        watch()
    }

    private func watch() {
        withObservationTracking { _ = queue.unfinished } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.isStopped else { return }
                self.save()
                self.watch()
            }
        }
    }

    func save() {
        let jobs = queue.unfinished
        guard !isStopped, jobs != written else { return }
        if (try? JSONEncoder().encode(Contents(jobs: jobs)).write(to: file, options: .atomic)) != nil { written = jobs }
    }

    /// For quitting: what is stopped from here on was still to be done.
    func stop() {
        save()
        isStopped = true
    }
}
