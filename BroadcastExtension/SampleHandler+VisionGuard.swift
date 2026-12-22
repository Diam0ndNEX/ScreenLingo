import Foundation
import Vision

// 2.8.3: one OCR read hung for 256 s in report 2.8.2 build 136 (iPad, iPadOS 27.0.1) and translation stopped for the
// rest of the session: the read held `recognitionLock`, so every later frame was dropped. Vision now runs on its own
// queue with a time limit. Past the limit the request is cancelled; if it still does not return, that queue is left
// behind (its thread stays blocked) and the next read uses a new queue and new requests, so capture keeps going.
// Unverified on a device: nothing was compiled for iOS here. Which step hung in build 136 is not known; the heartbeat
// now says whether a stuck read is inside Vision.

/// Outcome of one guarded Vision perform.
enum VisionRunOutcome { case finished, failed, cancelled, abandoned }

/// Runs Vision requests with a time limit. Used only while `recognitionLock` is held (one read at a time).
final class VisionRunner: @unchecked Sendable {
    private final class Result: @unchecked Sendable { var ok = false }
    private var queue: DispatchQueue
    private var generation = 0
    private let stateLock = NSLock()
    private var runningSince: Double?
    private var cancelledCount = 0
    private var abandonedCount = 0
    /// Whole-broadcast counts, safe from the heartbeat timer.
    var cancelled: Int { stateLock.lock(); defer { stateLock.unlock() }; return cancelledCount }
    var abandoned: Int { stateLock.lock(); defer { stateLock.unlock() }; return abandonedCount }

    init() { queue = DispatchQueue(label: "screenlingo.vision.0", qos: .userInitiated) }

    /// Seconds the Vision call now running has taken, nil when none runs. Safe from the heartbeat timer.
    var busySeconds: Double? {
        stateLock.lock(); defer { stateLock.unlock() }
        return runningSince.map { max(0, ProcessInfo.processInfo.systemUptime - $0) }
    }

    func perform(_ handler: VNImageRequestHandler, _ requests: [VNRequest], limit: Double) -> VisionRunOutcome {
        let done = DispatchSemaphore(value: 0)
        let result = Result()
        stateLock.lock(); runningSince = ProcessInfo.processInfo.systemUptime; stateLock.unlock()
        defer { stateLock.lock(); runningSince = nil; stateLock.unlock() }
        queue.async {
            result.ok = (try? handler.perform(requests)) != nil
            done.signal()
        }
        if done.wait(timeout: .now() + VisionReadLimit.seconds(limit)) == .success { return result.ok ? .finished : .failed }
        for request in requests { request.cancel() }
        stateLock.lock(); cancelledCount += 1; stateLock.unlock()
        if done.wait(timeout: .now() + VisionReadLimit.cancelGrace) == .success { return .cancelled }
        // Still blocked after the cancel: leave that queue behind and continue on a new one.
        generation += 1
        stateLock.lock(); abandonedCount += 1; stateLock.unlock()
        queue = DispatchQueue(label: "screenlingo.vision.\(generation)", qos: .userInitiated)
        return .abandoned
    }
}

extension SampleHandler {
    /// Performs one OCR request through the guard. Returns false when there are no usable results. After a cancel or
    /// an abandoned call the cached requests are dropped: a request still owned by a blocked Vision call is never reused.
    func guardedPerform(_ handler: VNImageRequestHandler, _ request: VNRequest) -> Bool {
        switch visionRunner.perform(handler, [request], limit: VisionReadLimit.normal) {
        case .finished: return true
        case .failed: return false
        case .cancelled, .abandoned:
            cachedRequest = nil; cachedRequestKey = ""
            cachedFastRequest = nil; cachedFastRequestKey = ""
            requestPool.removeAll() // 3.0.0
            return false
        }
    }
}
