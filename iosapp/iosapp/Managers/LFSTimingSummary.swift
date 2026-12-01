import Foundation

/// Which downloads the timings page includes. Small is the grid
/// thumbnail bucket. The 1024 preview and originals are big.
enum LFSObjectSizeFilter: Hashable {
    case all
    case small
    case large

    /// Grid thumbnails stay under this. The fullscreen preview and
    /// originals are larger, so the two filters do not mix them.
    static let boundary: Int64 = 50_000

    /// An object of exactly `boundary` bytes is big, so small and big
    /// together cover every download.
    func matches(_ objectBytes: Int64) -> Bool {
        switch self {
        case .all:
            return true
        case .small:
            return objectBytes < Self.boundary
        case .large:
            return objectBytes >= Self.boundary
        }
    }
}

/// p50, p90, and p99 for finished object downloads. Computed from
/// rows the log already stored, so the page does not record anything.
struct LFSTimingSummary: Equatable {
    struct Percentiles: Equatable {
        var p50: Int
        var p90: Int
        var p99: Int
    }

    /// One window of the log. A nil percentile means no sample had
    /// that time, which is different from a download that took 0 ms.
    struct Interval: Equatable {
        var count: Int
        var ttfb: Percentiles?
        var total: Percentiles?
    }

    var sinceAppStart: Interval
    var longTerm: Interval

    /// Builds both windows for one size. Since app start is the rows
    /// from this launch. Long term is every matching row still kept.
    static func make(
        rows: [LFSRequestLogRow],
        size: LFSObjectSizeFilter,
        appStartedAtMs: Int64
    ) -> LFSTimingSummary {
        let downloads = rows.filter { row in
            row.operation == "download"
                && row.httpStatus == 200
                && row.urlErrorCode == nil
                && size.matches(row.objectBytes)
        }
        let sinceStart = downloads.filter { $0.recordedAtMs >= appStartedAtMs }
        return LFSTimingSummary(
            sinceAppStart: interval(sinceStart),
            longTerm: interval(downloads)
        )
    }

    /// Count is every matching download. TTFB drops rows that never
    /// reported one, so a missing time is not stored as zero.
    private static func interval(_ rows: [LFSRequestLogRow]) -> Interval {
        Interval(
            count: rows.count,
            ttfb: percentiles(of: rows.compactMap(\.ttfbMs)),
            total: percentiles(of: rows.map(\.totalMs))
        )
    }

    /// Nearest rank. The chosen sample is one that happened, so a
    /// short log cannot invent a time between two downloads.
    private static func percentiles(of samples: [Int]) -> Percentiles? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        return Percentiles(
            p50: rank(sorted, percent: 50),
            p90: rank(sorted, percent: 90),
            p99: rank(sorted, percent: 99)
        )
    }

    /// `ceil(percent / 100 * count)` in integer arithmetic. A binary
    /// 0.9 is slightly off the decimal, which would select the
    /// neighboring sample.
    private static func rank(_ sorted: [Int], percent: Int) -> Int {
        let count = sorted.count
        let oneBased = (count * percent + 99) / 100
        let index = min(max(oneBased, 1), count) - 1
        return sorted[index]
    }
}
