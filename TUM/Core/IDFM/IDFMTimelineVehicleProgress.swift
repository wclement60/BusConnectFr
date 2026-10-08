import Foundation

/// The selected course's vertical rail uses the same forecast progress as the
/// map. Values are row indexes, never a GPS fix or a distance in metres.
enum IDFMTimelineVehicleProgress {
    struct Sample: Equatable {
        let progress: Double
        let nextStopIndex: Int
        let atStopIndex: Int?
        let passedStopCount: Int
    }

    static func resolve(position: IDFMVehicleProgress.Position, stopCount: Int) -> Sample? {
        guard position.basis == .primForecast, stopCount > 0,
              (0..<stopCount).contains(position.fromIndex),
              (0..<stopCount).contains(position.toIndex),
              position.toIndex == position.fromIndex || position.toIndex == position.fromIndex + 1,
              position.fraction.isFinite, (0..<1).contains(position.fraction) else { return nil }
        let stopped = position.fromIndex == position.toIndex
        let progress = Double(position.fromIndex)
            + Double(position.toIndex - position.fromIndex) * position.fraction
        return Sample(progress: progress, nextStopIndex: position.toIndex,
                      atStopIndex: stopped ? position.fromIndex : nil,
                      passedStopCount: stopped ? position.fromIndex : position.fromIndex + 1)
    }
}
