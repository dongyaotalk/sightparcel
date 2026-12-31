import Foundation

// A dispatch queue or an actor alone does not guarantee thread identity.
final class CaptureWorker {
    typealias Job = (Result<Bridge, Error>) -> Void
    private let condition = NSCondition()
    private var queue = [Job]()
    private var stopped = false
    private var onClose: ((Error?) -> Void)?

    init() {
        let worker = Thread { [self] in run() }
        worker.name = "SightParcel capture"
        worker.qualityOfService = .userInitiated
        worker.start()
    }

    @discardableResult
    func submit(_ job: @escaping Job) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !stopped, queue.count < 8 else { return false }
        queue.append(job)
        condition.signal()
        return true
    }

    // The UI cancels its own live ticket before closing the queue.
    func shutdown(_ completion: @escaping (Error?) -> Void) {
        condition.lock()
        defer { condition.unlock() }
        guard !stopped else { return }
        stopped = true
        onClose = completion
        condition.signal()
    }

    private func take() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while queue.isEmpty && !stopped { condition.wait() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    private func run() {
        let bridge = Result { try Bridge() }
        while let job = take() {
            autoreleasepool { job(bridge) }
        }
        do {
            try bridge.get().close()
            onClose?(nil)
        } catch { onClose?(error) }
        onClose = nil
    }
}

extension CaptureWorker {
    func enqueue<T>(_ job: @escaping (Bridge) throws -> T,
                            _ callback: @escaping (Result<T,Error>) -> Void) {
        guard submit({ bridge in
            let result = Result { try job(bridge.get()) }
            DispatchQueue.main.async { autoreleasepool { callback(result) } }
        }) else { callback(.failure(CaptureFailure(13))); return }
    }
}
