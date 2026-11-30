import SwiftUI
import SparseGrid
import LibGit2
import GitDB
import AVKit
import UIKit
import Combine
import UniformTypeIdentifiers

private struct SelectedTimelineItem: Identifiable {
    let id: String
}


// Renders the photo timeline grid while requesting sparse pages as cells come into view.
struct TimelineView: View {
    // Defines deterministic preview modes so canvas rendering never depends on repository setup.
    enum PreviewState {
        case loading
        case error(String)
        case empty
    }

    @StateObject private var timelineManager: TimelineManager
    @ObservedObject private var uploadController = UploadController.shared
    @ObservedObject private var syncManager = PhotoSyncManager.shared
    @ObservedObject private var uploadBacklog = UploadBacklogTracker.shared
    @State private var showUploadDetails = false
    private let previewState: PreviewState?
    private let previewShowsEnableBanner: Bool

    // Allows previews to render TimelineView states without repository and LFS dependencies.
    // previewShowsEnableBanner forces the offer over an empty preview, which
    // is the only way the gallery can show it without a loaded library.
    init(previewState: PreviewState? = nil, previewShowsEnableBanner: Bool = false) {
        self.previewState = previewState
        self.previewShowsEnableBanner = previewShowsEnableBanner
        _timelineManager = StateObject(wrappedValue: TimelineManager())
    }

    // Canvas skips app launch setup, so a real load would reach an
    // uninitialized libgit2 and take the whole preview down with it.
    static func shouldLoadTimeline(
        previewState: PreviewState?,
        isRunningForPreviews: Bool
    ) -> Bool {
        previewState == nil && !isRunningForPreviews
    }

    var body: some View {
        // NavigationStack keeps timeline content in the primary column on iPad;
        // NavigationView would park it in a collapsed sidebar with an empty detail pane.
        NavigationStack {
            TimelineGridScreen(
                timelineManager: timelineManager,
                previewState: previewState,
                emptyTitle: "No photos uploaded yet",
                emptyMessage: "Upload some photos to see them in your timeline",
                emptyAction: emptyUploadAction,
                onInitialLoad: {
                    Task { await uploadController.launchDidFinish() }
                }
            )
            .navigationTitle("Timeline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if UploadDetailsCopy.activityIndicator(for: syncManager.syncState) != .hidden {
                    ToolbarItem(placement: .topBarLeading) {
                        UploadProgressButton(state: syncManager.syncState) {
                            showUploadDetails = true
                        }
                    }
                }
            }
            .sheet(isPresented: $showUploadDetails) {
                UploadDetailsView(
                    syncManager: syncManager,
                    isOverdue: uploadBacklog.isOverdue,
                    onRetry: {
                        Task { await uploadController.startIfReady() }
                    }
                )
            }
        }
        .overlay(alignment: .top) {
            if showsEnableBanner {
                UploadEnableBanner(
                    onEnable: { Task { await uploadController.enable() } },
                    onDismiss: { uploadController.dismissPrompt() }
                )
                .padding(.top, 44)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut, value: showsEnableBanner)
    }

    // The banner is for a timeline that already has photos. The empty
    // screen keeps its button even after the banner was dismissed.
    private var showsEnableBanner: Bool {
        if previewShowsEnableBanner { return true }
        guard previewState == nil else { return false }
        return UploadController.showsEnableBanner(
            isEnabled: uploadController.isEnabled,
            isDismissed: uploadController.isPromptDismissed,
            isTimelineEmpty: timelineManager.isLoading || timelineManager.totalCount == 0
        )
    }

    // Shown whenever upload is off, including after the banner was
    // dismissed. The banner preview hides it so that tile is only the bar.
    private var emptyUploadAction: TimelineEmptyAction? {
        let show: Bool
        switch previewState {
        case .empty:
            show = !previewShowsEnableBanner
        case nil:
            show = !uploadController.isEnabled
        default:
            show = false
        }
        guard show else { return nil }
        return TimelineEmptyAction(
            title: "Enable upload",
            accessibilityIdentifier: "enableUploadButton",
            perform: { Task { await uploadController.enable() } }
        )
    }
}

// The empty timeline's upload button. Places passes none, because that
// grid is a filter over photos that are already in the library.
struct TimelineEmptyAction {
    var title: String
    var accessibilityIdentifier: String
    var perform: () -> Void
}

// The timeline grid, including its viewer and month sidebar, so a place
// can show the same browsing flow for one cluster's photos.
struct TimelineGridScreen: View {
    @ObservedObject var timelineManager: TimelineManager
    var previewState: TimelineView.PreviewState? = nil
    var emptyTitle: String
    var emptyMessage: String
    var emptyAction: TimelineEmptyAction? = nil
    var onInitialLoad: (() -> Void)? = nil
    @State private var selectedItem: SelectedTimelineItem?
    @State private var showMonthSidebar = false

