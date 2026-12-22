import CryptoKit
import Foundation
import Observation

/// UI-facing state machine for one open CHM document.
///
/// Archive access, decoding, navigation parsing and search indexing run off the main
/// actor through `CHMArchive` and the nonisolated helpers in this folder. Every async
/// result is validated against the generation that started it, so rapid encoding
/// changes, navigation and cancellation never publish stale state.
@MainActor
@Observable
public final class ReaderDocumentModel {
    // MARK: Identity and collaborators

    public let fileURL: URL
    /// Opaque identifier embedded in `chim://<documentID>/...` article URLs.
    public let documentID: String
    public let settings: AppSettings
    public let savedState: SavedDocumentStateStore
    /// Resource cache budget in bytes (128 MiB by default).
    public let resourceCacheByteLimit: Int
    public let baseURL: URL

    public private(set) var identity: DocumentIdentity?

    // MARK: Load lifecycle

    public private(set) var loadState: ReaderLoadState = .idle
    public private(set) var loadError: ReaderDocumentError?
    /// Window/book title: archive metadata title, otherwise the file name.
    public private(set) var displayTitle: String
    public private(set) var bookTitle: String

    // MARK: Contents and index

    public private(set) var contents: [ReaderNode] = []
    public private(set) var indexEntries: [ReaderIndexEntry] = []
    public private(set) var isShowingFallbackContents = false
    public private(set) var selectedNodeID: ReaderNodeID?
    public private(set) var expandedNodeIDs: Set<ReaderNodeID> = []
    public private(set) var homeTarget: String?
    /// Resolver for WebKit and link navigation, non-nil once ready; fixed per open document.
    public private(set) var webResolver: CHMURLResolver?

    // MARK: Current page

    public private(set) var currentTarget: String?
    public private(set) var currentFragment: String?
    public private(set) var currentPageTitle: String = ""
    public private(set) var currentHeading: String?
    public private(set) var currentScrollOffset: Double = 0
    /// Non-nil while the current target renders an inline unavailable/missing-topic page.
    public private(set) var missingTopic: ReaderMissingTopic?
    /// Last blocked-link or blocked-navigation error, cleared by `clearNavigationError()`.
    public private(set) var navigationError: ReaderDocumentError?
    /// Set when a deliberate link targets http(s); the UI opens it in the default browser.
    public private(set) var externalURLRequest: URL?

    // MARK: History

    public private(set) var backStack: [HistoryEntry] = []
    public private(set) var forwardStack: [HistoryEntry] = []

    // MARK: Render and revision hooks

    /// Bumps only when the article must reload (target change or document encoding change).
    public private(set) var pageLoadGeneration: Int = 0
    /// Bumps when the contents tree, index or history titles were rebuilt.
    public private(set) var navigationGeneration: Int = 0
    /// Bumps on every encoding selection change; invalidates search index/cache tokens.
    public private(set) var contentGeneration: Int = 0
    /// Internal generation for decoded resources (changes only with the Document control).
    var documentContentGeneration: Int = 0
    /// Document encoding selection that produced the current `renderRequest` page.
    /// Compared at apply time so overlapping control changes never leave a stale page.
    @ObservationIgnored var renderedDocumentSelection: TextEncodingID?
    public private(set) var renderRequest: ArticleRenderRequest?
    public private(set) var scrollRequest: ScrollRequest?

    // MARK: Encoding

    public private(set) var documentEncoding: TextEncodingID = .automatic
    public private(set) var navigationEncoding: TextEncodingID = .automatic
    public private(set) var currentPageActualEncoding: TextEncodingID?
    /// Concrete encodings that decoded navigation labels in the current tree/index.
    var navigationEncodings: Set<TextEncodingID> = []

    // MARK: Zoom (per window)

    public var zoom: Double

    // MARK: Full-book search

    public private(set) var searchQuery: String = ""
    public private(set) var searchState: BookSearchState = .idle
    public private(set) var isSearchActive = false

    // MARK: Internal state (not observed)

    @ObservationIgnored var archive: CHMArchive?
    @ObservationIgnored var archiveMetadata: CHMArchiveMetadata?
    @ObservationIgnored var detector: TextEncodingDetector?
    @ObservationIgnored var normalMembers: [CHMArchiveMember] = []
    @ObservationIgnored var searchableMembers: [CHMArchiveMember] = []
    @ObservationIgnored var navigationSnapshot: NavigationSnapshot?
    @ObservationIgnored var resolvedDefaultTopic: String?
    @ObservationIgnored var resolvedSitemapPath: String?
    @ObservationIgnored var resolvedIndexPath: String?
    @ObservationIgnored var isClosed = false
    @ObservationIgnored var resourceCache: ReaderResourceCache

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    @ObservationIgnored private var rebuildSerial = 0
    @ObservationIgnored private var pageSerial = 0
    @ObservationIgnored private var scrollRequestSerial = 0

    // Search index state
    @ObservationIgnored private var indexedArticles: [IndexedArticle] = []
    @ObservationIgnored private var indexedTargets: Set<String> = []
    @ObservationIgnored private var indexGeneration = -1
    @ObservationIgnored private var indexComplete = false
    @ObservationIgnored private var indexProgress: Double = 0
    @ObservationIgnored private var indexRunID = 0
    @ObservationIgnored private var indexedSinceLastFilter = 0
    @ObservationIgnored private var searchSession = 0
    @ObservationIgnored private var searchHitsCache: [BookSearchHit] = []
    @ObservationIgnored private var searchWaiters: [(session: Int, continuation: CheckedContinuation<Void, Never>)] = []
    @ObservationIgnored private var savedStateObserver: NSObjectProtocol?

    // MARK: Init

