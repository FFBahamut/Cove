import CoveCore
import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// The two telemetry rings in the expanded pill.
public enum TelemetryGauge: String, Sendable, CaseIterable, Hashable {
    case cpu
    case memory
}

extension NotchInteraction {
    /// Extra slack around a ring for hover detection.
    public static let gaugeHitPadding: CGFloat = 6

    /// Which ring (if any) is under `localPoint`. `frames` are the rings'
    /// frames in panel-local coordinates (published by SwiftUI).
    public static func gauge(at localPoint: CGPoint, frames: [TelemetryGauge: CGRect]) -> TelemetryGauge? {
        for gauge in TelemetryGauge.allCases {
            guard let frame = frames[gauge], !frame.isNull, !frame.isEmpty else { continue }
            if frame.insetBy(dx: -gaugeHitPadding, dy: -gaugeHitPadding).contains(localPoint) {
                return gauge
            }
        }
        return nil
    }
}

/// Debounced "which ring is hovered" tracker. Shows instantly, hides after a
/// short grace period, and keeps the detail list open while the pointer is
/// over the list itself (so the user can read it), without flicker when the
/// pointer crosses the small gap between ring and list.
public struct GaugeHoverTracker: Sendable, Equatable {
    public static let defaultHideDelay: TimeInterval = 0.25

    public private(set) var active: TelemetryGauge?
    private var pendingHideSince: TimeInterval?
    public let hideDelay: TimeInterval

    public init(hideDelay: TimeInterval = GaugeHoverTracker.defaultHideDelay) {
        self.hideDelay = max(hideDelay, 0)
    }

    /// - Parameters:
    ///   - hovered: ring directly under the pointer (nil if none).
    ///   - insideDetail: pointer is over the detail list of the active ring.
    ///   - expanded: the telemetry pill is visible (collapsing resets).
    /// - Returns: the ring whose detail list should be shown.
    @discardableResult
    public mutating func update(hovered: TelemetryGauge?, insideDetail: Bool, expanded: Bool, now: TimeInterval)
        -> TelemetryGauge?
    {
        guard expanded else {
            active = nil
            pendingHideSince = nil
            return nil
        }
        if let hovered {
            active = hovered
            pendingHideSince = nil
        } else if active != nil {
            if insideDetail {
                pendingHideSince = nil
            } else if let since = pendingHideSince {
                if now - since >= hideDelay {
                    active = nil
                    pendingHideSince = nil
                }
            } else {
                pendingHideSince = now
                if hideDelay == 0 {
                    active = nil
                    pendingHideSince = nil
                }
            }
        }
        return active
    }

    /// When a pending hide will commit (for scheduling a one-shot timer).
    public var deadline: TimeInterval? {
        guard active != nil, let since = pendingHideSince else { return nil }
        return since + hideDelay
    }
}