    var body: some View {
        VStack {
            if timelineManager.isLoading {
                loadingView
            } else if let error = timelineManager.errorMessage {
                errorView(error)
            } else if timelineManager.totalCount == 0 {
                emptyView
            } else {
                timelineList
            }
        }
        .fullScreenCover(item: $selectedItem) { selected in
            FullScreenMediaView(initialItemId: selected.id, timelineManager: timelineManager)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showMonthSidebar.toggle()
                } label: {
                    Image(systemName: showMonthSidebar ? "calendar.badge.minus" : "calendar")
                }
                .accessibilityIdentifier("toggleTimelineMonthSidebarButton")
                .accessibilityLabel(showMonthSidebar ? "Hide timeline month sidebar" : "Show timeline month sidebar")
            }
        }
        .onAppear {
            guard let previewState else { return }
            switch previewState {
            case .loading:
                timelineManager.errorMessage = nil
                timelineManager.isLoading = true
            case .error(let message):
                timelineManager.isLoading = false
                timelineManager.errorMessage = message
            case .empty:
                timelineManager.isLoading = false
                timelineManager.errorMessage = nil
            }
        }
        .refreshable {
            guard TimelineView.shouldLoadTimeline(
                previewState: previewState,
                isRunningForPreviews: ContentView.isRunningForPreviews(
                    environment: ProcessInfo.processInfo.environment
                )
            ) else { return }
            TimelineRenderMilestoneTracker.shared.resetForNewTimelineLoad()
            await timelineManager.loadTimeline(force: true)
        }
        .task {
            guard TimelineView.shouldLoadTimeline(
                previewState: previewState,
                isRunningForPreviews: ContentView.isRunningForPreviews(
                    environment: ProcessInfo.processInfo.environment
                )
            ) else { return }
            TimelineRenderMilestoneTracker.shared.resetForNewTimelineLoad()
            await timelineManager.loadTimeline()
            guard !Task.isCancelled else { return }
            await notifyInitialLoadWhenPhotosAreReady()
            guard !Task.isCancelled else { return }
            // Eviction and the Settings counts need the size index.
            // The walk starts only after the visible photos have
            // resolved, so it does not compete with those reads.
            await ImageDiskCacheManager.shared.ensureIndex()
        }
    }

    // Foreground upload scans the whole photo library, and the cache
    // size index lists every cached file. On a timeline that has
    // photos, both wait until the visible cells have resolved so they
    // do not compete with the first thumbnails. Empty and failed loads
    // have nothing to paint, and a short timeout covers a cell that
    // never resolves. The upload callback is optional so a place grid
    // still waits before the cache walk.
    private func notifyInitialLoadWhenPhotosAreReady() async {
        let tracker = TimelineRenderMilestoneTracker.shared
        if UploadLaunchGate.shouldStart(
            metadataReady: true,
            timelineHasItems: timelineManager.totalCount > 0,
            loadFailed: timelineManager.errorMessage != nil,
            viewportResolved: tracker.isViewportHydrated,
            timedOut: false
        ) {
            onInitialLoad?()
            return
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                await TimelineRenderMilestoneTracker.shared.waitUntilViewportHydrated()
            }
            group.addTask {
                try? await Task.sleep(for: UploadLaunchGate.fallbackDelay)
            }
            _ = await group.next()
            group.cancelAll()
        }
        guard !Task.isCancelled else { return }
        onInitialLoad?()
    }

    private var loadingView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.5)

            Text("Loading timeline...")
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            AppSignposts.event("TimelineLoadingVisible")
        }
    }

    private func errorView(_ error: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 50))
                .foregroundColor(.red)

            Text("Failed to load timeline")
                .font(.headline)

            Text(error)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button("Retry") {
                Task {
                    await timelineManager.loadTimeline()
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyView: some View {
        VStack(spacing: 20) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 60))
                .foregroundColor(.secondary)

            Text(emptyTitle)
                .font(.headline)
                .foregroundColor(.secondary)

            Text(emptyMessage)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            if let emptyAction {
                Button(emptyAction.title, action: emptyAction.perform)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(emptyAction.accessibilityIdentifier)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Presents a sparse UICollectionView-backed grid so 80k timeline items remain randomly seekable.
    private var timelineList: some View {
        HStack(spacing: 0) {
            SparseIndexGrid(
                model: timelineManager,
                cellClass: TimelineCollectionCell.self,
                configure: { cell, index, itemId in
                    guard let cell = cell as? TimelineCollectionCell else { return }
                    if let itemId, let item = timelineManager.item(at: index), item.id == itemId {
                        cell.configure(item: item, timelineManager: timelineManager)
                    } else {
                        cell.configurePlaceholder()
                    }
                },
                onWillDisplay: { _, itemId in
                    if let itemId {
                        TimelineRenderMilestoneTracker.shared.trackVisibleItem(itemId)
                    }
                },
                onDidEndDisplaying: { _, itemId in
                    if let itemId {
                        TimelineRenderMilestoneTracker.shared.untrackVisibleItem(itemId)
                    }
                },
                onSelect: { itemId in
                    selectedItem = SelectedTimelineItem(id: itemId)
                },
                onCreated: {
                    AppSignposts.event("TimelineCollectionViewCreated")
                },
                onEvent: { milestone in
                    switch milestone {
                    case .restoredScroll:
                        AppSignposts.event("TimelineGridRestoredScroll")
                    case .firstLayout:
                        AppSignposts.event("TimelineGridFirstLayout")
                    }
                }
            )
            .ignoresSafeArea()
            .accessibilityIdentifier("timelineGrid")

            if showMonthSidebar && !timelineManager.monthIndex.isEmpty {
                TimelineMonthSidebar(timelineManager: timelineManager)
            }
        }
    }
}


// Tracks one-shot first-render milestones so startup profiling can
// separate metadata-ready from pixel-ready states. Upload waits on
// viewport hydration so a library scan does not run beside the first
// thumbnails.
@MainActor
final class TimelineRenderMilestoneTracker {
    static let shared = TimelineRenderMilestoneTracker()

    private var hasEmittedFirstVisibleThumbnail = false
    private var hasEmittedViewportHydrated = false
    private var visiblePendingItemIds: Set<String> = []
    private var hydrationWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    // Tests wait on their own tracker so one case cannot resume another.
    init() {}

    // True once every item that was visible for this load has resolved.
    var isViewportHydrated: Bool { hasEmittedViewportHydrated }

    // Resets one-shot viewport milestones at the start of a fresh timeline load.
    func resetForNewTimelineLoad() {
        hasEmittedViewportHydrated = false
        visiblePendingItemIds.removeAll()
    }

    // Records one item as visible so viewport hydration can complete only after each visible cell resolves.
    func trackVisibleItem(_ itemId: String) {
        visiblePendingItemIds.insert(itemId)
    }

    // Stops tracking one item when it is no longer visible.
    func untrackVisibleItem(_ itemId: String) {
        visiblePendingItemIds.remove(itemId)
    }

    // Marks one visible item as resolved and emits first-thumbnail/viewport-hydrated milestones when reached.
    func markVisibleItemResolved(itemId: String, didRenderImage: Bool) {
        if didRenderImage && !hasEmittedFirstVisibleThumbnail {
            hasEmittedFirstVisibleThumbnail = true
            AppSignposts.event("TimelineFirstVisibleThumbnailRendered")
        }
        guard visiblePendingItemIds.contains(itemId) else { return }
        visiblePendingItemIds.remove(itemId)
        guard !hasEmittedViewportHydrated, visiblePendingItemIds.isEmpty else { return }
        hasEmittedViewportHydrated = true
        AppSignposts.event("TimelineVisibleViewportHydrated")
        resumeHydrationWaiters()
    }

    // Suspends until the visible cells have resolved. Launch uses this so
    // photo upload does not start while those cells are still loading.
    // Cancellation resumes the wait; a leaked continuation would pin the
    // launch task for the rest of the session.
    func waitUntilViewportHydrated() async {
        if hasEmittedViewportHydrated || Task.isCancelled { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                hydrationWaiters[id] = continuation
                if hasEmittedViewportHydrated || Task.isCancelled {
                    resumeHydrationWaiter(id)
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.resumeHydrationWaiter(id)
            }
        }
    }

    // Resumes one waiter at most once. Hydration and cancellation can both
    // observe the same id.
    private func resumeHydrationWaiter(_ id: UUID) {
        hydrationWaiters.removeValue(forKey: id)?.resume()
    }

    // Releases every launch wait now that the visible cells have resolved.
    private func resumeHydrationWaiters() {
        let waiters = hydrationWaiters
        hydrationWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume()
        }
    }
}

final class TimelineCollectionCell: UICollectionViewCell {
    static let reuseIdentifier = "TimelineCollectionCell"

