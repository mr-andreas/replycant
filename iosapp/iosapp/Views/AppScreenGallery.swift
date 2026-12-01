#if DEBUG
import LibGit2
import SwiftUI

// Groups gallery tiles so section previews stay cheap when the full
// board is too large for Canvas to instantiate at once.
enum GallerySection: String, CaseIterable, Identifiable {
    case onboarding
    case linking
    case devices
    case recoveryKeys
    case createRecoveryKey
    case recovery
    case appShell
    case timeline
    case settings
    case components

    var id: String { rawValue }

    // Supplies section titles so canvas previews and captions stay
    // aligned with the catalog grouping.
    var title: String {
        switch self {
        case .onboarding: return "Onboarding"
        case .linking: return "Link a new device"
        case .devices: return "Devices"
        case .recoveryKeys: return "Recovery keys"
        case .createRecoveryKey: return "Create recovery key"
        case .recovery: return "Recover access"
        case .appShell: return "App shell"
        case .timeline: return "Timeline"
        case .settings: return "Settings"
        case .components: return "Components"
        }
    }
}

// Holds a named screen tile without building its view until Canvas
// asks, so coverage tests can inspect the board without SwiftUI work.
struct GalleryScreen: Identifiable {
    let id: String
    let section: GallerySection
    let makeView: () -> AnyView
}

// Catalog of every previewable iOS screen so UI review can happen
// against the whole app at once instead of one file's previews.
enum AppScreenGallery {
    private static let sampleDevicePublicKeyQR =
        "{\"pubkey\":\"ssh-ed25519 AAAA...\",\"age_pubkey\":\"age1...\",\"name\":\"preview-iphone\",\"uuid\":\"abc123\",\"pairing_secret\":\"preview\"}"

    // Two fixed runs so the settings tile shows a finished upload and a
    // skip that names why, without reading this phone's stored history.
    private static let sampleBackgroundUploadStatus = BackgroundUploadStatus(
        isEnabled: true,
        isRegistered: true,
        lastScheduledAt: Date(timeIntervalSince1970: 1_800_000_000),
        lastScheduleError: nil,
        runs: [
            BackgroundUploadRun(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                stoppedAt: Date(timeIntervalSince1970: 1_800_000_180),
                uploadedCount: 12,
                uploadedBytes: 48 * 1024 * 1024,
                queueCount: 0,
                result: .completed
            ),
            BackgroundUploadRun(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                startedAt: Date(timeIntervalSince1970: 1_799_900_000),
                stoppedAt: Date(timeIntervalSince1970: 1_799_900_040),
                uploadedCount: 0,
                uploadedBytes: 0,
                queueCount: nil,
                result: .skipped,
                skipReason: .wiFiNotConnected
            )
        ]
    )

    // Two fixed warms so the Cache tile shows a finished charging
    // refresh and an open-app warm that did not finish, without
    // reading this phone's stored history.
    private static let sampleTopCacheRefreshes = [
        TopCacheRefresh(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            stoppedAt: Date(timeIntervalSince1970: 1_800_000_180),
            source: .charging,
            result: .completed
        ),
        TopCacheRefresh(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
            startedAt: Date(timeIntervalSince1970: 1_799_900_000),
            stoppedAt: nil,
            source: .open,
            result: .unfinished
        )
    ]

    // One earlier thumbnail, one from this launch, and one original.
    // The picker then has a different number in each size bucket.
    private static let timingPreviewRows: [LFSRequestLogRow] = [
        timingPreviewRow(
            recordedAtMs: 900,
            objectBytes: 2_000,
            ttfbMs: 20,
            totalMs: 40
        ),
        timingPreviewRow(
            recordedAtMs: 1_000,
            objectBytes: 2_000,
            ttfbMs: 30,
            totalMs: 80
        ),
        timingPreviewRow(
            recordedAtMs: 1_100,
            objectBytes: 2_000_000,
            ttfbMs: 100,
            totalMs: 400
        ),
    ]

