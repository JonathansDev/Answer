import AppKit
import QuartzCore

/// What the main thread has to do when the key arrives.
public enum MainThreadLoad: Hashable, Sendable {
    case idle
    /// Work of this length stands in the main queue ahead of every key.
    case busy(Duration)
}

public enum FrameDrawing: Hashable, Sendable {
    /// What the key marked as needing display is drawn and handed to the system, in an offscreen window.
    case changes
    /// The whole view is drawn into a bitmap: an upper bound, for a view whose changes an offscreen
    /// window may not draw.
    case wholeView
}

/// The time from a key to the finished frame of `view`: 4 rounds of `runs` keys, judged as `measureTime`
/// judges. Each key goes through the main queue, and the clock runs from queuing it until the drawing
/// is handed over. An offscreen window shows nothing of how long the system then takes to composite
/// the frame and put it on a screen, of the wait for the screen's next refresh, or of the way of a real
/// key from the keyboard through the input method to the app.
@MainActor
public func measureFrame(
    rule: String, what: String, input: String, view: NSView, load: MainThreadLoad = .idle,
    drawing: FrameDrawing = .changes, target: Double = 8, runs: Int = 100, warmUps: Int = 10,
    previous: Double? = nil, attempt: Int = runAttempt(), key: @escaping @MainActor () -> Void
) async -> MeasuredResult {
    let stage = ViewStage(view)
    defer { stage.close() }
    stage.window.orderBack(nil)
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    CATransaction.flush()

    let frame: @MainActor () -> Void = {
        key()
        view.layoutSubtreeIfNeeded()
        switch drawing {
        case .changes:
            view.displayIfNeeded()
        case .wholeView:
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
        }
        CATransaction.flush()
    }

    for _ in 0..<max(0, warmUps) {
        _ = await queuedTime(load: load, frame)
    }
    let measuredRuns = max(0, runs)
    var rounds: [Double] = []
    for _ in 0..<4 {
        var samples: [Double] = []
        samples.reserveCapacity(measuredRuns)
        for _ in 0..<measuredRuns {
            samples.append(await queuedTime(load: load, frame))
        }
        rounds.append(percentile99(samples))
    }

    let loadName: String
    switch load {
    case .idle: loadName = "idle main thread"
    case .busy(let slice): loadName = "main thread busy for \(slice) ahead of each key"
    }
    return MeasuredResult(
        rule: rule, what: what, input: "\(input), \(loadName)", runs: measuredRuns, rounds: rounds,
        target: target, previous: previous, attempt: attempt)
}

/// Milliseconds from queuing `frame` on the main queue, behind the load, until it has run.
@MainActor
private func queuedTime(load: MainThreadLoad, _ frame: @escaping @MainActor () -> Void) async -> Double {
    await withCheckedContinuation { (done: CheckedContinuation<Double, Never>) in
        if case .busy(let slice) = load {
            DispatchQueue.main.async {
                let clock = ContinuousClock()
                let end = clock.now.advanced(by: slice)
                while clock.now < end {}
            }
        }
        let clock = ContinuousClock()
        let start = clock.now
        DispatchQueue.main.async {
            MainActor.assumeIsolated { frame() }
            let components = start.duration(to: clock.now).components
            done.resume(returning: Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15)
        }
    }
}
