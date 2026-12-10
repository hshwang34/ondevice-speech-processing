import Foundation
import os

/// The session's one clock. t = 0 is the moment the first captured sample was recorded, and the
/// clock runs in step with the sample clock (16 kHz sample n is at n / 16000 s): when capture stops for a
/// while (a phone call, a route change) the gap is subtracted, so live delays never include it.
///
/// Delays are then (time an event became visible, on this clock) − (word end, on the sample clock).
/// Thread-safe; `observe` is called once per captured buffer.
public final class SessionClock: Sendable {
    /// A buffer arriving later than its samples imply by more than this counts as a capture gap.
    public static let gapThreshold = 0.5

    private struct State {
        var anchor: ContinuousClock.Instant?
        var captured = 0.0
        var gaps = 0.0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Records a captured buffer: `seconds` of audio whose first sample was captured at `capturedAt`.
    public func observe(seconds: Double, capturedAt: ContinuousClock.Instant) {
        state.withLock { s in
            if let anchor = s.anchor {
                // Where this buffer should start if capture had been continuous since the anchor.
                let expected = anchor.advanced(by: .seconds(s.captured))
                let late = Self.seconds(capturedAt - expected)
                if late > Self.gapThreshold {
                    s.anchor = anchor.advanced(by: .seconds(late))
                    s.gaps += late
                }
            } else {
                s.anchor = capturedAt
            }
            s.captured += seconds
        }
    }

    /// Seconds on the session clock now (0 before the first sample).
    public func now() -> Double {
        let anchor = state.withLock { $0.anchor }
        guard let anchor else { return 0 }
        return Self.seconds(ContinuousClock.now - anchor)
    }

    /// Total capture gaps subtracted so far.
    public var gapSeconds: Double { state.withLock { $0.gaps } }

    static func seconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
