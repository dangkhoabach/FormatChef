import FormatChefCore
import Foundation
import Observation

/// Writes down what the list still has to do, a second after it changes, so that it is there again after a quit or a crash.
@MainActor
final class QueueStore {
    private nonisolated struct Contents: Codable, Equatable {
        var version = 1
        var jobs: [SavedJob]
    }

    private let file: URL
    private let queue: ConversionQueue
    private var written: [SavedJob]? = []
    private var isStarted = false
    private var isStopped = false
    private var willSave = false
    private let writer = DispatchQueue(label: "com.dangkhoabach.formatchef.queue")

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
        isStarted = true
    }

    func saveSoon() {
        guard isStarted, !willSave else { return }
        willSave = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            willSave = false
            save()
        }
    }

    private func save() {
        let jobs = queue.unfinished
        guard !isStopped, jobs != written else { return }
        written = jobs
        // Ten thousand files are a few megabytes: not on the main thread.
        writer.async { [file] in try? JSONEncoder().encode(Contents(jobs: jobs)).write(to: file, options: .atomic) }
    }

    /// For quitting: what is stopped from here on was still to be done.
    func stop() {
        // Once more in any case: the last time there may have been no room for it.
        written = nil
        save()
        isStopped = true
        writer.sync {}
    }
}
