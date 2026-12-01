import SwiftUI

// Shows p50, p90, and p99 for finished object downloads so this
// launch can be compared with the retained log without a SQL query.
struct LFSTimingsView: View {
    private let previewRows: [LFSRequestLogRow]?
    private let previewStartedAtMs: Int64?
    @State private var rows: [LFSRequestLogRow] = []
    @State private var size: LFSObjectSizeFilter = .all

    // Preview rows stand in for the log so the screen catalog does
    // not open the phone's database.
    init(
        previewRows: [LFSRequestLogRow]? = nil,
        previewStartedAtMs: Int64? = nil
    ) {
        self.previewRows = previewRows
        self.previewStartedAtMs = previewStartedAtMs
    }

    var body: some View {
        Form {
            Section {
                Picker("Objects", selection: $size) {
                    Text("All objects").tag(LFSObjectSizeFilter.all)
                    Text("Small objects").tag(LFSObjectSizeFilter.small)
                    Text("Big objects").tag(LFSObjectSizeFilter.large)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Small is under 50 KB. Big is 50 KB or more.")
            }

            intervalSection("Since app start", summary.sinceAppStart)
            intervalSection("Long term", summary.longTerm)
        }
        .navigationTitle("Timings")
        .task {
            await load()
        }
    }

    /// Recomputes from the rows already loaded. Changing the size
    /// picker does not read sqlite again.
    private var summary: LFSTimingSummary {
        LFSTimingSummary.make(
            rows: previewRows ?? rows,
            size: size,
            appStartedAtMs: previewStartedAtMs ?? LFSRequestLog.appStartedAtMs
        )
    }

    /// Reads the log when the page opens. A preview already has its
    /// rows, and a failed read shows an empty page rather than an error.
    private func load() async {
        guard previewRows == nil else { return }
        rows = (try? LFSRequestLog.shared.rows()) ?? []
    }

    /// One window. An empty window says so, because a dash would look
    /// like a download that was timed at nothing.
    @ViewBuilder
    private func intervalSection(
        _ title: String,
        _ interval: LFSTimingSummary.Interval
    ) -> some View {
        Section {
            if interval.count == 0 {
                Text("No downloads")
                    .foregroundStyle(.secondary)
            } else {
                percentileRow("TTFB", interval.ttfb)
                percentileRow("Total", interval.total)
            }
        } header: {
            Text(title)
        } footer: {
            if interval.count > 0 {
                Text(downloadCount(interval.count))
            }
        }
    }

    private func percentileRow(
        _ title: String,
        _ percentiles: LFSTimingSummary.Percentiles?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            HStack {
                metric("p50", percentiles?.p50)
                metric("p90", percentiles?.p90)
                metric("p99", percentiles?.p99)
            }
        }
        .padding(.vertical, 4)
    }

    /// The name and the time are one element so VoiceOver does not
    /// read "p50" as a separate control.
    private func metric(_ name: String, _ value: Int?) -> some View {
        VStack(spacing: 2) {
            Text(value.map { "\($0) ms" } ?? "—")
            Text(name)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func downloadCount(_ count: Int) -> String {
        count == 1 ? "1 download" : "\(count) downloads"
    }
}