    public init(
        fileURL: URL,
        settings: AppSettings = .shared,
        savedState: SavedDocumentStateStore? = nil,
        resourceCacheByteLimit: Int = 128 * 1024 * 1024
    ) {
        self.fileURL = fileURL
        let identifier = UUID().uuidString.lowercased()
        self.documentID = identifier
        self.settings = settings
        self.savedState = savedState ?? settings.documentState
        let limit = max(0, resourceCacheByteLimit)
        self.resourceCacheByteLimit = limit
        self.resourceCache = ReaderResourceCache(limit: limit)
        self.baseURL = URL(string: "chim://\(identifier)/") ?? URL(string: "chim://document/")!
        let name = fileURL.deletingPathExtension().lastPathComponent
        let fallback = name.isEmpty ? fileURL.lastPathComponent : name
        self.displayTitle = fallback
        self.bookTitle = fallback
        self.zoom = AppSettings.normalizedZoom(settings.defaultZoom)
        // Clearing saved document state stops open windows from re-creating a record
        // until the document is reopened; in-window reading state stays untouched.
        self.savedStateObserver = NotificationCenter.default.addObserver(
            forName: .chimSavedDocumentStateDidClear,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.handleSavedStateCleared() }
        }
    }

    private func handleSavedStateCleared() {
        saveTask?.cancel()
        saveTask = nil
        identity = nil
    }

    public convenience init(
        url: URL,
        settings: AppSettings = .shared,
        savedState: SavedDocumentStateStore? = nil
    ) {
        self.init(fileURL: url, settings: settings, savedState: savedState)
    }

    // MARK: Computed state

    public var isLoading: Bool { loadState == .loading }
    public var isReady: Bool { loadState == .ready }
    public var loadErrorMessage: String? { loadError?.message }
    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var isIndexVisible: Bool { !indexEntries.isEmpty }
    public var articleURL: URL? { renderRequest?.url }
    public var encodingChoices: [TextEncodingID] { TextEncodingID.allCases }
    public var searchHits: [BookSearchHit] { searchState.hits }
    public var searchProgress: Double? { searchState.progress }
    public var isSearchIndexing: Bool { searchState.isIndexing }
    public var resourceCacheByteCount: Int { resourceCache.totalBytes }
    public var resourceCacheEntryCount: Int { resourceCache.count }

    public var fallbackContentsNotice: String? {
        guard isShowingFallbackContents else { return nil }
        if contents.isEmpty {
            return L10n.string("No readable topics were found in this book.")
        }
        return L10n.string("The book's contents could not be read. Showing a list of topics instead.")
    }

    /// Window title combining the current topic and the book title.
    public var windowTitle: String {
        guard !currentPageTitle.isEmpty, currentPageTitle != bookTitle else { return displayTitle }
        return "\(currentPageTitle) — \(displayTitle)"
    }

    /// Effective encoding values for the View → Text Encoding menu.
    public var encodingState: ReaderEncodingState {
        let documentSelection = documentEncoding
        let navigationSelection = navigationEncoding
        let effectiveNavigation = EncodingSelectionPolicy.effectiveNavigationSelection(
            navigation: navigationSelection, document: documentSelection)

        let documentResolved: TextEncodingID?
        if documentSelection == .automatic {
            documentResolved = currentPageActualEncoding
        } else {
            documentResolved = documentSelection
        }

        let navigationResolved: TextEncodingID?
        let isNavigationMixed: Bool
        if effectiveNavigation != .automatic {
            navigationResolved = effectiveNavigation
            isNavigationMixed = false
        } else if navigationEncodings.count > 1 {
            navigationResolved = nil
            isNavigationMixed = true
        } else {
            navigationResolved = navigationEncodings.first
            isNavigationMixed = false
        }

        let automaticName = L10n.string(TextEncodingID.automatic.localizationKey)
        let documentText: String
        if documentSelection == .automatic {
            if let resolved = documentResolved {
                documentText = L10n.string("Automatic (%@)", resolved.englishDisplayName)
            } else {
                documentText = automaticName
            }
        } else {
            documentText = L10n.string(documentSelection.localizationKey)
        }

        let navigationText: String
        if navigationSelection == .automatic {
            if isNavigationMixed {
                navigationText = L10n.string("Mixed")
            } else if let resolved = navigationResolved {
                navigationText = L10n.string("Automatic (%@)", resolved.englishDisplayName)
            } else {
                navigationText = automaticName
            }
        } else {
            navigationText = L10n.string(navigationSelection.localizationKey)
        }

        return ReaderEncodingState(
            documentSelection: documentSelection,
            navigationSelection: navigationSelection,
            documentResolved: documentResolved,
            currentPageActualEncoding: currentPageActualEncoding,
            navigationResolved: navigationResolved,
            isNavigationMixed: isNavigationMixed,
            documentEffectiveText: documentText,
            navigationEffectiveText: navigationText,
            currentPageActualText: currentPageActualEncoding?.englishDisplayName
        )
    }

    // MARK: Load lifecycle

    /// Opens the archive and builds the initial state. Idempotent; safe to call from `.task`.
    public func load() async {
        if loadState == .ready { return }
        if isClosed { return }
        if let task = loadTask {
            await task.value
            return
        }
        if case .failed = loadState { resetForRetry() }
        loadState = .loading
        loadError = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad()
        }
        loadTask = task
        await task.value
        if loadTask == task { loadTask = nil }
    }

    /// Retries a failed open (or a file that changed) from scratch.
    public func retryLoad() async {
        guard !isClosed else { return }
        if loadTask != nil { await load(); return }
        if loadState == .ready { return }
        if case .failed = loadState { resetForRetry() }
        await load()
    }

    private func resetForRetry() {
        archive = nil
        archiveMetadata = nil
        detector = nil
        webResolver = nil
        normalMembers = []
        searchableMembers = []
        navigationSnapshot = nil
        contents = []
        indexEntries = []
        isShowingFallbackContents = false
        selectedNodeID = nil
        expandedNodeIDs = []
        homeTarget = nil
        currentTarget = nil
        currentFragment = nil
        currentHeading = nil
        currentPageTitle = ""
        currentScrollOffset = 0
        missingTopic = nil
        navigationError = nil
        externalURLRequest = nil
        backStack = []
        forwardStack = []
        renderRequest = nil
        scrollRequest = nil
        identity = nil
        loadError = nil
        loadState = .idle
        documentEncoding = .automatic
        navigationEncoding = .automatic
        currentPageActualEncoding = nil
        navigationEncodings = []
        pageLoadGeneration = 0
        documentContentGeneration = 0
        renderedDocumentSelection = nil
        resourceCache.removeAll()
        resetSearchForEncodingChange()
        isSearchActive = false
        searchQuery = ""
    }

    /// Cancels pending work, flushes saved reading state and releases the archive.
    public func close() async {
        guard !isClosed else { return }
        loadTask?.cancel()
        pageTask?.cancel()
        saveTask?.cancel()
        saveTask = nil
        rebuildSerial += 1
        pageSerial += 1
        cancelSearchWork(resetIndex: false)
        persistStateNow()
        isClosed = true
        if let archive {
            archive.cancelPendingOperations()
            await archive.close()
        }
        archive = nil
        detector = nil
        webResolver = nil
        resourceCache.removeAll()
        if loadState == .loading { loadState = .idle }
        if let savedStateObserver {
            NotificationCenter.default.removeObserver(savedStateObserver)
            self.savedStateObserver = nil
        }
    }

    private func performLoad() async {
        guard !isClosed, !Task.isCancelled else { return }
        loadState = .loading
        loadError = nil

        guard fileURL.isFileURL else {
            await failLoad(.unsupportedURL)
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            await failLoad(.fileNotFound)
            return
        }
        let beforeStamp = Self.fileStamp(of: fileURL)
        guard let revision = await Self.fileRevision(of: fileURL) else {
            await failLoad(.fileNotFound)
            return
        }
        if Task.isCancelled || isClosed { return }

        let archive: CHMArchive
        do {
            archive = try await CHMArchive.open(at: fileURL)
        } catch {
            if Task.isCancelled || isClosed { return }
            await failLoad(ReaderPagePipeline.mapArchiveError(error, path: nil))
            return
        }
        if Task.isCancelled || isClosed {
            await archive.close()
            return
        }

        let metadata: CHMArchiveMetadata
        let members: [CHMArchiveMember]
        do {
            metadata = try await archive.metadata()
            members = try await archive.members()
        } catch {
            await archive.close()
            if Task.isCancelled || isClosed { return }
            await failLoad(ReaderPagePipeline.mapArchiveError(error, path: nil))
            return
        }
        if Task.isCancelled || isClosed {
            await archive.close()
            return
        }
        let afterStamp = Self.fileStamp(of: fileURL)
        if let beforeStamp, let afterStamp, beforeStamp != afterStamp {
            await archive.close()
            await failLoad(.fileChanged)
            return
        }

        self.archive = archive
        self.archiveMetadata = metadata
        let identity = DocumentIdentity(fileURL: fileURL, revision: "sha256:\(revision)")
        self.identity = identity
        savedState.invalidateStaleRevisions(for: identity)
        let record = savedState.state(for: identity)

        // Restore manual encoding overrides only when persistence is enabled.
        if settings.rememberEncodingOverrides, let record {
            if let raw = record.documentEncodingID,
               let encoding = TextEncodingID(rawValue: raw), encoding.isConcrete {
                documentEncoding = encoding
            } else {
                documentEncoding = .automatic
            }
            if let raw = record.navigationEncodingID,
               let encoding = TextEncodingID(rawValue: raw), encoding.isConcrete {
                navigationEncoding = encoding
            } else {
                navigationEncoding = .automatic
            }
        } else {
            documentEncoding = .automatic
            navigationEncoding = .automatic
        }

        let normal = members.filter { $0.isNormal && !$0.isDirectory }
        normalMembers = normal
        let htmlMembers = normal
            .filter { ArchivePath.isPageLike($0.path) }
            .sorted { ArchivePath.stableOrder($0.path, $1.path) }
        searchableMembers = htmlMembers

        // Hints are derived from the archive header and /#SYSTEM only.
        let naiveDefault = metadata.defaultTopic.flatMap { ArchivePath.normalize($0)?.path }
        let hints = EncodingHints(
            systemLocale: metadata.systemLocaleID.map(UInt32.init),
            archiveLanguageID: metadata.archiveLocaleID.map(UInt32.init),
            defaultTopicPath: naiveDefault,
            sitemapPath: metadata.sitemapPath,
            indexPath: metadata.indexPath
        )
        let homeCandidate = Self.resolveExistingMember(naiveDefault, among: normal) ?? htmlMembers.first?.path

        // Sampling: home page first, then up to seven additional topics in stable path order,
        // at most 64 KiB per resource.
        var samplePaths: [String] = []
        if let homeCandidate,
           let homeMember = normal.first(where: { $0.path == homeCandidate }),
           ArchivePath.isPageLike(homeMember.path) {
            samplePaths.append(homeMember.path)
        }
        for member in htmlMembers where samplePaths.count < 8 && !samplePaths.contains(member.path) {
            samplePaths.append(member.path)
        }
        var samples: [EncodingSample] = []
        let sampleLimit = 64 * 1024
        for path in samplePaths {
            if Task.isCancelled || isClosed {
                await archive.close()
                return
            }
            guard let raw = try? await archive.read(path) else { continue }
            samples.append(EncodingSample(
                path: path,
                data: Data(raw.prefix(sampleLimit)),
                kind: .htmlTopic
            ))
        }
        if Task.isCancelled || isClosed {
            await archive.close()
            return
        }
        let detector = TextEncodingDetector(samples: samples, hints: hints)
        self.detector = detector

        let decodedDefault = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.defaultTopicCode,
            detector: detector, documentEncoding: documentEncoding)
        let decodedSitemap = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.contentsFileCode,
            detector: detector, documentEncoding: documentEncoding)
        let decodedIndex = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.indexFileCode,
            detector: detector, documentEncoding: documentEncoding)
        resolvedDefaultTopic = decodedDefault
        resolvedSitemapPath = decodedSitemap
        resolvedIndexPath = decodedIndex

        let resolverDefault = Self.resolveExistingMember(
            decodedDefault.flatMap { ArchivePath.normalize($0)?.path }, among: normal)
        let resolver = CHMURLResolver(
            documentID: documentID,
            archiveFileName: fileURL.lastPathComponent,
            members: normal.map(\.path),
            defaultTopic: resolverDefault
        )
        webResolver = resolver

        let snapshot = await ReaderNavigation.buildSnapshot(
            archive: archive,
            detector: detector,
            resolver: resolver,
            metadata: metadata,
            decodedDefaultTopic: decodedDefault,
            decodedSitemapPath: decodedSitemap,
            decodedIndexPath: decodedIndex,
            documentEncoding: documentEncoding,
            navigationEncoding: navigationEncoding,
            normalMembers: normal
        )
        guard !Task.isCancelled, !isClosed, self.archive === archive else {
            await archive.close()
            return
        }

        applySnapshot(snapshot)
        navigationGeneration += 1
        contentGeneration += 1
        documentContentGeneration += 1
        homeTarget = snapshot.homeTarget

        let filenameTitle = fileURL.deletingPathExtension().lastPathComponent
        let fallbackTitle = filenameTitle.isEmpty ? fileURL.lastPathComponent : filenameTitle
        let decodedTitle = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.titleCode,
            detector: detector, documentEncoding: documentEncoding)
        bookTitle = Self.nonEmpty(decodedTitle) ?? Self.nonEmpty(metadata.title) ?? fallbackTitle
        displayTitle = bookTitle

        // Restore position, expansion and scroll only when requested.
        let restorePosition = settings.restoreLastTopicAndScroll
        var expanded = Set<ReaderNodeID>()
        if restorePosition, let record {
            expanded = Set(record.expandedNodeIDs.filter { snapshot.allNodeIDs.contains($0) })
        }
        let savedTargetPath = (restorePosition ? record?.lastTopicTarget : nil)
            .flatMap { ArchivePath.normalize($0)?.path }
        let restoredTarget: String? = {
            guard let savedTargetPath else { return nil }
            if snapshot.nodeID(forTarget: savedTargetPath) != nil { return savedTargetPath }
            if let member = normal.first(where: { $0.path == savedTargetPath }),
               ArchivePath.isPageLike(member.path) {
                return savedTargetPath
            }
            return nil
        }()
        let initialTarget = restoredTarget ?? snapshot.homeTarget
        let initialFragment: String? = restoredTarget != nil ? Self.nonEmpty(record?.lastFragment) : nil
        let restoredScroll: Double = restoredTarget != nil ? max(0, record?.lastScrollOffset ?? 0) : 0

        currentTarget = initialTarget
        currentFragment = initialFragment
        currentScrollOffset = restoredScroll
        missingTopic = nil
        if let initialTarget {
            selectedNodeID = snapshot.nodeID(forTarget: initialTarget)
            if settings.revealCurrentTopic, let selected = selectedNodeID {
                expanded.formUnion(snapshot.ancestorIDs(of: selected))
            }
        } else {
            selectedNodeID = nil
        }
        expandedNodeIDs = expanded

        pageLoadGeneration += 1
        pageSerial += 1
        let serial = pageSerial
        if let initialTarget {
            let generation = pageLoadGeneration
            renderRequest = ArticleRenderRequest(
                generation: generation,
                url: renderURL(for: initialTarget, generation: generation),
                target: initialTarget,
                fragment: initialFragment
            )
            renderedDocumentSelection = documentEncoding
            scrollRequest = ScrollRequest(
                id: nextScrollRequestID(),
                generation: generation,
                target: initialTarget,
                fragment: initialFragment,
                offset: restoredScroll > 0 ? restoredScroll : nil
            )
            currentPageTitle = snapshot.treeTitlesByTarget[initialTarget]
                ?? Self.lastPathComponent(initialTarget)
            await resolveCurrentPage(target: initialTarget, expectedSerial: serial)
        } else {
            renderRequest = nil
            renderedDocumentSelection = nil
            scrollRequest = nil
            currentPageTitle = ""
        }
        guard !Task.isCancelled, !isClosed, self.archive === archive else { return }
        loadState = .ready
    }

    private func failLoad(_ error: ReaderDocumentError) async {
        if let archive { await archive.close() }
        archive = nil
        archiveMetadata = nil
        detector = nil
        webResolver = nil
        resourceCache.removeAll()
        contents = []
        indexEntries = []
        isShowingFallbackContents = false
        selectedNodeID = nil
        expandedNodeIDs = []
        homeTarget = nil
        currentTarget = nil
        currentFragment = nil
        currentHeading = nil
        currentPageTitle = ""
        currentScrollOffset = 0
        missingTopic = nil
        navigationError = nil
        externalURLRequest = nil
        backStack = []
        forwardStack = []
        renderRequest = nil
        renderedDocumentSelection = nil
        scrollRequest = nil
        currentPageActualEncoding = nil
        navigationEncodings = []
        identity = nil
        loadError = error
        loadState = .failed(error)
    }

    // MARK: Page resolution

    private func resolveCurrentPage(target: String, expectedSerial: Int) async {
        guard let archive, let detector else { return }
        let result = await ReaderPagePipeline.resolve(
            archive: archive,
            rawTarget: target,
            detector: detector,
            documentEncoding: documentEncoding
        )
        guard expectedSerial == pageSerial, currentTarget == target, !isClosed else { return }
        applyPageResolution(result, target: target)
    }

    private func applyPageResolution(_ result: ResolvedPage, target: String) {
        if let error = result.error {
            currentPageActualEncoding = nil
            currentHeading = nil
            missingTopic = ReaderMissingTopic(target: result.target, message: error.message)
            currentPageTitle = navigationSnapshot?.treeTitlesByTarget[target]
                ?? Self.lastPathComponent(target)
            return
        }
        missingTopic = nil
        currentPageActualEncoding = result.encoding
        currentHeading = Self.nonEmpty(result.heading)
        let fallback = navigationSnapshot?.treeTitlesByTarget[target]
            ?? Self.lastPathComponent(target)
        currentPageTitle = Self.nonEmpty(result.title)
            ?? Self.nonEmpty(result.heading)
            ?? fallback
    }

    private func applySnapshot(_ snapshot: NavigationSnapshot) {
        navigationSnapshot = snapshot
        contents = snapshot.contents
        indexEntries = snapshot.indexEntries
        isShowingFallbackContents = snapshot.isFallback
        navigationEncodings = snapshot.navigationEncodings
        retitleHistory(using: snapshot.treeTitlesByTarget)
    }

    private func retitleHistory(using titles: [String: String]) {
        for index in backStack.indices {
            if let path = ArchivePath.normalize(backStack[index].target)?.path,
               let title = Self.nonEmpty(titles[path]) {
                backStack[index].title = title
            }
        }
        for index in forwardStack.indices {
            if let path = ArchivePath.normalize(forwardStack[index].target)?.path,
               let title = Self.nonEmpty(titles[path]) {
                forwardStack[index].title = title
            }
        }
    }

    // MARK: Navigation

    public func isExpanded(_ nodeID: ReaderNodeID) -> Bool {
        expandedNodeIDs.contains(nodeID)
    }

    public func nodeID(forTarget target: String) -> ReaderNodeID? {
        navigationSnapshot?.nodeID(forTarget: target)
    }

    public func clearNavigationError() {
        navigationError = nil
    }

    public func clearExternalURLRequest() {
        externalURLRequest = nil
    }

    public func toggleExpansion(_ nodeID: ReaderNodeID) {
        guard isReady, let node = Self.findNode(nodeID, in: contents), node.isExpandable else { return }
        if expandedNodeIDs.contains(nodeID) {
            expandedNodeIDs.remove(nodeID)
        } else {
            expandedNodeIDs.insert(nodeID)
        }
        persistStateNow()
    }

    public func setExpanded(_ nodeID: ReaderNodeID, _ expanded: Bool) {
        guard isReady, let node = Self.findNode(nodeID, in: contents), node.isExpandable else { return }
        let changed: Bool
        if expanded {
            changed = expandedNodeIDs.insert(nodeID).inserted
        } else {
            changed = expandedNodeIDs.remove(nodeID) != nil
        }
        if changed { persistStateNow() }
    }

    /// Activates a contents entry: groups toggle, linked topics navigate.
    public func openNode(_ nodeID: ReaderNodeID) async {
        guard isReady, let node = Self.findNode(nodeID, in: contents) else { return }
        if node.isGroup || node.target == nil {
            toggleExpansion(nodeID)
            return
        }
        if let target = node.target {
            await navigate(
                to: target,
                fragment: node.fragment,
                fromUserLink: true,
                preferredNodeID: node.id
            )
        }
    }

    public func openIndexEntry(_ entry: ReaderIndexEntry) async {
        await navigate(to: entry.target, fromUserLink: true)
    }

    /// Navigates to an archive target. The target may be a canonical path, a raw Local
    /// value, or a same-book archive link; blocked links are reported in `navigationError`.
    public func navigate(to target: String, fragment: String? = nil, fromUserLink: Bool = false) async {
        await navigate(
            to: target,
            fragment: fragment,
            fromUserLink: fromUserLink,
            preferredNodeID: nil
        )
    }

    private func navigate(
        to target: String,
        fragment: String?,
        fromUserLink: Bool,
        preferredNodeID: ReaderNodeID?
    ) async {
        guard isReady, !isClosed, let resolver = webResolver else { return }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let path: String
        let resolvedFragment: String?
        switch resolver.resolve(href: trimmed, from: "/") {
        case .member(let reference):
            path = reference.member
            resolvedFragment = fragment ?? reference.fragment
        case .external(let url):
            externalURLRequest = url
            return
        case .blocked(.memberNotFound(let candidate)):
            path = candidate
            resolvedFragment = fragment ?? ArchivePath.fragment(of: trimmed)
        case .blocked(.ambiguousMember(let candidate, _)):
            path = candidate
            resolvedFragment = fragment ?? ArchivePath.fragment(of: trimmed)
        case .blocked(let reason):
            navigationError = Self.mapBlockReason(reason, path: trimmed)
            return
        }
        guard let normalized = ArchivePath.normalize(path)?.path else {
            navigationError = .blockedPath(trimmed)
            return
        }
        await performNavigation(
            to: normalized,
            fragment: Self.nonEmpty(resolvedFragment),
            fromUserLink: fromUserLink,
            preferredNodeID: preferredNodeID
        )
    }

    /// Navigates to a `chim://` request URL or a raw relative/archive link.
    public func navigate(to url: URL, fromUserLink: Bool = true) async {
        guard isReady, !isClosed else { return }
        if url.scheme?.lowercased() == "chim" {
            guard let resolver = webResolver else { return }
            switch resolver.resolveRequestURL(url) {
            case .member(let member):
                await navigate(to: member, fragment: Self.decodedFragment(of: url), fromUserLink: fromUserLink)
            case .missing(let candidate):
                await navigate(to: candidate, fragment: Self.decodedFragment(of: url), fromUserLink: fromUserLink)
            case .blocked(let reason):
                if case .memberNotFound(let path) = reason {
                    await navigate(to: path, fragment: Self.decodedFragment(of: url), fromUserLink: fromUserLink)
                } else {
                    navigationError = Self.mapBlockReason(reason, path: url.absoluteString)
                }
            }
            return
        }
        await navigate(toLink: url.absoluteString, fromUserLink: fromUserLink)
    }

    /// Resolves an href relative to the current topic and navigates to it.
    public func navigate(toLink href: String, fromUserLink: Bool = true) async {
        guard isReady, !isClosed, let resolver = webResolver else { return }
        let current = currentTarget ?? "/"
        switch resolver.resolve(href: href, from: current) {
        case .member(let reference):
            await navigate(to: reference.member, fragment: reference.fragment, fromUserLink: fromUserLink)
        case .external(let url):
            externalURLRequest = url
        case .blocked(.memberNotFound(let candidate)):
            await navigate(to: candidate, fragment: ArchivePath.fragment(of: href), fromUserLink: fromUserLink)
        case .blocked(.ambiguousMember(let candidate, _)):
            await navigate(to: candidate, fragment: ArchivePath.fragment(of: href), fromUserLink: fromUserLink)
        case .blocked(let reason):
            navigationError = Self.mapBlockReason(reason, path: href)
        }
    }

    private func performNavigation(
        to path: String,
        fragment: String?,
        fromUserLink: Bool,
        preferredNodeID: ReaderNodeID? = nil
    ) async {
        guard isReady, !isClosed else { return }
        navigationError = nil
        let targetFragment = Self.nonEmpty(fragment)

        if path == currentTarget {
            // Clicking another TOC entry that shares the current target still selects
            // the clicked node (duplicate labels/targets are legal in CHM sitemaps).
            if let preferredNodeID, let snapshot = navigationSnapshot {
                let resolved = Self.resolvedSelection(
                    preferring: preferredNodeID, for: path, in: snapshot.contents)
                if let resolved, resolved != selectedNodeID {
                    selectedNodeID = resolved
                    if settings.revealCurrentTopic {
                        expandedNodeIDs.formUnion(snapshot.ancestorIDs(of: resolved))
                    }
                    persistStateNow()
                }
            }
            if targetFragment != currentFragment {
                currentFragment = targetFragment
                scheduleScrollRequest(fragment: targetFragment, offset: nil)
                persistStateNow()
            }
            return
        }

        if let current = currentTarget {
            backStack.append(HistoryEntry(
                target: current,
                fragment: currentFragment,
                title: currentPageTitle,
                scrollOffset: currentScrollOffset,
                nodeID: selectedNodeID
            ))
            forwardStack.removeAll()
        }
        currentTarget = path
        currentFragment = targetFragment
        currentScrollOffset = 0
        missingTopic = nil
        currentHeading = nil
        currentPageActualEncoding = nil
        if let snapshot = navigationSnapshot {
            selectedNodeID = Self.resolvedSelection(
                preferring: preferredNodeID, for: path, in: snapshot.contents)
            if settings.revealCurrentTopic, let selected = selectedNodeID {
                expandedNodeIDs.formUnion(snapshot.ancestorIDs(of: selected))
            }
        } else {
            selectedNodeID = nil
        }

        pageSerial += 1
        let serial = pageSerial
        pageLoadGeneration += 1
        let generation = pageLoadGeneration
        renderRequest = ArticleRenderRequest(
            generation: generation,
            url: renderURL(for: path, generation: generation),
            target: path,
            fragment: targetFragment
        )
        renderedDocumentSelection = documentEncoding
        scheduleScrollRequest(fragment: targetFragment, offset: nil)
        currentPageTitle = navigationSnapshot?.treeTitlesByTarget[path]
            ?? Self.lastPathComponent(path)
        persistStateNow()
        await resolveCurrentPage(target: path, expectedSerial: serial)
    }

    public func goBack() async {
        guard isReady, !isClosed, let entry = backStack.popLast() else { return }
        if let current = currentTarget {
            forwardStack.append(HistoryEntry(
                target: current,
                fragment: currentFragment,
                title: currentPageTitle,
                scrollOffset: currentScrollOffset,
                nodeID: selectedNodeID
            ))
        }
        await restoreHistoryEntry(entry)
    }

    public func goForward() async {
        guard isReady, !isClosed, let entry = forwardStack.popLast() else { return }
        if let current = currentTarget {
            backStack.append(HistoryEntry(
                target: current,
                fragment: currentFragment,
                title: currentPageTitle,
                scrollOffset: currentScrollOffset,
                nodeID: selectedNodeID
            ))
        }
        await restoreHistoryEntry(entry)
    }

    private func restoreHistoryEntry(_ entry: HistoryEntry) async {
        navigationError = nil
        currentTarget = entry.target
        currentFragment = entry.fragment
        currentScrollOffset = max(0, entry.scrollOffset)
        missingTopic = nil
        currentHeading = nil
        currentPageActualEncoding = nil
        if let snapshot = navigationSnapshot {
            selectedNodeID = Self.resolvedSelection(
                preferring: entry.nodeID, for: entry.target, in: snapshot.contents)
            if settings.revealCurrentTopic, let selected = selectedNodeID {
                expandedNodeIDs.formUnion(snapshot.ancestorIDs(of: selected))
            }
        } else {
            selectedNodeID = nil
        }

        pageSerial += 1
        let serial = pageSerial
        pageLoadGeneration += 1
        let generation = pageLoadGeneration
        renderRequest = ArticleRenderRequest(
            generation: generation,
            url: renderURL(for: entry.target, generation: generation),
            target: entry.target,
            fragment: entry.fragment
        )
        renderedDocumentSelection = documentEncoding
        scheduleScrollRequest(
            fragment: entry.fragment,
            offset: entry.scrollOffset > 0 ? entry.scrollOffset : nil
        )
        currentPageTitle = Self.nonEmpty(entry.title)
            ?? navigationSnapshot?.treeTitlesByTarget[entry.target]
            ?? Self.lastPathComponent(entry.target)
        persistStateNow()
        await resolveCurrentPage(target: entry.target, expectedSerial: serial)
    }

    public func goHome() async {
        guard isReady, !isClosed, let home = homeTarget else { return }
        if currentTarget == home {
            if currentFragment != nil || currentScrollOffset > 0 {
                currentFragment = nil
                currentScrollOffset = 0
                scheduleScrollRequest(fragment: nil, offset: nil)
                persistStateNow()
            }
            return
        }
        await navigate(to: home, fragment: nil, fromUserLink: false)
    }

    // MARK: Scroll restoration

    public func clearScrollRequest(id: Int) {
        if scrollRequest?.id == id {
            scrollRequest = nil
        }
    }

    /// Reports the article view's current vertical scroll offset. Persistence is debounced.
    public func updateScrollOffset(_ offset: Double) {
        guard isReady, !isClosed else { return }
        let value = offset.isFinite ? max(0, offset) : 0
        currentScrollOffset = value
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.persistStateNow()
        }
    }

    private func scheduleScrollRequest(fragment: String?, offset: Double?) {
        scrollRequestSerial += 1
        scrollRequest = ScrollRequest(
            id: scrollRequestSerial,
            generation: pageLoadGeneration,
            target: currentTarget ?? "",
            fragment: fragment,
            offset: offset
        )
    }

    private func nextScrollRequestID() -> Int {
        scrollRequestSerial += 1
        return scrollRequestSerial
    }

    // MARK: Encoding

    /// Changes the Document control. Manual selection always wins over declarations and
    /// archive hints. Pages, tree/index labels, history titles and search are rebuilt;
    /// target, fragment, scroll, expansion and selection are preserved.
    public func setDocumentEncoding(_ selection: TextEncodingID) async {
        guard isReady, !isClosed, selection != documentEncoding else { return }
        documentEncoding = selection
        persistStateNow()
        await applyEncodingChange(documentChanged: true)
    }

    /// Changes the Contents & Index control. Page content is never reloaded.
    public func setNavigationEncoding(_ selection: TextEncodingID) async {
        guard isReady, !isClosed, selection != navigationEncoding else { return }
        navigationEncoding = selection
        persistStateNow()
        await applyEncodingChange(documentChanged: false)
    }

    /// Clears both overrides and reruns detection from the original bytes.
    public func resetEncodings() async {
        guard isReady, !isClosed else { return }
        let documentChanged = documentEncoding != .automatic
        documentEncoding = .automatic
        navigationEncoding = .automatic
        persistStateNow()
        await applyEncodingChange(documentChanged: documentChanged)
    }

    private func applyEncodingChange(documentChanged: Bool) async {
        guard isReady, !isClosed,
              let archive, let detector, let metadata = archiveMetadata else { return }
        rebuildSerial += 1
        let serial = rebuildSerial
        contentGeneration += 1
        if documentChanged {
            documentContentGeneration += 1
            resourceCache.removeAll()
        }

        // Invalidate all search/index work for the previous encoding.
        let shouldRestartSearch = isSearchActive && !BookSearchMatcher.normalizeQuery(searchQuery).isEmpty
        let savedSearchQuery = searchQuery
        resetSearchForEncodingChange()
        // A newer search session (edited, cancelled or cleared while this rebuild
        // is suspended) must not be overwritten when the rebuild finishes.
        let searchTokenAfterReset = searchSession
        if shouldRestartSearch {
            searchState = .indexing(progress: 0, hits: [])
        }

        let documentSelection = documentEncoding
        let navigationSelection = navigationEncoding
        let decodedDefault = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.defaultTopicCode,
            detector: detector, documentEncoding: documentSelection)
        let decodedSitemap = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.contentsFileCode,
            detector: detector, documentEncoding: documentSelection)
        let decodedIndex = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.indexFileCode,
            detector: detector, documentEncoding: documentSelection)

        let resolverDefault = Self.resolveExistingMember(
            decodedDefault.flatMap { ArchivePath.normalize($0)?.path }, among: normalMembers)
        let resolver = CHMURLResolver(
            documentID: documentID,
            archiveFileName: fileURL.lastPathComponent,
            members: normalMembers.map(\.path),
            defaultTopic: resolverDefault ?? webResolver?.defaultTopic
        )
        let snapshot = await ReaderNavigation.buildSnapshot(
            archive: archive,
            detector: detector,
            resolver: resolver,
            metadata: metadata,
            decodedDefaultTopic: decodedDefault,
            decodedSitemapPath: decodedSitemap,
            decodedIndexPath: decodedIndex,
            documentEncoding: documentSelection,
            navigationEncoding: navigationSelection,
            normalMembers: normalMembers
        )
        guard !isClosed, serial == rebuildSerial, self.archive === archive else { return }

        resolvedDefaultTopic = decodedDefault
        resolvedSitemapPath = decodedSitemap
        resolvedIndexPath = decodedIndex
        webResolver = resolver
        applySnapshot(snapshot)
        navigationGeneration += 1
        homeTarget = snapshot.homeTarget

        if let target = currentTarget {
            selectedNodeID = Self.resolvedSelection(
                preferring: selectedNodeID, for: target, in: snapshot.contents)
        } else {
            selectedNodeID = nil
        }
        var expanded = expandedNodeIDs.filter { snapshot.allNodeIDs.contains($0) }
        if settings.revealCurrentTopic, let selected = selectedNodeID {
            expanded.formUnion(snapshot.ancestorIDs(of: selected))
        }
        expandedNodeIDs = expanded

        let filenameTitle = fileURL.deletingPathExtension().lastPathComponent
        let fallbackTitle = filenameTitle.isEmpty ? fileURL.lastPathComponent : filenameTitle
        let decodedTitle = ReaderNavigation.decodedMetadataString(
            metadata: metadata, code: CHMSystemRecord.titleCode,
            detector: detector, documentEncoding: documentSelection)
        bookTitle = Self.nonEmpty(decodedTitle) ?? Self.nonEmpty(metadata.title) ?? fallbackTitle
        displayTitle = bookTitle

        // Decide from the currently rendered page, not from the task-local
        // `documentChanged` flag: an overlapping navigation-control change may win
        // the rebuild race while the Document selection is the one that changed.
        let needsPageReload = renderedDocumentSelection != documentSelection
        if needsPageReload, let target = currentTarget {
            // Pages use the Document control: reload while preserving scroll and fragment.
            pageSerial += 1
            let pageToken = pageSerial
            pageLoadGeneration += 1
            let generation = pageLoadGeneration
            renderRequest = ArticleRenderRequest(
                generation: generation,
                url: renderURL(for: target, generation: generation),
                target: target,
                fragment: currentFragment
            )
            renderedDocumentSelection = documentSelection
            scheduleScrollRequest(
                fragment: currentFragment,
                offset: currentScrollOffset > 0 ? currentScrollOffset : nil
            )
            persistStateNow()
            await resolveCurrentPage(target: target, expectedSerial: pageToken)
            guard serial == rebuildSerial else { return }
        }
        // Navigation-only corrections leave pageLoadGeneration, renderRequest,
        // currentPageActualEncoding, currentPageTitle and currentHeading untouched.

        persistStateNow()
        let canRestartSearch = shouldRestartSearch
            && !isClosed
            && serial == rebuildSerial
            && searchSession == searchTokenAfterReset
            && isSearchActive
            && searchQuery == savedSearchQuery
        if canRestartSearch {
            restartSearchAfterEncodingChange(savedSearchQuery)
        }
    }

    private func restartSearchAfterEncodingChange(_ rawQuery: String) {
        searchQuery = rawQuery
        isSearchActive = true
        searchSession += 1
        let session = searchSession
        searchHitsCache = []
        searchState = .indexing(progress: 0, hits: [])
        prepareIndexGenerationIfNeeded()
        if indexComplete {
            scheduleFilterTask()
        } else {
            startIndexingIfNeeded()
        }
        _ = session
    }

    // MARK: Zoom

    public func setZoom(_ value: Double) {
        zoom = AppSettings.normalizedZoom(value)
    }

    public func zoomIn() {
        setZoom(zoom + AppSettings.defaultZoomStep)
    }

    public func zoomOut() {
        setZoom(zoom - AppSettings.defaultZoomStep)
    }

    public func resetZoom() {
        zoom = 1.0
    }

    // MARK: Full-book search

    /// Starts (or replaces) a full-book search. Returns when this query finishes,
    /// is cancelled, fails, or is superseded by a newer query.
    public func startSearch(_ query: String) async {
        guard isReady, !isClosed else { return }
        let normalized = BookSearchMatcher.normalizeQuery(query)
        if normalized.isEmpty {
            clearSearch()
            return
        }
        searchQuery = query
        isSearchActive = true

        searchSession += 1
        let session = searchSession
        resumeSearchWaiters(outside: session)
        filterTask?.cancel()
        filterTask = nil
        searchHitsCache = []

        prepareIndexGenerationIfNeeded()
        let indexReady = indexComplete
        searchState = .indexing(progress: indexReady ? 1 : indexProgress, hits: [])
        if indexReady {
            let articles = indexedArticles
            let hits = await Self.computeHitsOffMain(query: normalized, articles: articles)
            guard session == searchSession, isSearchActive, !isClosed, searchQuery == query else { return }
            searchHitsCache = hits
            searchState = .finished(hits: hits)
            resumeSearchWaiters(session: session)
            return
        }

        startIndexingIfNeeded()
        if indexComplete {
            scheduleFilterTask()
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if session != searchSession {
                continuation.resume()
            } else {
                searchWaiters.append((session: session, continuation: continuation))
            }
        }
    }

    /// Replaces the query, for example on each keystroke. Empty clears the search.
    public func updateSearchQuery(_ query: String) async {
        await startSearch(query)
    }

    /// Cancels the running search and index build; partial hits stay visible.
    public func cancelSearch() {
        guard isReady, !isClosed else { return }
        isSearchActive = false
        searchSession += 1
        filterTask?.cancel()
        filterTask = nil
        indexTask?.cancel()
        indexTask = nil
        indexRunID += 1
        searchState = .cancelled(hits: searchHitsCache)
        resumeAllSearchWaiters()
    }

    /// Dismisses the search and releases the in-memory index.
    public func clearSearch() {
        isSearchActive = false
        searchQuery = ""
        searchSession += 1
        filterTask?.cancel()
        filterTask = nil
        indexTask?.cancel()
        indexTask = nil
        indexRunID += 1
        indexedArticles = []
        indexedTargets = []
        indexedSinceLastFilter = 0
        indexGeneration = -1
        indexComplete = false
        indexProgress = 0
        searchHitsCache = []
        searchState = .idle
        resumeAllSearchWaiters()
    }

    /// Waits until the active search is no longer indexing (used by tests and commands).
    public func waitForSearchCompletion() async {
        guard isSearchActive, searchState.isIndexing else { return }
        let session = searchSession
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if session != searchSession || !searchState.isIndexing {
                continuation.resume()
            } else {
                searchWaiters.append((session: session, continuation: continuation))
            }
        }
    }

    public func openSearchHit(_ hit: BookSearchHit) async {
        await navigate(to: hit.target, fromUserLink: true)
    }

    private func resetSearchForEncodingChange() {
        searchSession += 1
        filterTask?.cancel()
        filterTask = nil
        indexTask?.cancel()
        indexTask = nil
        indexRunID += 1
        indexedArticles = []
        indexedTargets = []
        indexedSinceLastFilter = 0
        indexGeneration = -1
        indexComplete = false
        indexProgress = 0
        searchHitsCache = []
        searchState = .idle
        resumeAllSearchWaiters()
    }

    private func cancelSearchWork(resetIndex: Bool) {
        filterTask?.cancel()
        filterTask = nil
        indexTask?.cancel()
        indexTask = nil
        indexRunID += 1
        if resetIndex {
            indexedArticles = []
            indexedTargets = []
            indexedSinceLastFilter = 0
            indexGeneration = -1
            indexComplete = false
            indexProgress = 0
            searchHitsCache = []
        }
        resumeAllSearchWaiters()
    }

    private func prepareIndexGenerationIfNeeded() {
        if indexGeneration != contentGeneration {
            indexedArticles = []
            indexedTargets = []
            indexedSinceLastFilter = 0
            indexComplete = false
            indexProgress = 0
            indexGeneration = contentGeneration
        }
    }

    private func startIndexingIfNeeded() {
        guard isReady, !isClosed, let archive, let detector else { return }
        prepareIndexGenerationIfNeeded()
        if indexComplete { return }
        if let task = indexTask, !task.isCancelled { return }
        guard !searchableMembers.isEmpty else {
            indexComplete = true
            indexProgress = 1
            if isSearchActive, !searchQuery.isEmpty { scheduleFilterTask() }
            return
        }
        indexRunID += 1
        let runID = indexRunID
        let generation = contentGeneration
        let members = searchableMembers
        let documentSelection = documentEncoding
        let fallbackTitles = navigationSnapshot?.treeTitlesByTarget ?? [:]
        indexTask = Task { @MainActor [weak self] in
            await self?.runIndexing(
                generation: generation,
                runID: runID,
                documentEncoding: documentSelection,
                members: members,
                fallbackTitles: fallbackTitles,
                archive: archive,
                detector: detector
            )
        }
    }

    private func finishIndexRun(_ runID: Int) {
        if indexRunID == runID {
            indexTask = nil
        }
    }

    private func runIndexing(
        generation: Int,
        runID: Int,
        documentEncoding: TextEncodingID,
        members: [CHMArchiveMember],
        fallbackTitles: [String: String],
        archive: CHMArchive,
        detector: TextEncodingDetector
    ) async {
        let total = max(members.count, 1)
        for (offset, member) in members.enumerated() {
            if Task.isCancelled || isClosed || generation != contentGeneration {
                finishIndexRun(runID)
                return
            }
            if indexedTargets.contains(member.path) { continue }
            let article = await Self.indexArticle(
                member: member,
                archive: archive,
                detector: detector,
                documentEncoding: documentEncoding,
                fallbackTitle: fallbackTitles[member.path]
            )
            if Task.isCancelled || isClosed || generation != contentGeneration {
                finishIndexRun(runID)
                return
            }
            indexedTargets.insert(member.path)
            if let article {
                indexedArticles.append(article)
            }
            indexProgress = Double(offset + 1) / Double(total)
            indexedSinceLastFilter += 1
            if isSearchActive, !searchQuery.isEmpty,
               indexedSinceLastFilter >= 4 || offset == members.count - 1 {
                scheduleFilterTask()
            }
        }
        guard !Task.isCancelled, !isClosed, generation == contentGeneration else {
            finishIndexRun(runID)
            return
        }
        indexComplete = true
        indexProgress = 1
        finishIndexRun(runID)
        if isSearchActive, !searchQuery.isEmpty {
            scheduleFilterTask()
        }
    }

    private func scheduleFilterTask() {
        guard isReady, !isClosed, isSearchActive else { return }
        let normalized = BookSearchMatcher.normalizeQuery(searchQuery)
        guard !normalized.isEmpty else { return }
        filterTask?.cancel()
        let session = searchSession
        let generation = contentGeneration
        let rawQuery = searchQuery
        let articles = indexedArticles
        indexedSinceLastFilter = 0
        filterTask = Task { @MainActor [weak self] in
            let hits = await Self.computeHitsOffMain(query: normalized, articles: articles)
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            guard session == self.searchSession, generation == self.contentGeneration,
                  self.isSearchActive, self.searchQuery == rawQuery else { return }
            self.searchHitsCache = hits
            if self.indexComplete {
                self.searchState = .finished(hits: hits)
                self.resumeSearchWaiters(session: session)
            } else {
                self.searchState = .indexing(progress: self.indexProgress, hits: hits)
            }
        }
    }

    private func resumeSearchWaiters(session: Int) {
        var remaining: [(session: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var toResume: [CheckedContinuation<Void, Never>] = []
        for waiter in searchWaiters {
            if waiter.session == session {
                toResume.append(waiter.continuation)
            } else {
                remaining.append(waiter)
            }
        }
        searchWaiters = remaining
        for continuation in toResume { continuation.resume() }
    }

    private func resumeSearchWaiters(outside session: Int) {
        var remaining: [(session: Int, continuation: CheckedContinuation<Void, Never>)] = []
        var toResume: [CheckedContinuation<Void, Never>] = []
        for waiter in searchWaiters {
            if waiter.session != session {
                toResume.append(waiter.continuation)
            } else {
                remaining.append(waiter)
            }
        }
        searchWaiters = remaining
        for continuation in toResume { continuation.resume() }
    }

    private func resumeAllSearchWaiters() {
        let waiters = searchWaiters
        searchWaiters = []
        for waiter in waiters { waiter.continuation.resume() }
    }

    private nonisolated static func computeHitsOffMain(query: String, articles: [IndexedArticle]) async -> [BookSearchHit] {
        BookSearchMatcher.hits(query: query, in: articles)
    }

    private nonisolated static func indexArticle(
        member: CHMArchiveMember,
        archive: CHMArchive,
        detector: TextEncodingDetector,
        documentEncoding: TextEncodingID,
        fallbackTitle: String?
    ) async -> IndexedArticle? {
        if Task.isCancelled { return nil }
        guard let raw = try? await archive.read(member.path) else { return nil }
        if Task.isCancelled { return nil }
        let detection = detector.detectArticle(data: raw, path: member.path, override: documentEncoding)
        guard let transcoded = try? HTMLTranscoder.transcodeHTML(raw, detection: detection) else {
            return nil
        }
        let html = transcoded.text
        let title = HTMLTextExtraction.documentTitle(from: html)
            ?? HTMLTextExtraction.firstHeading(from: html)
            ?? fallbackTitle
            ?? member.path
        let visible = HTMLTextExtraction.visibleText(from: html)
        return IndexedArticle(target: member.path, title: title, visibleText: visible)
    }

    // MARK: Persistence

    private func persistStateNow() {
        saveTask?.cancel()
        saveTask = nil
        guard let identity else { return }
        let orderedExpanded = Self.flattenedNodeIDs(contents).filter { expandedNodeIDs.contains($0) }
        let target = currentTarget
        let fragment = currentFragment
        let scroll = currentScrollOffset
        let remember = settings.rememberEncodingOverrides
        let documentIDValue = documentEncoding.isConcrete ? documentEncoding.rawValue : nil
        let navigationIDValue = navigationEncoding.isConcrete ? navigationEncoding.rawValue : nil
        savedState.update(identity) { state in
            if let target {
                state.lastTopicTarget = target
                state.lastScrollOffset = scroll
            }
            state.lastFragment = fragment
            state.expandedNodeIDs = orderedExpanded
            state.documentEncodingID = remember ? documentIDValue : nil
            state.navigationEncodingID = remember ? navigationIDValue : nil
        }
    }

    // MARK: Helpers

    private func renderURL(for target: String, generation: Int) -> URL {
        let encoded = target
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { Self.encodePathComponent(String($0)) }
            .joined(separator: "/")
        return URL(string: "chim://\(documentID)/\(encoded)?g=\(generation)") ?? baseURL
    }

    private static let pathComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encodePathComponent(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: pathComponentAllowed) ?? component
    }

    private static func decodedFragment(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let encoded = components.percentEncodedFragment else { return nil }
        return encoded.removingPercentEncoding ?? components.fragment
    }

    private static func mapBlockReason(_ reason: CHMURLBlockReason, path: String) -> ReaderDocumentError {
        switch reason {
        case .memberNotFound, .noDefaultTopic:
            return .missingTopic(path)
        case .ambiguousMember:
            return .ambiguousPath(path)
        default:
            return .blockedPath(path)
        }
    }

    private struct FileStamp: Equatable {
        let size: UInt64
        let modificationTime: TimeInterval
        let fileNumber: UInt64
    }

    private static func fileStamp(of url: URL) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileStamp(size: size, modificationTime: modified, fileNumber: number)
    }

    /// SHA-256 content revision, computed off the main actor in streaming chunks.
    private nonisolated static func fileRevision(of url: URL) async -> String? {
        var hasher = SHA256()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                if Task.isCancelled { return nil }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func resolveExistingMember(_ path: String?, among members: [CHMArchiveMember]) -> String? {
        guard let path else { return nil }
        if let exact = members.first(where: { $0.path == path }) { return exact.path }
        let folded = path.lowercased()
        let matches = members.filter { $0.path.lowercased() == folded }
        return matches.count == 1 ? matches[0].path : nil
    }

    private static func findNode(_ nodeID: ReaderNodeID, in nodes: [ReaderNode]) -> ReaderNode? {
        for node in nodes {
            if node.id == nodeID { return node }
            if let found = findNode(nodeID, in: node.children) { return found }
        }
        return nil
    }

    /// Keeps a clicked/history node selected when several nodes share one target.
    private static func resolvedSelection(
        preferring preferred: ReaderNodeID?,
        for path: String,
        in nodes: [ReaderNode]
    ) -> ReaderNodeID? {
        if let preferred, let node = findNode(preferred, in: nodes),
           let target = node.target,
           ArchivePath.normalize(target)?.path == path {
            return preferred
        }
        return ReaderNavigation.nodeID(forTarget: path, in: nodes)
    }

    private static func flattenedNodeIDs(_ nodes: [ReaderNode]) -> [ReaderNodeID] {
        var result: [ReaderNodeID] = []
        func visit(_ list: [ReaderNode]) {
            for node in list {
                result.append(node.id)
                visit(node.children)
            }
        }
        visit(nodes)
        return result
    }

    private static func lastPathComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