    private let imageView = UIImageView()
    private let placeholderIcon = UIImageView(image: UIImage(systemName: "photo"))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let durationLabel = UILabel()
    private var imageCancellable: AnyCancellable?
    private var imageLoader: ImageLoader?
    private var configuredItemId: String?
    fileprivate var currentItemId: String? { configuredItemId }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = [.button]
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = [.button]
        contentView.addSubview(imageView)

        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
        placeholderIcon.tintColor = .secondaryLabel
        contentView.addSubview(placeholderIcon)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        contentView.addSubview(spinner)

        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        durationLabel.layer.cornerRadius = 3
        durationLabel.layer.masksToBounds = true
        durationLabel.textAlignment = .center
        durationLabel.isHidden = true
        contentView.addSubview(durationLabel)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            placeholderIcon.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            durationLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            durationLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            durationLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageCancellable?.cancel()
        imageCancellable = nil
        imageLoader?.cancelLoading()
        imageLoader = nil
        configuredItemId = nil
        imageView.image = nil
        contentView.backgroundColor = UIColor.systemGray6
        placeholderIcon.isHidden = false
        spinner.stopAnimating()
        durationLabel.isHidden = true
        durationLabel.text = nil
        accessibilityIdentifier = nil
        accessibilityLabel = nil
        imageView.accessibilityIdentifier = nil
        imageView.accessibilityLabel = nil
    }

    func configurePlaceholder() {
        imageCancellable?.cancel()
        imageLoader?.cancelLoading()
        imageLoader = nil
        configuredItemId = nil
        imageView.image = nil
        contentView.backgroundColor = UIColor.systemGray6
        placeholderIcon.isHidden = true
        spinner.startAnimating()
        durationLabel.isHidden = true
        durationLabel.text = nil
        accessibilityIdentifier = nil
        accessibilityLabel = nil
        imageView.accessibilityIdentifier = nil
        imageView.accessibilityLabel = nil
    }

    // Configures one cell and reports thumbnail resolution milestones for the current visible item.
    func configure(item: TimelineItem, timelineManager: TimelineManager) {
        let isSameItem = configuredItemId == item.id
        configuredItemId = item.id
        applyDurationLabel(for: item)
        accessibilityIdentifier = "timelinePhoto_\(item.id)"
        accessibilityLabel = item.id
        imageView.accessibilityIdentifier = "timelinePhoto_\(item.id)"
        imageView.accessibilityLabel = item.id

        // Keeps in-flight LFS fetches alive across sparse-page reconfigure
        // passes so slow mTLS thumbnail downloads are not cancelled mid-flight.
        if TimelineThumbnailLoadPolicy.shouldPreserveLoader(
            isSameItem: isSameItem,
            hasImage: imageLoader?.image != nil || imageView.image != nil,
            isLoading: imageLoader?.isLoading == true
        ) {
            if let image = imageLoader?.image ?? imageView.image {
                imageView.image = image
                contentView.backgroundColor = .clear
                spinner.stopAnimating()
                placeholderIcon.isHidden = true
            }
            return
        }

        imageCancellable?.cancel()
        imageLoader?.cancelLoading()

        if !isSameItem {
            imageView.image = nil
        }
        if imageView.image == nil {
            contentView.backgroundColor = UIColor.systemGray6
            spinner.startAnimating()
            placeholderIcon.isHidden = true
        } else {
            contentView.backgroundColor = .clear
            spinner.stopAnimating()
            placeholderIcon.isHidden = true
        }

        let loader = ImageLoader(item: item, timelineManager: timelineManager) { didRenderImage in
            Task { @MainActor in
                TimelineRenderMilestoneTracker.shared.markVisibleItemResolved(itemId: item.id, didRenderImage: didRenderImage)
            }
        }
        imageLoader = loader
        imageCancellable = loader.$image
            .receive(on: DispatchQueue.main)
            .sink { [weak self] image in
                guard let self else { return }
                if let image {
                    self.imageView.image = image
                    self.contentView.backgroundColor = .clear
                    self.spinner.stopAnimating()
                    self.placeholderIcon.isHidden = true
                } else if loader.isLoading {
                    if self.imageView.image == nil {
                        self.spinner.startAnimating()
                    }
                } else if self.imageView.image == nil {
                    self.spinner.stopAnimating()
                    self.placeholderIcon.isHidden = false
                }
            }
        loader.loadImage()
    }

    // Updates the video duration badge independently of thumbnail load lifecycle.
    private func applyDurationLabel(for item: TimelineItem) {
        if item.original.spec.mediaType == "video", let duration = item.original.spec.duration {
            let minutes = Int(duration) / 60
            let seconds = Int(duration) % 60
            durationLabel.text = " \(minutes):\(String(format: "%02d", seconds)) "
            durationLabel.isHidden = false
        } else {
            durationLabel.isHidden = true
            durationLabel.text = nil
        }
    }
}

extension TimelineCollectionCell: SparseGridCell {
    var sparseItemId: String? { currentItemId }
}

// Decides whether a timeline cell should keep its current ImageLoader across
// reconfigure passes so sparse paging does not abort in-flight LFS work.
enum TimelineThumbnailLoadPolicy {
    static func shouldPreserveLoader(isSameItem: Bool, hasImage: Bool, isLoading: Bool) -> Bool {
        isSameItem && (hasImage || isLoading)
    }
}

// Thin SwiftUI wrapper that presents the UIKit full-screen media page
// controller so the rest of the SwiftUI view hierarchy can still use
// fullScreenCover and @Environment(\.dismiss). Holds the manager by
// value so commit-driven TimelineManager publishes cannot rebuild the
// live zoom session.
struct FullScreenMediaView: View {
    let initialItemId: String
    let timelineManager: TimelineManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FullScreenMediaRepresentable(
            initialItemId: initialItemId,
            timelineManager: timelineManager,
            onDismiss: { dismiss() }
        )
        .ignoresSafeArea()
        .statusBar(hidden: true)
    }
}

/// Bridges the UIKit FullScreenMediaPageViewController into SwiftUI.
struct FullScreenMediaRepresentable: UIViewControllerRepresentable {
    let initialItemId: String
    let timelineManager: TimelineManager
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> FullScreenMediaPageViewController {
        FullScreenMediaPageViewController(
            initialItemId: initialItemId,
            timelineManager: timelineManager,
            onDismiss: onDismiss
        )
    }

    func updateUIViewController(_ uiViewController: FullScreenMediaPageViewController, context: Context) {}
}

struct MediaInfoContent: View {
    let item: TimelineItem

    // Uploads store a UTI in mimeType. Details show the file extension
    // so an already-uploaded library reads HEIC instead of public.heic,
    // without changing the stored value.
    static func displayFormat(for storedType: String) -> String {
        let type = UTType(mimeType: storedType) ?? UTType(storedType)
        guard let fileExtension = type?.preferredFilenameExtension else {
            return storedType
        }
        return fileExtension.uppercased()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Date section
            if let takenAt = item.original.spec.takenAt {
                InfoSection(title: "Captured") {
                    Text(formatDate(takenAt))
                        .font(.body)
                }
            } else if let guessedTakenAt = item.original.spec.guessedTakenAt {
                InfoSection(title: "Captured (estimated)") {
                    Text(formatDate(guessedTakenAt))
                        .font(.body)
                }
            }
            
            if let modifiedAt = item.original.spec.modifiedAt {
                InfoSection(title: "Modified") {
                    Text(formatDateString(modifiedAt))
                        .font(.body)
                }
            }
            
            // Dimensions & Size
            InfoSection(title: "Details") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Dimensions:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("\(item.original.spec.width) × \(item.original.spec.height)")
                    }
                    
                    HStack {
                        Text("Size:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(formatFileSize(item.original.spec.filesize))
                    }
                    
                    HStack {
                        Text("Type:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(item.original.spec.mediaType.capitalized)
                    }
                    
                    if let mimeType = item.original.spec.mimeType {
                        HStack {
                            Text("Format:")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(MediaInfoContent.displayFormat(for: mimeType))
                        }
                    }
                    
                    if let duration = item.original.spec.duration {
                        HStack {
                            Text("Duration:")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(formatDuration(duration))
                        }
                    }
                }
                .font(.body)
            }
            
            // Location
            if let location = item.original.spec.location {
                InfoSection(title: "Location") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Latitude:")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(String(format: "%.6f°", location.latitude))
                        }
                        
                        HStack {
                            Text("Longitude:")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(String(format: "%.6f°", location.longitude))
                        }
                        
                        if let altitude = location.altitude {
                            HStack {
                                Text("Altitude:")
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(String(format: "%.1f m", altitude))
                            }
                        }
                    }
                    .font(.body)
                }
            }
            
            // Device & Storage
            InfoSection(title: "Storage") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Device:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(item.original.metadata.deviceSpace)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    
                    HStack {
                        Text("ID:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(item.original.spec.id)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .font(.caption)
                    }
                    
                    if item.original.spec.isFavorite {
                        HStack {
                            Image(systemName: "heart.fill")
                                .foregroundColor(.red)
                            Text("Favorite")
                        }
                    }
                }
                .font(.body)
            }
            
            // Original Path
            if !item.original.spec.path.isEmpty {
                InfoSection(title: "Original Path") {
                    Text(item.original.spec.path)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 30)
    }
    
    private func formatDate(_ date: Date) -> String {
        let displayFormatter = DateFormatter()
        displayFormatter.dateStyle = .long
        displayFormatter.timeStyle = .short
        return displayFormatter.string(from: date)
    }
    
    private func formatDateString(_ isoString: String) -> String {
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: isoString) else {
            return isoString
        }
        
        let displayFormatter = DateFormatter()
        displayFormatter.dateStyle = .long
        displayFormatter.timeStyle = .short
        return displayFormatter.string(from: date)
    }
    
    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
    
    private func formatDuration(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        let remainingSeconds = Int(seconds) % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }
}

