import Foundation
import Testing
@testable import LibGit2
@testable import iosapp

// The table is what a later average reads, so these tests pin the
// fields that have to survive a round trip and the cap that keeps the
// file from growing. The GitLFS cases pin that each HTTP call, and
// only a call that finished, reaches that table's input.
@Suite("LFS Request Log Tests", .serialized)
struct LFSRequestLogTests {
    // A later AVG has to see the radio, the size, and both times, not a
    // summary computed on the way in.
    @Test func roundTripKeepsTheFieldsAnAverageNeeds() throws {
        let directory = try makeDirectory()
        let store = LFSRequestLogStore(directory: directory, maxRows: 10)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }

        let oid = String(repeating: "ab", count: 32)
        store.record(
            sample(
                operation: "download",
                server: "https://library.example:8443",
                oid: oid,
                objectBytes: 2048,
                transferredBytes: 2048,
                ttfbMs: 40,
                totalMs: 120,
                httpStatus: 200,
                urlErrorCode: nil,
                waitMs: 5,
                inflight: 2,
                priority: 3,
                reusedConnection: true,
                networkProtocol: "h2"
            ),
            snapshot: NetworkPathSnapshot(
                isSatisfied: true,
                usesCellular: false,
                usesWifi: true,
                usesWired: false,
                isExpensive: true,
                isConstrained: false
            ),
            recordedAtMs: 1_700_000_000_000
        )

