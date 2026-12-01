import Testing
@testable import iosapp

// The timings page is a filter over the request log. These tests pin
// the percentiles and which rows count, so a timeout or a batch
// handshake cannot move p99.
@Suite("LFS Timing Summary Tests")
struct LFSTimingSummaryTests {
    private let startedAtMs: Int64 = 1_000

    // p99 has to be a sample that happened. Interpolating a small
    // set would invent a time the log never recorded.
    @Test func nearestRankUsesARecordedSample() {
        let rows = (1...10).map { value in
            download(totalMs: value, ttfbMs: value)
        }
        let summary = summarize(rows, size: .all)
        #expect(summary.longTerm.total == percentiles(5, 9, 10))
        #expect(summary.longTerm.ttfb == percentiles(5, 9, 10))
    }

    // One finished download is the whole distribution. Every
    // percentile has to show that one time.
    @Test func oneSampleUsesThatTimeForEveryPercentile() {
        let summary = summarize([download(totalMs: 80, ttfbMs: 30)])
        #expect(summary.longTerm.count == 1)
        #expect(summary.longTerm.total == percentiles(80, 80, 80))
        #expect(summary.longTerm.ttfb == percentiles(30, 30, 30))
    }

    @Test func emptyLogHasNoPercentiles() {
        let summary = summarize([])
        #expect(summary.sinceAppStart.count == 0)
        #expect(summary.sinceAppStart.total == nil)
        #expect(summary.sinceAppStart.ttfb == nil)
        #expect(summary.longTerm.count == 0)
        #expect(summary.longTerm.total == nil)
    }

    // 50 KB is the grid-thumbnail line. The boundary itself is big so
    // the two filters cover every download.
    @Test func sizeSplitPutsTheBoundaryWithBigObjects() {
        let small = download(totalMs: 40, objectBytes: 49_999)
        let boundary = download(
            totalMs: 400,
            objectBytes: LFSObjectSizeFilter.boundary
        )
        let rows = [small, boundary]

        let smallSummary = summarize(rows, size: .small)
        #expect(smallSummary.longTerm.count == 1)
        #expect(smallSummary.longTerm.total == percentiles(40, 40, 40))

        let bigSummary = summarize(rows, size: .large)
        #expect(bigSummary.longTerm.count == 1)
        #expect(bigSummary.longTerm.total == percentiles(400, 400, 400))

        #expect(summarize(rows, size: .all).longTerm.count == 2)
    }

    // Long term keeps earlier launches. Since app start must not,
    // or a cold launch looks as slow as the whole history.
    @Test func sinceAppStartDropsEarlierLaunches() {
        let earlier = download(totalMs: 900, recordedAtMs: startedAtMs - 1)
        let current = download(totalMs: 40, recordedAtMs: startedAtMs)
        let summary = summarize([earlier, current])
        #expect(summary.sinceAppStart.count == 1)
        #expect(summary.sinceAppStart.total == percentiles(40, 40, 40))
        #expect(summary.longTerm.count == 2)
        #expect(summary.longTerm.total == percentiles(40, 900, 900))
    }

    // Batch, upload, and failures are not object-load times. A
    // timeout in particular would become p99.
    @Test func onlySuccessfulObjectDownloadsCount() {
        let rows = [
            download(totalMs: 40),
            download(totalMs: 5, operation: "batch-download"),
            download(totalMs: 5, operation: "upload"),
            download(totalMs: 30_000, httpStatus: 500),
            download(totalMs: 30_000, urlErrorCode: 1),
        ]
        let summary = summarize(rows)
        #expect(summary.longTerm.count == 1)
        #expect(summary.longTerm.total == percentiles(40, 40, 40))
    }

    // A download with no TTFB still counts. That missing time must
    // not become a zero in the TTFB percentile.
    @Test func missingTTFBStaysOutOfThatPercentile() {
        let summary = summarize([
            download(totalMs: 80, ttfbMs: nil),
            download(totalMs: 100, ttfbMs: 20),
        ])
        #expect(summary.longTerm.count == 2)
        #expect(summary.longTerm.ttfb == percentiles(20, 20, 20))
        #expect(summary.longTerm.total == percentiles(80, 100, 100))
    }

    private func summarize(
        _ rows: [LFSRequestLogRow],
        size: LFSObjectSizeFilter = .all
    ) -> LFSTimingSummary {
        LFSTimingSummary.make(
            rows: rows,
            size: size,
            appStartedAtMs: startedAtMs
        )
    }

    private func percentiles(
        _ p50: Int,
        _ p90: Int,
        _ p99: Int
    ) -> LFSTimingSummary.Percentiles {
        LFSTimingSummary.Percentiles(p50: p50, p90: p90, p99: p99)
    }

    /// One finished call with the fields the summary reads. The other
    /// columns are unused, so they stay at a fixed placeholder.
    private func download(
        totalMs: Int,
        ttfbMs: Int? = 10,
        recordedAtMs: Int64 = 1_000,
        objectBytes: Int64 = 2_000,
        operation: String = "download",
        httpStatus: Int? = 200,
        urlErrorCode: Int? = nil
    ) -> LFSRequestLogRow {
        LFSRequestLogRow(
            id: 0,
            recordedAtMs: recordedAtMs,
            operation: operation,
            server: "https://library.example",
            connection: "wifi",
            isExpensive: false,
            isConstrained: false,
            priority: nil,
            objectBytes: objectBytes,
            transferredBytes: objectBytes,
            ttfbMs: ttfbMs,
            totalMs: totalMs,
            httpStatus: httpStatus,
            urlErrorCode: urlErrorCode,
            waitMs: nil,
            inflight: nil,
            reused: nil,
            networkProtocol: nil,
            oid: "abc"
        )
    }
}