struct InfoSection<Content: View>: View {
    let title: String
    let content: Content
    
    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundColor(.primary)
            
            content
        }
    }
}

enum FullResolutionImageLoadError: Error {
    case decodeFailed
    case repositoryNotAvailable
    case lfsClientNotAvailable
}

@MainActor
final class FullResolutionImageLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var player: AVPlayer?
    @Published var isLoading = false
    @Published var errorMessage: String?
    
    private weak var timelineManager: TimelineManager?
    private var loadTask: Task<Void, Never>?
    private var qualityMonitoringTask: Task<Void, Never>?
    private var directPlayLoader: DirectPlayResourceLoader?
    // Retained for the lifetime of playback because AVAssetResourceLoader holds
    // its delegate weakly; letting it deallocate stalls the stream.
    private var hlsLoader: HLSResourceLoader?
    // Stored so dismiss teardown can remove observers that would otherwise
    // leak and keep a discarded player item alive.
    private var playerItemObservers: [NSObjectProtocol] = []
    nonisolated static let playbackMIMETypeAssetOptionKey = "AVURLAssetOutOfBandMIMETypeKey"

    // Carries request-scoped playback values so backend decrypting services can stream plaintext without KEK access.
    struct VideoPlaybackContext {
        let encryptedOID: String
        let dekBase64: String
    }
    
    init(timelineManager: TimelineManager) {
        self.timelineManager = timelineManager
    }
    
    /// Fetches and decodes the photo fullscreen should show. A copy in
    /// the local Photo Library wins, because that read never uses the
    /// network. On a metered path the largest stored thumbnail replaces
    /// the original so a cellular open does not pull the full file.
    /// Shared between the per-page loader and the background preloader
    /// so both paths hit the same local/LFS fallback pipeline.
    static func loadOriginalImage(
        for item: TimelineItem,
        priority: ImageLoadPriority,
        repository: Repository,
        lfsClient: GitLFS,
        photoLibrary: PhotoLibraryProviding? = nil
    ) async throws -> UIImage {
        if let localImage = await loadLocalOriginalImageIfAvailable(
            for: item,
            photoLibrary: photoLibrary
        ) {
            return localImage
        }

        let mediaData: Data
        switch fullscreenPhotoBytes(
            isMetered: NetworkCostMonitor.shared.isMetered,
            thumbnailSet: item.thumbnail
        ) {
        case .remoteOriginal:
            mediaData = try await loadRemoteOriginalImageData(
                for: item,
                priority: priority,
                repository: repository,
                lfsClient: lfsClient
            )
        case .largestThumbnail(let entry):
            mediaData = try await loadPreviewThumbnailData(
                entry: entry,
                for: item,
                priority: priority,
                repository: repository,
                lfsClient: lfsClient
            )
        }
        guard let loadedImage = await decodeOriginalImage(mediaData) else {
            throw FullResolutionImageLoadError.decodeFailed
        }
        return loadedImage
    }

    /// Returns the original photo bytes for export. Sharing and saving
    /// need the stored file, not a re-encoded UIImage, so a camera-roll
    /// copy stays byte-identical and photo sync does not upload it again.
    static func loadOriginalImageData(
        for item: TimelineItem,
        priority: ImageLoadPriority,
        repository: Repository?,
        lfsClient: GitLFS?,
        photoLibrary: PhotoLibraryProviding? = nil
    ) async throws -> Data {
        if let localData = await loadLocalOriginalImageDataIfAvailable(
            for: item,
            photoLibrary: photoLibrary
        ) {
            return localData
        }
        guard let repository else {
            throw FullResolutionImageLoadError.repositoryNotAvailable
        }
        guard let lfsClient else {
            throw FullResolutionImageLoadError.lfsClientNotAvailable
        }
        return try await loadRemoteOriginalImageData(
            for: item,
            priority: priority,
            repository: repository,
            lfsClient: lfsClient
        )
    }

    // Downloads the largest thumbnail through its own cache slot. The
    // grid slot already holds the 225 JPEG, and reading that would show
    // the crop instead of the preview.
    private static func loadPreviewThumbnailData(
        entry: ThumbnailSetManifest.Spec.Entry,
        for item: TimelineItem,
        priority: ImageLoadPriority,
        repository: Repository,
        lfsClient: GitLFS
    ) async throws -> Data {
        let deviceSpace = item.thumbnail?.metadata.deviceSpace
            ?? item.original.metadata.deviceSpace
        let thumbnailPath = "encryptionspaces/\(deviceSpace)/binary/media.replycant.com/v1alpha1/ThumbnailSet/\(shardName(entry.name))"
        let data = try await ImageDiskCacheManager.shared.loadImageData(
            kind: .preview,
            priority: priority,
            itemId: item.id,
            lfsPath: thumbnailPath,
            repository: repository,
            lfsClient: lfsClient
        )
        try Task.checkCancellation()
        return data
    }

    // Downloads the encrypted original and decrypts it. Callers that
    // already resolved local Photos bytes should not reach this.
    private static func loadRemoteOriginalImageData(
        for item: TimelineItem,
        priority: ImageLoadPriority,
        repository: Repository,
        lfsClient: GitLFS
    ) async throws -> Data {
        let deviceSpace = item.original.metadata.deviceSpace
        let originalPath = "encryptionspaces/\(deviceSpace)/binary/media.replycant.com/v1alpha1/Original/\(shardName(item.original.metadata.name))"
        let mediaData = try await ImageDiskCacheManager.shared.loadImageData(
            kind: .original,
            priority: priority,
            itemId: item.id,
            lfsPath: originalPath,
            repository: repository,
            lfsClient: lfsClient
        )
        try Task.checkCancellation()
        return mediaData
    }

    // Decodes off the main actor so a large original does not stall
    // fullscreen gestures.
    private static func decodeOriginalImage(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            UIImage(data: data)
        }.value
    }

    // Retries a fullscreen photo that was refused because the tailnet
    // join had not finished. The request fails before any bytes move, so
    // waiting for the join and trying again is what gets the photo on
    // screen instead of leaving the spinner up.
    static func loadWhenConnected<T>(
        waitForNetwork: () async throws -> Void,
        _ load: () async throws -> T
    ) async throws -> T {
        while true {
            do {
                return try await load()
            } catch TailnetSessionRouter.RoutingError.notConnectedYet {
                try await waitForNetwork()
                try Task.checkCancellation()
            }
        }
    }

    // Resolves full-resolution image bytes from local Photos when the
    // performance toggle is enabled. Returns nil so callers fall back
    // to LFS when permission, identifiers, or the local file are missing.
    private static func loadLocalOriginalImageDataIfAvailable(
        for item: TimelineItem,
        photoLibrary: PhotoLibraryProviding?
    ) async -> Data? {
        guard CacheSettingsManager.shared.localThumbnailsEnabled else {
            return nil
        }
        guard let photoLibrary, photoLibrary.isAuthorized else {
            return nil
        }
        guard let localID = item.original.spec.localID, !localID.isEmpty else {
            return nil
        }
        return await photoLibrary.getOriginalImageData(forLocalIdentifier: localID)
    }

    // Decodes local Photos bytes for display. A file that cannot be
    // decoded falls through to LFS so one bad local copy does not hide
    // the original stored in the library.
    private static func loadLocalOriginalImageIfAvailable(
        for item: TimelineItem,
        photoLibrary: PhotoLibraryProviding?
    ) async -> UIImage? {
        guard let localData = await loadLocalOriginalImageDataIfAvailable(
            for: item,
            photoLibrary: photoLibrary
        ) else {
            return nil
        }
        let localImage = await decodeOriginalImage(localData)
        if localImage == nil {
            logWarning("Failed to decode local original image for \(item.id); falling back to LFS", context: "FullScreen")
        } else {
            logDebug("Loaded local full-resolution image for \(item.id)", context: "FullScreen")
        }
        return localImage
    }

    // Loads fullscreen media while routing encrypted videos through decryptd-compatible playback configuration.
    func loadOriginal(for item: TimelineItem, isVideo: Bool) {
        guard (image == nil && player == nil) && !isLoading else { return }
        
        loadTask?.cancel()
        loadTask = Task {
            isLoading = true
            errorMessage = nil
            
            do {
                let mediaType = isVideo ? "video" : "photo"
                logDebug("Loading original \(mediaType) for \(item.id)", context: "FullScreen")

                if isVideo {
                    try await playVideo(item: item)
                } else {
                    if let localImage = await Self.loadLocalOriginalImageIfAvailable(
                        for: item,
                        photoLibrary: timelineManager?.photoLibrary
                    ) {
                        self.image = localImage
                        logDebug("Successfully loaded local original image (\(localImage.size.width)x\(localImage.size.height))", context: "FullScreen")
                        isLoading = false
                        return
                    }

                    guard let repository = timelineManager?.repository else {
                        logError("Repository not available in TimelineManager", context: "FullScreen")
                        errorMessage = "Repository not available"
                        isLoading = false
                        return
                    }

                    guard let lfsClient = timelineManager?.lfsClient else {
                        logError("LFS client not available in TimelineManager", context: "FullScreen")
                        errorMessage = "LFS client not available"
                        isLoading = false
                        return
                    }

                    let loadedImage = try await Self.loadWhenConnected(
                        waitForNetwork: {
                            try await TailnetBootstrap.shared.waitUntilJoined()
                        }
                    ) {
                        try await Self.loadOriginalImage(
                            for: item,
                            priority: .fullscreenCurrent,
                            repository: repository,
                            lfsClient: lfsClient
                        )
                    }
                    self.image = loadedImage
                    logDebug("Successfully loaded original image (\(loadedImage.size.width)x\(loadedImage.size.height))", context: "FullScreen")
                }
            } catch {
                if !Task.isCancelled {
                    logError("Failed to load original: \(error.localizedDescription)", context: "FullScreen")
                    errorMessage = error.localizedDescription
                }
            }
            
            isLoading = false
        }
    }

    // Builds encrypted playback context and starts AVPlayer with request-scoped DEK headers for decryptd.
    private func playVideo(item: TimelineItem) async throws {
        if await loadLocalVideoIfAvailable(for: item) {
            return
        }

        let duration = item.original.spec.duration ?? 0
        let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")

        let playbackContext: VideoPlaybackContext?
        if isUITesting {
            playbackContext = nil
        } else {
            guard let repository = timelineManager?.repository else {
                throw TimelineError.repositoryNotInitialized
            }
            playbackContext = try Self.resolveVideoPlaybackContext(item: item, repository: repository)
        }

        let objectIDForPlayback = playbackContext?.encryptedOID ?? item.original.spec.sha256
        let playbackMethod = PlaybackSettingsManager.selectPlaybackMethod(for: item)
        let playbackURL = try Self.makePlaybackURL(
            playbackMethod: playbackMethod,
            objectID: objectIDForPlayback,
            duration: duration,
            isUITesting: isUITesting,
            lfsURLString: ServerConfigurationManager.shared.loadLFSURL(),
            gitURLString: ServerConfigurationManager.shared.loadURL()
        )
        let usesHLS = playbackMethod == .transcode

        let modeDescription = usesHLS ? "HLS transcode" : "direct play"
        log("Streaming video via \(modeDescription): \(playbackURL.absoluteString)", context: "FullScreen")


        // Create AVURLAsset without preloading media bytes; AVFoundation streams on demand.
        let headerFields: [String: String]?
        if let playbackContext {
            headerFields = [
                "X-Replycant-DEK": playbackContext.dekBase64
            ]
        } else {
            headerFields = nil
        }

        // Both playback paths reach their backend through gitd's mTLS endpoint,
        // which AVPlayer's own HTTP stack cannot authenticate against. Routing
        // every sub-request through a custom-scheme resource loader is what lets
        // the device identity be presented.
        let clientIdentity = ClientIdentityManager.shared.loadSecIdentity()
        let pinnedCA = ServerConfigurationManager.shared.loadSecCertificate()

        let asset: AVURLAsset
        if usesHLS {
            let loader = HLSResourceLoader(
                headers: headerFields ?? [:],
                clientIdentity: clientIdentity,
                pinnedCA: pinnedCA
            )
            self.hlsLoader = loader
            guard let customURL = HLSResourceLoader.customSchemeURL(from: playbackURL) else {
                logError("Failed to build custom-scheme URL for HLS playback", context: "FullScreen")
                errorMessage = "Invalid video URL"
                isLoading = false
                return
            }
            asset = AVURLAsset(url: customURL)
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue.global(qos: .userInitiated))
        } else {
            let mimeType = item.original.spec.mimeType ?? "video/mp4"
            let loader = DirectPlayResourceLoader(
                httpURL: playbackURL,
                headers: headerFields ?? [:],
                mimeType: mimeType,
                clientIdentity: clientIdentity,
                pinnedCA: pinnedCA
            )
            self.directPlayLoader = loader
            guard let customURL = DirectPlayResourceLoader.customSchemeURL(from: playbackURL) else {
                logError("Failed to build custom-scheme URL for direct play", context: "FullScreen")
                errorMessage = "Invalid video URL"
                isLoading = false
                return
            }
            asset = AVURLAsset(url: customURL)
            asset.resourceLoader.setDelegate(loader, queue: DispatchQueue.global(qos: .userInitiated))
        }

        let playerItem = AVPlayerItem(asset: asset)

        playerItem.preferredForwardBufferDuration = usesHLS ? 2.0 : 8.0
        if usesHLS {
            // Configure player item for HLS adaptive bitrate streaming.
            playerItem.preferredPeakBitRate = 0
            playerItem.preferredMaximumResolution = CGSize(width: 3840, height: 2160)
            if #available(iOS 15.0, *) {
                // Starts on an eligible high-quality variant and lets ABR adapt afterward.
                playerItem.startsOnFirstEligibleVariant = true
            }
            logDebug("Configured HLS playerItem - preferredPeakBitRate: unlimited (0), preferredMaxResolution: \(playerItem.preferredMaximumResolution), bufferDuration: \(playerItem.preferredForwardBufferDuration)", context: "FullScreen")
        } else {
            logDebug("Configured direct-play playerItem with bufferDuration: \(playerItem.preferredForwardBufferDuration)", context: "FullScreen")
        }
        
        // Ensure automatic stalling prevention is enabled (default, but explicit for clarity)
        playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        
        if usesHLS {
            // Observe access log to track bitrate changes for adaptive streams.
            playerItemObservers.append(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewAccessLogEntry,
                object: playerItem,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    self.logAccessLog(playerItem: playerItem)
                }
            })
        }
        
        let avPlayer = AVPlayer(playerItem: playerItem)
        // Direct MP4 seeks need AVPlayer to preserve play intent while new
        // byte ranges buffer; HLS keeps the faster startup behavior.
        avPlayer.automaticallyWaitsToMinimizeStalling = !usesHLS
        if !usesHLS, let directPlayLoader = self.directPlayLoader {
            wireDirectPlaySeekResume(on: directPlayLoader, player: avPlayer)
        }
        self.player = avPlayer
        logDebug("Successfully created \(modeDescription) player for video (LFS OID: \(objectIDForPlayback))", context: "FullScreen")
        logDebug("Player configured - automaticallyWaitsToMinimizeStalling: \(avPlayer.automaticallyWaitsToMinimizeStalling)", context: "FullScreen")
        qualityMonitoringTask?.cancel()
        qualityMonitoringTask = nil

        // Surfaces silent AVPlayerItem failures so direct-play issues are diagnosable from logs.
        playerItemObservers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { notification in
            Task { @MainActor in
                let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                logError("PlayerItem failed to play to end: \(err?.localizedDescription ?? "unknown")", context: "FullScreen")
            }
        })
        playerItemObservers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemNewErrorLogEntry,
            object: playerItem,
            queue: .main
        ) { _ in
            Task { @MainActor in
                if let errorLog = playerItem.errorLog(), let last = errorLog.events.last {
                    logError("[ERROR LOG] status=\(last.errorStatusCode) domain=\(last.errorDomain) comment=\(last.errorComment ?? "none") uri=\(last.uri ?? "none")", context: "FullScreen")
                }
            }
        })

        if usesHLS {
            // Logs quality evolution for adaptive streams to validate bitrate switching behavior.
            qualityMonitoringTask = Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000) // 1 second
                await self.logCurrentVideoQuality(playerItem: playerItem)

                // Set up periodic quality logging every 2 seconds
                await self.startQualityMonitoring(playerItem: playerItem)
            }
        }
    }

    // Preserves play intent across direct-play byte-range replacement so
    // buffering updates do not leave fullscreen video unexpectedly paused.
    // Weak self plus an owner check are required because a dismissed
    // AVPlayer can still be retained by the dismiss animation; capturing
    // the player weakly is not enough to outrun a late resume callback.
    private func wireDirectPlaySeekResume(
        on loader: DirectPlayResourceLoader,
        player: AVPlayer,
        armResume: Bool = false
    ) {
        var seekResumeGate = DirectPlayResumeGate()
        if armResume {
            _ = seekResumeGate.handleReplacementStarted(isPlayingOrWaiting: true)
        }
        loader.onSeekRangeReplacementStarted = { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            let shouldPause = seekResumeGate.handleReplacementStarted(
                isPlayingOrWaiting: player.rate > 0
                    || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            )
            if shouldPause {
                player.pause()
            }
        }
        loader.onSeekRangeReplacementReady = { [weak self, weak player] in
            guard let self, let player, self.player === player else { return }
            guard seekResumeGate.handleReplacementReady() else { return }
            player.play()
        }
    }

    // Stops playback authoritatively on dismiss so a late seek-resume callback
    // cannot restart audio after the fullscreen UI is gone.
    func teardownPlayback() {
        directPlayLoader?.onSeekRangeReplacementStarted = nil
        directPlayLoader?.onSeekRangeReplacementReady = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        for observer in playerItemObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        playerItemObservers.removeAll()
        directPlayLoader?.invalidate()
        hlsLoader?.invalidate()
        directPlayLoader = nil
        hlsLoader = nil
        loadTask?.cancel()
        qualityMonitoringTask?.cancel()
        loadTask = nil
        qualityMonitoringTask = nil
        player = nil
    }

    // Publishes a Photos-library player when one exists so a metered
    // network can still autoplay a video that will not touch the network.
    // Returns false when playback has to stream the original from the server.
    func loadLocalVideoIfAvailable(for item: TimelineItem) async -> Bool {
        guard let localPlayer = await makeLocalVideoPlayerIfAvailable(for: item) else {
            return false
        }
        self.player = localPlayer
        qualityMonitoringTask?.cancel()
        qualityMonitoringTask = nil
        directPlayLoader = nil
        hlsLoader = nil
        logDebug("Loaded local video asset for \(item.id)", context: "FullScreen")
        return true
    }

    // Resolves a local video URL when the performance toggle is enabled so fullscreen playback can avoid server startup latency.
    // Returns nil to preserve existing streaming fallback when permission, local identifiers, or local files are unavailable.
    private func makeLocalVideoPlayerIfAvailable(for item: TimelineItem) async -> AVPlayer? {
        guard CacheSettingsManager.shared.localThumbnailsEnabled else {
            return nil
        }
        guard let photoLibrary = timelineManager?.photoLibrary, photoLibrary.isAuthorized else {
            return nil
        }
        guard let localID = item.original.spec.localID, !localID.isEmpty else {
            return nil
        }
        guard let localURL = await photoLibrary.getVideoURL(forLocalIdentifier: localID) else {
            return nil
        }

        let asset = AVURLAsset(url: localURL)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 2.0
        let localPlayer = AVPlayer(playerItem: playerItem)
        localPlayer.automaticallyWaitsToMinimizeStalling = true
        return localPlayer
    }

    // Centralizes URL construction so playback mode switching stays consistent across runtime and tests.
    nonisolated static func makePlaybackURL(
        playbackMethod: PlaybackMethod,
        objectID: String,
        duration: Double,
        isUITesting: Bool,
        lfsURLString: String?,
        gitURLString: String?
    ) throws -> URL {
        if isUITesting {
            guard
                let lfsURLString,
                let lfsURL = URL(string: lfsURLString),
                let host = lfsURL.host,
                let port = lfsURL.port
            else {
                throw URLError(.badURL)
            }
            let scheme = lfsURL.scheme ?? "http"
            let path: String
            switch playbackMethod {
            case .directPlay:
                path = "/objects/\(objectID)"
            case .transcode:
                path = "/hls/\(objectID)/\(duration)/playlist.m3u8"
            }
            guard let url = URL(string: "\(scheme)://\(host):\(port)\(path)") else {
                throw URLError(.badURL)
            }
            return url
        }

        // decryptd and transcoded publish no host ports; both are reached only
        // through gitd's mTLS-authenticated route prefixes on the git origin.
        guard let gitURLString else {
            throw URLError(.badURL)
        }

        let servicePath: String
        let resourcePath: String
        switch playbackMethod {
        case .directPlay:
            servicePath = "/decryptd"
            resourcePath = "/objects/\(objectID)"
        case .transcode:
            servicePath = "/transcoded"
            resourcePath = "/hls/\(objectID)/\(duration)/playlist.m3u8"
        }

        guard
            let serviceBase = ServerConfigurationManager.deriveServiceURL(from: gitURLString, path: servicePath),
            let url = URL(string: serviceBase + resourcePath)
        else {
            throw URLError(.badURL)
        }
        return url
    }

    // Supplies AVFoundation with request metadata needed by encrypted and extensionless media URLs.
    nonisolated static func makePlaybackAssetOptions(
        headerFields: [String: String]?,
        mimeType: String?,
        usesHLS: Bool
    ) -> [String: Any]? {
        var options: [String: Any] = [:]
        if let headerFields {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headerFields
        }
        if !usesHLS, let mimeType, !mimeType.isEmpty {
            options[playbackMIMETypeAssetOptionKey] = mimeType
        }
        return options.isEmpty ? nil : options
    }

    // Resolves encrypted object metadata and unwraps the per-object DEK locally to keep KEK off backend networks.
    static func resolveVideoPlaybackContext(item: TimelineItem, repository: Repository) throws -> VideoPlaybackContext {
        let deviceSpace = item.original.metadata.deviceSpace
        let pointerPath = "encryptionspaces/\(deviceSpace)/binary/media.replycant.com/v1alpha1/Original/\(shardName(item.original.metadata.name))"
        let pointerContent = try repository.readFile(at: pointerPath)
        let pointer = try EncryptedLFSPointer.parse(pointerContent)

        let kek = try KEKEpochManager(repository: repository).loadKEK(epoch: pointer.kekEpoch)
        guard let wrappedDEKData = Data(base64Encoded: pointer.wrappedDEK) else {
            throw EncryptedLFSError.invalidEncryptionMetadata
        }
        let dek = try EncryptionUtils.unwrapDEK(
            wrappedDEKData,
            withKEK: kek,
            kekEpoch: pointer.kekEpoch
        )
        let dekBase64 = dek.base64EncodedString()
        return VideoPlaybackContext(encryptedOID: pointer.oid, dekBase64: dekBase64)
    }

    // Logs current video quality from the player item's selected tracks
    private func logCurrentVideoQuality(playerItem: AVPlayerItem) async {
        guard let tracks = try? await playerItem.asset.load(.tracks) else {
            logWarning("Could not load tracks for quality logging", context: "FullScreen")
            return
        }

        // Find the currently selected video track
        let videoTracks = tracks.filter { $0.mediaType == .video }
        logDebug("Found \(videoTracks.count) video tracks", context: "FullScreen")
        
        // Check which track is currently selected by examining the player item's tracks
        for track in playerItem.tracks {
            if track.assetTrack?.mediaType == .video {
                if let assetTrack = track.assetTrack {
                    do {
                        let naturalSize = try await assetTrack.load(.naturalSize)
                        let estimatedDataRate = try? await assetTrack.load(.estimatedDataRate)

                        let width = Int(naturalSize.width)
                        let height = Int(naturalSize.height)
                        let bitrate = estimatedDataRate != nil ? String(format: "%.0f", estimatedDataRate! / 1000) + " kbps" : "unknown"

                        logDebug("[CURRENT QUALITY] Selected track: \(width)x\(height) @ \(bitrate)", context: "FullScreen")
                    } catch {
                        logWarning("Could not load selected track properties: \(error.localizedDescription)", context: "FullScreen")
                    }
                }
            }
        }

        // Also log all available video tracks for comparison
        for (index, track) in videoTracks.enumerated() {
            do {
                let naturalSize = try await track.load(.naturalSize)
                let estimatedDataRate = try? await track.load(.estimatedDataRate)

                let width = Int(naturalSize.width)
                let height = Int(naturalSize.height)
                let bitrate = estimatedDataRate != nil ? String(format: "%.0f", estimatedDataRate! / 1000) + " kbps" : "unknown"

                logDebug("Available track \(index): \(width)x\(height) @ \(bitrate)", context: "FullScreen")
            } catch {
                logWarning("Could not load track \(index) properties: \(error.localizedDescription)", context: "FullScreen")
            }
        }
    }

    // Logs access log entries which contain bitrate information
    private func logAccessLog(playerItem: AVPlayerItem) {
        guard let accessLog = playerItem.accessLog() else { return }

        if let lastEvent = accessLog.events.last {
            let uri = lastEvent.uri ?? "unknown"
            let indicatedBitrate = lastEvent.indicatedBitrate > 0 ? String(format: "%.0f", lastEvent.indicatedBitrate / 1000) + " kbps" : "unknown"
            let observedBitrate = lastEvent.observedBitrate > 0 ? String(format: "%.0f", lastEvent.observedBitrate / 1000) + " kbps" : "unknown"
            let switchCount = lastEvent.numberOfMediaRequests

            logDebug("[ACCESS LOG] URI: \(uri)", context: "FullScreen")
            logDebug("[ACCESS LOG] Indicated bitrate: \(indicatedBitrate), Observed: \(observedBitrate)", context: "FullScreen")
            logDebug("[ACCESS LOG] Switch count: \(switchCount), Duration: \(lastEvent.durationWatched)s", context: "FullScreen")
        }
    }
    
    // Starts periodic monitoring of video quality
    private func startQualityMonitoring(playerItem: AVPlayerItem) async {
        var iteration = 0
        while iteration < 30 { // Monitor for 60 seconds (30 iterations * 2 seconds)
            try? await Task.sleep(nanoseconds: 2_000_000_000) // 2 seconds
            await logCurrentVideoQuality(playerItem: playerItem)
            logAccessLog(playerItem: playerItem)
            iteration += 1
        }
        logDebug("Quality monitoring completed", context: "FullScreen")
    }
    
    deinit {
        loadTask?.cancel()
        qualityMonitoringTask?.cancel()
    }

    // Drops an in-flight original when the page goes away, so a photo
    // opened before the tailnet is up does not download after the user
    // has moved on.
    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
    }
}