    private static func timingPreviewRow(
        recordedAtMs: Int64,
        objectBytes: Int64,
        ttfbMs: Int,
        totalMs: Int
    ) -> LFSRequestLogRow {
        LFSRequestLogRow(
            id: recordedAtMs,
            recordedAtMs: recordedAtMs,
            operation: "download",
            server: "https://library.example",
            connection: "wifi",
            isExpensive: false,
            isConstrained: false,
            priority: nil,
            objectBytes: objectBytes,
            transferredBytes: objectBytes,
            ttfbMs: ttfbMs,
            totalMs: totalMs,
            httpStatus: 200,
            urlErrorCode: nil,
            waitMs: nil,
            inflight: nil,
            reused: nil,
            networkProtocol: nil,
            oid: "preview"
        )
    }

    // A running node with a direct path so the Connection tile shows
    // every row a joined device can see, without talking to a tailnet.
    private static let sampleConnectionReport = try! TailnetStatusReport.decode(
        Data(
            #"{"BackendState":"Running","TailscaleIPs":["100.64.0.2"],"Self":{"Relay":"hel"},"Peer":{"n":{"HostName":"gitd","Online":true,"CurAddr":"192.0.2.10:41641"}}}"#
                .utf8
        )
    )

    static let all: [GalleryScreen] =
        onboarding + linking + devices + recoveryKeys + createRecoveryKey
        + recovery + appShell + timeline + settings + components

    // Filters the catalog so a section preview only instantiates that
    // group's screens.
    static func screens(in section: GallerySection) -> [GalleryScreen] {
        all.filter { $0.section == section }
    }

    // Hosts the same board in the running app so Canvas-blank tiles
    // can be inspected without a preview time limit.
    static func shouldShowGallery(arguments: [String]) -> Bool {
        arguments.contains("--gallery")
    }

    // Tallest fixedLayout that still painted in Canvas. Boards at
    // 3000pt rendered as a blank frame with no timeout banner.
    static let workingCanvasHeight: CGFloat = 2200

    static let tileWidth: CGFloat = 402
    static let tileHeight: CGFloat = 874
    static let tileCaptionHeight: CGFloat = 20
    static let gridSpacing: CGFloat = 24
    static let boardPadding: CGFloat = 32

    // Sizes a section board to at most two rows so Canvas stays
    // under the height that silently blanks.
    static func canvasLayout(tileCount: Int) -> CanvasLayout {
        let count = max(tileCount, 1)
        let columns = count <= 4 ? count : Int(ceil(Double(count) / 2.0))
        let rows = Int(ceil(Double(count) / Double(columns)))
        let width = boardPadding * 2
            + CGFloat(columns) * tileWidth
            + CGFloat(max(columns - 1, 0)) * gridSpacing
        let rowHeight = tileCaptionHeight + tileHeight
        let height = boardPadding * 2
            + CGFloat(rows) * rowHeight
            + CGFloat(max(rows - 1, 0)) * gridSpacing
        return CanvasLayout(
            columns: columns,
            rows: rows,
            width: width,
            height: height
        )
    }

    // Wraps a preview view so the catalog can store it without
    // specializing the array element type.
    private static func tile<Content: View>(
        _ id: String,
        section: GallerySection,
        @ViewBuilder content: @escaping () -> Content
    ) -> GalleryScreen {
        GalleryScreen(id: id, section: section, makeView: { AnyView(content()) })
    }

    // Adds a navigation stack for screens that expect toolbar chrome
    // from their production parents.
    private static func stacked<Content: View>(
        _ id: String,
        section: GallerySection,
        @ViewBuilder content: @escaping () -> Content
    ) -> GalleryScreen {
        tile(id, section: section) {
            NavigationStack { content() }
        }
    }

