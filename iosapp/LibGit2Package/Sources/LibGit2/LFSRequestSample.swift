import Foundation

/// One finished Git LFS HTTP call, before the app stamps the radio
/// and writes the row. Cancels are omitted so a scroll cannot fill
/// the capped table with aborts.
public struct LFSRequestSample: Sendable, Equatable {
    public var operation: String
    /// Scheme, host, and a non-default port. Averages group by this
    /// once a replica can serve the bytes.
    public var server: String
    public var oid: String
    public var objectBytes: Int64
    public var transferredBytes: Int64
    public var ttfbMs: Int?
    public var totalMs: Int
    public var httpStatus: Int?
    public var urlErrorCode: Int?
    public var waitMs: Int?
    public var inflight: Int?
    public var priority: Int?
    public var reusedConnection: Bool?
    public var networkProtocol: String?

    public init(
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
    ) {
        self.operation = operation
        self.server = server
        self.oid = oid
        self.objectBytes = objectBytes
        self.transferredBytes = transferredBytes
        self.ttfbMs = ttfbMs
        self.totalMs = totalMs
        self.httpStatus = httpStatus
        self.urlErrorCode = urlErrorCode
        self.waitMs = waitMs
        self.inflight = inflight
        self.priority = priority
        self.reusedConnection = reusedConnection
        self.networkProtocol = networkProtocol
    }

    /// Builds the row for a call that actually finished. A cancel is
    /// nil so the caller writes nothing: those are the transfers a
    /// fling would otherwise use to evict real timings.
    static func completed(
        operation: String,
        server: String,
        oid: String,
        objectBytes: Int64,
        transferredBytes: Int64,
        totalMs: Int,
        httpStatus: Int?,
        transportError: Error?,
        ttfbMs: Int?,
        networkProtocol: String?,
        reusedConnection: Bool?,
        queue: LFSDownloadQueueTrace?
    ) -> LFSRequestSample? {
        if let transportError, isCancelled(transportError) {
            return nil
        }
        return LFSRequestSample(
            operation: operation,
            server: server,
            oid: oid,
            objectBytes: objectBytes,
            transferredBytes: transferredBytes,
            ttfbMs: ttfbMs,
            totalMs: totalMs,
            httpStatus: httpStatus,
            urlErrorCode: transportError.flatMap(urlErrorCode),
            waitMs: queue?.waitMs,
            inflight: queue?.inflight,
            priority: queue?.priority,
            reusedConnection: reusedConnection,
            networkProtocol: networkProtocol
        )
    }

    /// Scheme and host of the call, plus a port only when it is not
    /// 80 or 443. Path, query, and userinfo stay off the row: a signed
    /// object URL must not be stored.
    static func serverOrigin(of url: URL) -> String {
        guard let host = url.host, !host.isEmpty else { return "unknown" }
        let scheme = (url.scheme ?? "https").lowercased()
        let displayHost = host.contains(":") ? "[\(host)]" : host
        if let port = url.port, !isDefaultPort(port, scheme: scheme) {
            return "\(scheme)://\(displayHost):\(port)"
        }
        return "\(scheme)://\(displayHost)"
    }

    /// 443 and 80 are already implied by the scheme, so they would
    /// split one server into two groups.
    private static func isDefaultPort(_ port: Int, scheme: String) -> Bool {
        (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
    }

    /// A dropped cell load is a cancel, whether Swift or URLSession
    /// reports it. Other URL errors stay so timeouts remain in the table.
    private static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain
            && nsError.code == NSURLErrorCancelled
    }

    /// Keeps the URL error code and drops other errors. The banner
    /// rewrites some of those into a sentence that is not a stable key.
    private static func urlErrorCode(_ error: Error) -> Int? {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return nil }
        return nsError.code
    }
}

/// The app installs one sink so LibGit2 can report a finished call
/// without taking a database dependency.
public enum LFSRequestRecording {
    private static let lock = NSLock()
    private static var handler: (@Sendable (LFSRequestSample) -> Void)?

    /// Swaps the sink and returns the previous one so a test can
    /// restore it. Downloads record from many tasks while launch sets
    /// this once.
    @discardableResult
    public static func setHandler(
        _ handler: (@Sendable (LFSRequestSample) -> Void)?
    ) -> (@Sendable (LFSRequestSample) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        let previous = self.handler
        self.handler = handler
        return previous
    }

    /// Hands the sample to the sink if one is installed. Copies the
    /// closure under the lock so a test cannot release it mid-call.
    static func record(_ sample: LFSRequestSample) {
        lock.lock()
        let handler = handler
        lock.unlock()
        handler?(sample)
    }
}