#if DEBUG
// Lets dismiss tests install the production seek-resume wiring without a live
// stream so late play() callbacks can be asserted against teardown.
extension FullResolutionImageLoader {
    // Lets tests reproduce the dismiss-vs-seek-resume race without a live stream.
    func testingInstallDirectPlayResumeGate(
        player: AVPlayer,
        loader: DirectPlayResourceLoader,
        armResume: Bool
    ) {
        self.player = player
        self.directPlayLoader = loader
        wireDirectPlaySeekResume(on: loader, player: player, armResume: armResume)
    }
}
#endif

// Resolves the thumbnail manifest for one original so callers can share the
// same mapping logic across timeline and fullscreen preview surfaces.
func findMatchingThumbnail(
    for original: OriginalManifest,
    in thumbnailMap: [String: ThumbnailSetManifest]
) -> ThumbnailSetManifest? {
    let deviceSpace = original.metadata.deviceSpace
    let originalRef = "\(deviceSpace)/media.replycant.com/v1alpha1/Original/\(original.metadata.name)"
    return thumbnailMap[originalRef]
}

// Picks the smallest thumbnail variant that satisfies a target display width
// so decoding work stays low without sacrificing sharpness.
func pickBestThumbnailEntry(
    from thumbnailSet: ThumbnailSetManifest,
    targetWidth: Int
) -> ThumbnailSetManifest.Spec.Entry? {
    let sorted = thumbnailSet.spec.thumbnails.sorted { $0.width < $1.width }
    return sorted.first(where: { $0.width >= targetWidth }) ?? sorted.last
}