    private static let onboarding: [GalleryScreen] = [
        tile("Onboarding / intro", section: .onboarding) {
            OnboardingView(onComplete: {})
        },
        tile("Onboarding / welcome", section: .onboarding) {
            OnboardingView(preview: .welcome)
        },
        tile("Onboarding / serverSetupGuide", section: .onboarding) {
            OnboardingView(preview: .serverSetupGuide)
        },
        tile("Onboarding / scanQR", section: .onboarding) {
            OnboardingView(preview: .scanQR)
        },
        tile("Onboarding / showPublicKey", section: .onboarding) {
            OnboardingView(
                preview: .showPublicKey,
                devicePublicKeyQR: sampleDevicePublicKeyQR,
                deviceName: "preview-iphone"
            )
        },
        tile("Onboarding / scanRecovery", section: .onboarding) {
            OnboardingView(preview: .scanRecovery)
        },
        tile("Onboarding / processing", section: .onboarding) {
            OnboardingView(
                preview: .processing,
                isProcessing: true,
                progressMessage: "Cloning repository...",
                progress: 42
            )
        },
        tile("Onboarding / error", section: .onboarding) {
            OnboardingView(
                preview: .error,
                errorMessage: "Server URL not configured"
            )
        }
    ]

    private static let linking: [GalleryScreen] = [
        stacked("Link a new device / scanPublicKey", section: .linking) {
            DeviceLinkingView(preview: .scanPublicKey)
        },
        stacked("Link a new device / processing", section: .linking) {
            DeviceLinkingView(
                preview: .processing,
                isProcessing: true,
                progressMessage: "Adding device key..."
            )
        },
        stacked("Link a new device / error", section: .linking) {
            DeviceLinkingView(
                preview: .error,
                errorMessage: "mTLS credentials not configured. Please complete initial setup first."
            )
        }
    ]

    // Shows a removable device, a removal in flight, and a failed
    // removal so the device list can be reviewed without a library.
    private static let devices: [GalleryScreen] = [
        stacked("Devices / listed", section: .devices) {
            AuthorizedDevicesView(previewState: .listed)
        },
        stacked("Devices / revoking", section: .devices) {
            AuthorizedDevicesView(previewState: .revoking)
        },
        stacked("Devices / revoke failed", section: .devices) {
            AuthorizedDevicesView(previewState: .revokeFailed)
        }
    ]

    private static let recoveryKeys: [GalleryScreen] = [
        stacked("Recovery keys / status", section: .recoveryKeys) {
            RecoveryKeyView(preview: .status)
        },
        stacked("Recovery keys / keys listed", section: .recoveryKeys) {
            RecoveryKeyView(previewState: .keysListed)
        },
        stacked("Recovery keys / deleting", section: .recoveryKeys) {
            RecoveryKeyView(previewState: .deleting)
        },
        stacked("Recovery keys / delete failed", section: .recoveryKeys) {
            RecoveryKeyView(previewState: .deleteFailed)
        }
    ]

    private static let createRecoveryKey: [GalleryScreen] = [
        stacked("Create recovery key / name", section: .createRecoveryKey) {
            RecoveryKeyView(preview: .name)
        },
        stacked("Create recovery key / password", section: .createRecoveryKey) {
            RecoveryKeyView(preview: .password)
        },
        stacked("Create recovery key / processing", section: .createRecoveryKey) {
            RecoveryKeyView(preview: .processing)
        },
        stacked("Create recovery key / created", section: .createRecoveryKey) {
            RecoveryKeyView(preview: .created)
        },
        stacked("Create recovery key / created after share", section: .createRecoveryKey) {
            RecoveryKeyView(preview: .created, hasShared: true)
        },
        stacked("Create recovery key / error", section: .createRecoveryKey) {
            RecoveryKeyView(preview: .error)
        }
    ]