        let row = try #require(store.rows().first)
        #expect(row.recordedAtMs == 1_700_000_000_000)
        #expect(row.operation == "download")
        #expect(row.server == "https://library.example:8443")
        #expect(row.connection == "wifi")
        #expect(row.isExpensive)
        #expect(!row.isConstrained)
        #expect(row.priority == 3)
        #expect(row.objectBytes == 2048)
        #expect(row.transferredBytes == 2048)
        #expect(row.ttfbMs == 40)
        #expect(row.totalMs == 120)
        #expect(row.httpStatus == 200)
        #expect(row.urlErrorCode == nil)
        #expect(row.waitMs == 5)
        #expect(row.inflight == 2)
        #expect(row.reused == true)
        #expect(row.networkProtocol == "h2")
        #expect(row.oid == oid)
    }

    // A timeout has no TTFB. The row still has to be there so it can
    // be filtered out of an average instead of disappearing.
    @Test func failureRowKeepsNullTTFBAndURLError() throws {
        let directory = try makeDirectory()
        let store = LFSRequestLogStore(directory: directory, maxRows: 10)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }

        store.record(
            sample(
                operation: "download",
                server: "https://library.example",
                oid: "timeout",
                objectBytes: 100,
                transferredBytes: 0,
                ttfbMs: nil,
                totalMs: 30_000,
                httpStatus: nil,
                urlErrorCode: URLError.timedOut.rawValue,
                waitMs: nil,
                inflight: nil,
                priority: nil,
                reusedConnection: nil,
                networkProtocol: nil
            ),
            snapshot: NetworkPathSnapshot(
                isSatisfied: true,
                usesCellular: true,
                usesWifi: false,
                usesWired: false,
                isExpensive: true,
                isConstrained: true
            ),
            recordedAtMs: 50
        )

        let row = try #require(store.rows().first)
        #expect(row.connection == "cellular")
        #expect(row.isExpensive)
        #expect(row.isConstrained)
        #expect(row.ttfbMs == nil)
        #expect(row.httpStatus == nil)
        #expect(row.urlErrorCode == URLError.timedOut.rawValue)
        #expect(row.transferredBytes == 0)
        #expect(row.waitMs == nil)
        #expect(row.priority == nil)
        #expect(row.networkProtocol == nil)
    }

    // The file stays bounded. The oldest calls are the ones that go,
    // because a recent session is what you debug.
    @Test func capKeepsTheNewestRows() throws {
        let directory = try makeDirectory()
        let store = LFSRequestLogStore(directory: directory, maxRows: 3)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }

        for index in 1...5 {
            store.record(
                sample(
                    operation: "download",
                    server: "https://library.example",
                    oid: "row-\(index)",
                    objectBytes: Int64(index),
                    transferredBytes: Int64(index),
                    ttfbMs: index,
                    totalMs: index,
                    httpStatus: 200,
                    urlErrorCode: nil,
                    waitMs: nil,
                    inflight: nil,
                    priority: nil,
                    reusedConnection: nil,
                    networkProtocol: nil
                ),
                snapshot: .unknown,
                recordedAtMs: Int64(index)
            )
        }

        let oids = try store.rows().map(\.oid)
        #expect(oids == ["row-3", "row-4", "row-5"])
    }

    // A fling cancels thumbnail loads. Those must not become rows.
    @Test func cancelledTransferIsNotASample() {
        let sample = LFSRequestSample.completed(
            operation: "download",
            server: "https://library.example",
            oid: "abc",
            objectBytes: 10,
            transferredBytes: 0,
            totalMs: 5,
            httpStatus: nil,
            transportError: URLError(.cancelled),
            ttfbMs: nil,
            networkProtocol: nil,
            reusedConnection: nil,
            queue: nil
        )
        #expect(sample == nil)
    }

    // A timeout is a real attempt. Its URL code and the queue it waited
    // in have to be on the sample so it can be filtered, not dropped.
    @Test func timeoutKeepsTheURLErrorCodeAndQueueFacts() throws {
        let sample = try #require(LFSRequestSample.completed(
            operation: "download",
            server: "https://library.example",
            oid: "abc",
            objectBytes: 10,
            transferredBytes: 0,
            totalMs: 30_000,
            httpStatus: nil,
            transportError: URLError(.timedOut),
            ttfbMs: nil,
            networkProtocol: nil,
            reusedConnection: nil,
            queue: LFSDownloadQueueTrace(waitMs: 4, inflight: 2, priority: 5)
        ))
        #expect(sample.urlErrorCode == URLError.timedOut.rawValue)
        #expect(sample.ttfbMs == nil)
        #expect(sample.waitMs == 4)
        #expect(sample.inflight == 2)
        #expect(sample.priority == 5)
    }

    // One object fetch is two HTTP calls. Both have to be recorded or
    // the batch handshake is invisible in the averages.
    @Test func downloadRecordsBatchAndObject() async throws {
        let oid = String(repeating: "cd", count: 32)
        let payload = Data("logged-object".utf8)
        let samples = try await captureSamples(oid: oid) {
            RecordingLFSURLProtocol.dataByOID = [oid: payload]
            RecordingLFSURLProtocol.downloadStatus = 200
            let client = makeClient()
            let data = try await client.downloadData(
                oid: oid,
                size: Int64(payload.count)
            )
            #expect(data == payload)
        }

        #expect(samples.map(\.operation) == ["batch-download", "download"])
        #expect(samples.allSatisfy { $0.server == "https://lfs-log.test" })
        let download = try #require(samples.last)
        #expect(download.oid == oid)
        #expect(download.objectBytes == Int64(payload.count))
        #expect(download.transferredBytes == Int64(payload.count))
        #expect(download.httpStatus == 200)
        #expect(download.urlErrorCode == nil)
        let batch = try #require(samples.first)
        #expect(batch.objectBytes == Int64(payload.count))
        #expect(batch.httpStatus == 200)
    }

    // An HTTP error is still a finished call. The status is what an
    // average uses to leave it out.
    @Test func failedObjectRecordsHTTPStatus() async throws {
        let oid = String(repeating: "ef", count: 32)
        let samples = try await captureSamples(oid: oid) {
            RecordingLFSURLProtocol.dataByOID = [:]
            RecordingLFSURLProtocol.downloadStatus = 500
            let client = makeClient()
            do {
                _ = try await client.downloadData(oid: oid, size: 80)
                Issue.record("Expected the object GET to fail")
            } catch {
                // The status on the row is the assertion.
            }
        }

        #expect(samples.map(\.operation) == ["batch-download", "download"])
        let download = try #require(samples.last)
        #expect(download.httpStatus == 500)
        #expect(download.objectBytes == 80)
        #expect(download.urlErrorCode == nil)
    }

    // Wait and priority live on the scheduler task-local. Both HTTP
    // calls of a queued download have to carry them or an average
    // cannot tell a queue from the network.
    @Test func queuedDownloadCopiesSchedulerFacts() async throws {
        let oid = String(repeating: "12", count: 32)
        let payload = Data("queued-object".utf8)
        let samples = try await captureSamples(oid: oid) {
            RecordingLFSURLProtocol.dataByOID = [oid: payload]
            RecordingLFSURLProtocol.downloadStatus = 200
            let client = makeClient()
            try await LFSDownloadLog.$queue.withValue(
                LFSDownloadQueueTrace(waitMs: 15, inflight: 4, priority: 5)
            ) {
                _ = try await client.downloadData(
                    oid: oid,
                    size: Int64(payload.count)
                )
            }
        }

        #expect(samples.count == 2)
        for sample in samples {
            #expect(sample.waitMs == 15)
            #expect(sample.inflight == 4)
            #expect(sample.priority == 5)
        }
    }

    // Averages group by origin. A non-default port stays, and a signed
    // object URL must not: path, query, and userinfo are not the server.
    @Test func serverOriginKeepsHostAndNonDefaultPort() {
        let signed = URL(string: """
            https://user:secret@replica.example:8443\
            /lfs/objects/abc?X-Amz-Signature=deadbeef
            """)!
        #expect(LFSRequestSample.serverOrigin(of: signed) == "https://replica.example:8443")
        let plain = URL(string: "https://lfs-log.test/lfs/download/abc")!
        #expect(LFSRequestSample.serverOrigin(of: plain) == "https://lfs-log.test")
        let defaultPort = URL(string: "https://library.example:443/lfs")!
        #expect(LFSRequestSample.serverOrigin(of: defaultPort) == "https://library.example")
    }

    /// One sample with the fields a round trip has to preserve.
    private func sample(
        operation: String,
        server: String,
        oid: String,
        objectBytes: Int64,
        transferredBytes: Int64,
        ttfbMs: Int?,
        totalMs: Int,
        httpStatus: Int?,
        urlErrorCode: Int?,
        waitMs: Int?,
        inflight: Int?,
        priority: Int?,
        reusedConnection: Bool?,
        networkProtocol: String?
    ) -> LFSRequestSample {
        LFSRequestSample(
            operation: operation,
            server: server,
            oid: oid,
            objectBytes: objectBytes,
            transferredBytes: transferredBytes,
            ttfbMs: ttfbMs,
            totalMs: totalMs,
            httpStatus: httpStatus,
            urlErrorCode: urlErrorCode,
            waitMs: waitMs,
            inflight: inflight,
            priority: priority,
            reusedConnection: reusedConnection,
            networkProtocol: networkProtocol
        )
    }

    /// A throwaway directory so the test file is not the app's log.
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "lfs-request-log-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A client whose session only talks to this suite's protocol.
    private func makeClient() -> GitLFS {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingLFSURLProtocol.self]
        return GitLFS(
            serverURL: "https://lfs-log.test/lfs",
            sessionConfiguration: config,
            router: .passthroughForTests()
        )
    }

    /// Installs a sink for one download and restores the previous one,
    /// so a parallel suite is not left writing into this test.
    private func captureSamples(
        oid: String,
        _ body: () async throws -> Void
    ) async throws -> [LFSRequestSample] {
        let box = LFSSampleBox()
        let previous = LFSRequestRecording.setHandler { sample in
            box.append(sample)
        }
        defer {
            RecordingLFSURLProtocol.dataByOID = [:]
            RecordingLFSURLProtocol.downloadStatus = 200
            LFSRequestRecording.setHandler(previous)
        }
        try await body()
        return box.matching(oid: oid)
    }
}