// The largest stored preview, measured by its longest edge. Width order
// picks the 225 square over a tall 1024 thumbnail, which is the image
// fullscreen should show when the original is too expensive to fetch.
func largestThumbnailEntry(
    in thumbnailSet: ThumbnailSetManifest?
) -> ThumbnailSetManifest.Spec.Entry? {
    thumbnailSet?.spec.thumbnails.max { lhs, rhs in
        max(lhs.width, lhs.height) < max(rhs.width, rhs.height)
    }
}

// What fullscreen downloads after a local Photo Library miss. A metered
// path uses the largest thumbnail so cellular does not transfer the
// original. With no thumbnail, the original is the only image to show.
enum FullscreenPhotoBytes: Equatable {
    case remoteOriginal
    case largestThumbnail(ThumbnailSetManifest.Spec.Entry)
}

func fullscreenPhotoBytes(
    isMetered: Bool,
    thumbnailSet: ThumbnailSetManifest?
) -> FullscreenPhotoBytes {
    guard isMetered, let entry = largestThumbnailEntry(in: thumbnailSet) else {
        return .remoteOriginal
    }
    return .largestThumbnail(entry)
}

// Turns cached thumbnail bytes into an image. A file that does not
// decode is dropped and read once more from the library, because
// leaving those bytes in place keeps the cell on the empty placeholder.
@MainActor
enum ThumbnailImageDecode {
    // Returns the image, or nil when neither the cached bytes nor one
    // fresh read can be decoded. The cache entry is removed on failure
    // so the next visit does not show the empty placeholder again.
    static func image(
        from data: Data,
        invalidate: () async -> Void,
        refetch: () async throws -> Data
    ) async throws -> UIImage? {
        if let image = await decode(data) {
            return image
        }
        await invalidate()
        let fresh = try await refetch()
        if let image = await decode(fresh) {
            return image
        }
        await invalidate()
        return nil
    }