    private static let recovery: [GalleryScreen] = [
        stacked("Recover access / bundle", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .bundle
            )
        },
        stacked("Recover access / password", section: .recovery) {
            RecoveryView(
                initialInput: "replycant://recover?v=1&d=abc",
                onCompleted: {},
                onCancel: {},
                previewStep: .password
            )
        },
        stacked("Recover access / processing", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .processing
            )
        },
        stacked("Recover access / blocked", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .blocked
            )
        },
        stacked("Recover access / keyRejected", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .keyRejected
            )
        },
        stacked("Recover access / done", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .done
            )
        },
        stacked("Recover access / done revoking", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .done,
                previewIsRevoking: true
            )
        },
        stacked("Recover access / error", section: .recovery) {
            RecoveryView(
                initialInput: nil,
                onCompleted: {},
                onCancel: {},
                previewStep: .error
            )
        }
    ]

    private static let appShell: [GalleryScreen] = [
        tile("App shell / tabs", section: .appShell) {
            ContentView(
                previewState: .init(
                    errorMessage: nil,
                    isRepoInitialized: true,
                    selectedTab: 0,
                    isResyncing: false,
                    resyncProgress: 0,
                    resyncProgressMessage: "Preparing resync..."
                )
            )
        },
        tile("App shell / resync", section: .appShell) {
            ContentView(
                previewState: .init(
                    errorMessage: nil,
                    isRepoInitialized: false,
                    selectedTab: 0,
                    isResyncing: true,
                    resyncProgress: 63,
                    resyncProgressMessage: "Building media index... (1260/2000)"
                )
            )
        }
    ]

    private static let timeline: [GalleryScreen] = [
        tile("Timeline / empty", section: .timeline) {
            TimelineView(previewState: .empty)
        },
        tile("Timeline / loading", section: .timeline) {
            TimelineView(previewState: .loading)
        },
        tile("Timeline / error", section: .timeline) {
            TimelineView(previewState: .error("LFS URL not configured"))
        },
        tile("Timeline / enable upload", section: .timeline) {
            TimelineView(previewState: .empty, previewShowsEnableBanner: true)
        },
        tile("Timeline / uploading", section: .timeline) {
            GalleryUploadDetailsPreview(
                state: .syncing(
                    current: 7,
                    total: 24,
                    currentFile: "IMG_2048.HEIC",
                    uploadSpeed: "6.2 MB/s",
                    fileSize: "12.4 MB"
                ),
                isSyncing: true
            )
        },
        tile("Timeline / upload waiting", section: .timeline) {
            GalleryUploadDetailsPreview(
                state: .failed(UploadPausedOnMobileDataError()),
                isSyncing: false
            )
        },
        tile("Timeline / upload failed", section: .timeline) {
            GalleryUploadDetailsPreview(
                state: .failed(
                    NSError(
                        domain: "Preview",
                        code: -1,
                        userInfo: [
                            NSLocalizedDescriptionKey: "Network timeout"
                        ]
                    )
                ),
                isSyncing: false
            )
        }
    ]

    private static let settings: [GalleryScreen] = [
        tile("Settings / list", section: .settings) {
            SettingsView(onWipeAndResync: {}, showRecoveryWarning: false)
        },
        tile("Settings / recovery warning", section: .settings) {
            SettingsView(onWipeAndResync: {}, showRecoveryWarning: true)
        },
        stacked("Settings / repository", section: .settings) {
            RepositorySettingsView(previewState: .sample)
        },
        stacked("Settings / sync", section: .settings) {
            SyncSettingsView()
        },
        stacked("Settings / upload", section: .settings) {
            BackgroundUploadSettingsView(previewStatus: Self.sampleBackgroundUploadStatus)
        },
        stacked("Settings / playback", section: .settings) {
            PlaybackSettingsView()
        },
        stacked("Settings / cache", section: .settings) {
            CacheSettingsView(
                previewStats: .sample,
                previewRefreshes: Self.sampleTopCacheRefreshes
            )
        },
        stacked("Settings / application log", section: .settings) {
            ApplicationLogView(previewText: ApplicationLogView.gallerySample)
        },
        stacked("Settings / timings", section: .settings) {
            LFSTimingsView(
                previewRows: Self.timingPreviewRows,
                previewStartedAtMs: 1_000
            )
        },
        stacked("Settings / connection", section: .settings) {
            ConnectionSettingsView(report: Self.sampleConnectionReport)
        }
    ]

    private static let components: [GalleryScreen] = [
        stacked("Components / scanner scanning", section: .components) {
            QRCodeScannerView(previewState: .scanning)
        },
        stacked("Components / scanner permission", section: .components) {
            QRCodeScannerView(previewState: .permissionDenied)
        },
        stacked("Components / scanner error", section: .components) {
            QRCodeScannerView(previewState: .scanError("Invalid QR code format"))
        },
        tile("Components / progress complete", section: .components) {
            PairingProgressView(
                isProcessing: false,
                message: "Setup complete!"
            )
        }
    ]
}