/// Collects samples from the process-wide sink. Downloads record off
/// the test thread, so the list is locked.
private final class LFSSampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [LFSRequestSample] = []

    /// Stores one sample from whichever queue GitLFS recorded it on.
    func append(_ sample: LFSRequestSample) {
        lock.lock()
        samples.append(sample)
        lock.unlock()
    }

    /// The calls for one object, so a parallel suite's rows are ignored.
    func matching(oid: String) -> [LFSRequestSample] {
        lock.lock()
        defer { lock.unlock() }
        return samples.filter { $0.oid == oid }
    }
}

// Serves one batch response and one object GET so a test can see both
// HTTP calls without sharing the other suite's in-memory map.
private final class RecordingLFSURLProtocol: URLProtocol {
    static var dataByOID: [String: Data] = [:]
    static var downloadStatus = 200

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "lfs-log.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            send(status: 400, body: Data())
            return
        }

        if url.path.hasSuffix("/objects/batch"), request.httpMethod == "POST" {
            handleBatch()
            return
        }

        if url.path.hasPrefix("/lfs/download/") {
            let oid = String(url.path.dropFirst("/lfs/download/".count))
            let body = Self.dataByOID[oid] ?? Data()
            send(status: Self.downloadStatus, body: body)
            return
        }

        send(status: 404, body: Data())
    }

    override func stopLoading() {}

    private func handleBatch() {
        guard
            let body = request.httpBody ?? readBody(from: request.httpBodyStream),
            let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let objects = payload["objects"] as? [[String: Any]],
            let object = objects.first,
            let oid = object["oid"] as? String,
            let size = object["size"] as? NSNumber
        else {
            send(status: 400, body: Data())
            return
        }

        let response: [String: Any] = [
            "objects": [[
                "oid": oid,
                "size": size.int64Value,
                "actions": [
                    "download": [
                        "href": "https://lfs-log.test/lfs/download/\(oid)",
                        "header": [:]
                    ]
                ]
            ]]
        ]
        let data = (try? JSONSerialization.data(withJSONObject: response)) ?? Data()
        send(status: 200, body: data, contentType: "application/vnd.git-lfs+json")
    }

    private func readBody(from stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data.isEmpty ? nil : data
    }

    private func send(
        status: Int,
        body: Data,
        contentType: String = "application/octet-stream"
    ) {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