    // Keeps the decode off the main actor so a timeline scroll is not
    // stuck turning bytes into a bitmap.
    private static func decode(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            UIImage(data: data)
        }.value
    }
}

@MainActor
final class ImageLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var isLoading = false
    
    private let item: TimelineItem
    private let priority: ImageLoadPriority
    private weak var timelineManager: TimelineManager?
    private let onResolve: ((Bool) -> Void)?
    private var loadTask: Task<Void, Never>?
    private var didResolve = false
    
    // Creates one loader bound to a timeline item so cell lifecycle can observe resolved image state.
    init(
        item: TimelineItem,
        priority: ImageLoadPriority = .timelineViewport,
        timelineManager: TimelineManager,
        onResolve: ((Bool) -> Void)? = nil
    ) {
        self.item = item
        self.priority = priority
        self.timelineManager = timelineManager
        self.onResolve = onResolve
    }
    
    // Loads one thumbnail image while emitting fetch/decode/render milestones for Instruments.
    func loadImage() {
        guard image == nil && !isLoading else { return }
        
        // Check cache first for preloaded images
        if let cachedImage = timelineManager?.getCachedImage(for: item.id) {
            self.image = cachedImage
            AppSignposts.event("TimelineThumbnailCacheHit")
            resolveIfNeeded(didRenderImage: true)
            logDebug("Using cached image for \(item.id)", context: "Timeline")
            return
        }

        loadTask?.cancel()
        loadTask = Task {
            let loadSignpost = AppSignposts.begin("TimelineThumbnailLoad")
            defer {
                AppSignposts.end("TimelineThumbnailLoad", loadSignpost)
                isLoading = false
            }
            isLoading = true

            do {
                logDebug("Loading image for \(item.id)", context: "Timeline")

                // Reuse the repository and LFS client from TimelineManager
                guard let repository = timelineManager?.repository else {
                    logError("Repository not available in TimelineManager", context: "Timeline")
                    resolveIfNeeded(didRenderImage: false)
                    return
                }

                guard let lfsClient = timelineManager?.lfsClient else {
                    logError("LFS client not available in TimelineManager", context: "Timeline")
                    resolveIfNeeded(didRenderImage: false)
                    return
                }

                if let localImage = await loadLocalThumbnailIfAvailable() {
                    self.image = localImage
                    AppSignposts.event("TimelineThumbnailRendered")
                    timelineManager?.cacheImage(localImage, for: item.id)
                    resolveIfNeeded(didRenderImage: true)
                    logDebug("Loaded local Photo Library thumbnail for \(item.id)", context: "Timeline")
                    return
                }
                
                // Load thumbnail manifest on-demand when we need to display it
                let thumbnailSet = findMatchingThumbnail(
                    for: item.original,
                    in: timelineManager?.thumbnailMap ?? [:]
                )
                
                if let thumbnailSet = thumbnailSet,
                   let thumbnail = pickBestThumbnailEntry(from: thumbnailSet, targetWidth: 225) {
                    let deviceSpace = thumbnailSet.metadata.deviceSpace
                    let thumbnailPath = "encryptionspaces/\(deviceSpace)/binary/media.replycant.com/v1alpha1/ThumbnailSet/\(shardName(thumbnail.name))"
                    
                    let fetchSignpost = AppSignposts.begin("TimelineThumbnailFetchLFS")
                    let imageData = try await ImageDiskCacheManager.shared.loadImageData(
                        kind: .thumbnail,
                        priority: self.priority,
                        itemId: item.id,
                        lfsPath: thumbnailPath,
                        repository: repository,
                        lfsClient: lfsClient
                    )
                    AppSignposts.end("TimelineThumbnailFetchLFS", fetchSignpost)
                    
                    if Task.isCancelled {
                        resolveIfNeeded(didRenderImage: false)
                        return
                    }
                    
                    // A cached file that is not an image used to stay in
                    // place, so every later visit showed the empty placeholder.
                    let decodeSignpost = AppSignposts.begin("TimelineThumbnailDecode")
                    let itemID = item.id
                    let loadedImage = try await ThumbnailImageDecode.image(
                        from: imageData,
                        invalidate: {
                            logWarning(
                                "Dropping unreadable thumbnail for \(itemID)",
                                context: "Timeline"
                            )
                            await ImageDiskCacheManager.shared.invalidate(
                                kind: .thumbnail,
                                itemId: itemID
                            )
                        },
                        refetch: {
                            try await ImageDiskCacheManager.shared.loadImageData(
                                kind: .thumbnail,
                                priority: self.priority,
                                itemId: itemID,
                                lfsPath: thumbnailPath,
                                repository: repository,
                                lfsClient: lfsClient
                            )
                        }
                    )
                    AppSignposts.end("TimelineThumbnailDecode", decodeSignpost)

                    if Task.isCancelled {
                        resolveIfNeeded(didRenderImage: false)
                        return
                    }

                    guard let loadedImage = loadedImage else {
                        logError("Failed to create UIImage from data for \(item.id)", context: "Timeline")
                        resolveIfNeeded(didRenderImage: false)
                        return
                    }

                    // Update UI on main thread
                    self.image = loadedImage
                    AppSignposts.event("TimelineThumbnailRendered")
                    // Store in cache for reuse
                    timelineManager?.cacheImage(loadedImage, for: item.id)
                    resolveIfNeeded(didRenderImage: true)
                    logDebug("Successfully loaded image for \(item.id)", context: "Timeline")
                } else {
                    logWarning("No thumbnail found for \(item.id)", context: "Timeline")
                    resolveIfNeeded(didRenderImage: false)
                }
            } catch is CancellationError {
                // Expected when cells are recycled; leave unresolved so a later configure can retry.
                return
            } catch {
                logError("Failed to load image for \(item.id): \(error.localizedDescription)", context: "Timeline")
                resolveIfNeeded(didRenderImage: false)
            }
        }
    }

    // Tries local Photos-based thumbnail lookup when enabled so timeline cells can avoid LFS network latency.
    // Returns nil when disabled, missing local identifiers, or unavailable local assets to preserve existing fallback flow.
    func loadLocalThumbnailIfAvailable(targetSize: CGSize = CGSize(width: 225, height: 225)) async -> UIImage? {
        guard CacheSettingsManager.shared.localThumbnailsEnabled else {
            return nil
        }

        guard let localID = item.original.spec.localID, !localID.isEmpty else {
            return nil
        }

        guard let photoLibrary = timelineManager?.photoLibrary else {
            return nil
        }

        guard photoLibrary.isAuthorized else {
            return nil
        }

        return await photoLibrary.generateThumbnail(forLocalIdentifier: localID, size: targetSize)
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }
    
    // Reports one terminal outcome so viewport hydration milestones resolve exactly once per loader.
    private func resolveIfNeeded(didRenderImage: Bool) {
        guard !didResolve else { return }
        didResolve = true
        onResolve?(didRenderImage)
    }
    
    deinit {
        loadTask?.cancel()
    }
}

#Preview("Empty") {
    TimelineView(previewState: .empty)
}

#Preview("Loading") {
    TimelineView(previewState: .loading)
}

#Preview("Error") {
    TimelineView(previewState: .error("LFS URL not configured"))
}