// Seeds the progress sheet with a parked manager so the gallery can show
// an in-flight, paused, or failed upload without Photos access.
private struct GalleryUploadDetailsPreview: View {
    let state: SyncState
    let isSyncing: Bool

    var body: some View {
        let manager = PhotoSyncManager()
        manager.syncState = state
        manager.isSyncing = isSyncing
        return UploadDetailsView(
            syncManager: manager,
            isOverdue: false,
            onRetry: {}
        )
    }
}

// Records the column count and canvas size for one gallery board so
// section previews can stay under the height Canvas will paint.
struct CanvasLayout: Equatable {
    let columns: Int
    let rows: Int
    let width: CGFloat
    let height: CGFloat
}

// Lays out labeled phone-sized tiles eagerly so Canvas cannot skip
// them the way LazyVGrid does when the preview viewport is empty.
struct AppScreenGalleryBoard: View {
    let screens: [GalleryScreen]
    var columns: Int = 10

    var body: some View {
        Grid(alignment: .top, horizontalSpacing: 24, verticalSpacing: 24) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow(alignment: .top) {
                    ForEach(row) { screen in
                        VStack(spacing: 6) {
                            Text(screen.id)
                                .font(.caption2)
                                .lineLimit(1)
                            screen.makeView()
                                .frame(width: 402, height: 874)
                                .clipShape(RoundedRectangle(cornerRadius: 24))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 24)
                                        .stroke(.quaternary)
                                )
                        }
                    }
                }
            }
        }
        .padding(32)
    }

    private var rows: [[GalleryScreen]] {
        stride(from: 0, to: screens.count, by: max(columns, 1)).map {
            Array(screens[$0 ..< min($0 + max(columns, 1), screens.count)])
        }
    }
}

#Preview("Onboarding", traits: .fixedLayout(width: 1744, height: 1876)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .onboarding),
        columns: 4
    )
}

#Preview("Link a new device", traits: .fixedLayout(width: 1744, height: 958)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .linking),
        columns: 4
    )
}

#Preview("Devices", traits: .fixedLayout(width: 1318, height: 958)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .devices),
        columns: 3
    )
}

#Preview("Recovery keys", traits: .fixedLayout(width: 1744, height: 958)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .recoveryKeys),
        columns: 4
    )
}

#Preview("Create recovery key", traits: .fixedLayout(width: 1318, height: 1876)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .createRecoveryKey),
        columns: 3
    )
}

#Preview("Recover access", traits: .fixedLayout(width: 2170, height: 1876)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .recovery),
        columns: 5
    )
}

#Preview("App shell", traits: .fixedLayout(width: 892, height: 958)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .appShell),
        columns: 2
    )
}

#Preview("Timeline", traits: .fixedLayout(width: 1744, height: 1876)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .timeline),
        columns: 4
    )
}

#Preview("Settings", traits: .fixedLayout(width: 1318, height: 1876)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .settings),
        columns: 3
    )
}

#Preview("Components", traits: .fixedLayout(width: 1744, height: 958)) {
    AppScreenGalleryBoard(
        screens: AppScreenGallery.screens(in: .components),
        columns: 4
    )
}
#endif
