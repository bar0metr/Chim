import AppKit
import SwiftUI

/// Switches between the welcome, loading, failure and reading states.
struct ReaderWindowContent: View {
    let coordinator: ReaderWindowCoordinator

    var body: some View {
        Group {
            switch coordinator.phase {
            case .welcome:
                WelcomeView(coordinator: coordinator)
            case .opening:
                OpeningView()
            case .failed:
                if let failure = coordinator.openFailure {
                    OpenFailureView(coordinator: coordinator, failure: failure)
                } else {
                    OpeningView()
                }
            case .ready:
                if let model = coordinator.document {
                    ReaderSplitView(coordinator: coordinator, model: model)
                } else {
                    OpeningView()
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: { $0.isFileURL }) else { return false }
            ReaderWindowRouter.shared.route(urls: urls)
            return true
        }
    }
}

// MARK: - Welcome

/// Clean empty window: one Open CHM button and a drop target.
struct WelcomeView: View {
    let coordinator: ReaderWindowCoordinator
    @State private var isTargeted = false

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.system(size: 46, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text(L10n.string("Open a CHM file"))
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text(L10n.string("Drag a CHM file here, or choose Open CHM."))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    coordinator.openFromThisWindow()
                } label: {
                    Text(L10n.string("Open CHM…"))
                        .frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 6)
                .accessibilityIdentifier("welcome.openButton")
                .accessibilityHint(L10n.string("Choose a CHM file to read."))
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 34)
            .frame(maxWidth: 460)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(isTargeted ? 0.95 : 0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        isTargeted ? Color.accentColor : Color.primary.opacity(0.1),
                        style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: isTargeted ? [] : [6, 5]))
            )
            .animation(.easeOut(duration: 0.12), value: isTargeted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: { $0.isFileURL }) else { return false }
            ReaderWindowRouter.shared.route(urls: urls)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Drop a CHM file to open it"))
        .accessibilityIdentifier("welcome.view")
    }
}

// MARK: - Opening and failure

struct OpeningView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text(L10n.string("Opening…"))
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.string("Opening…"))
        .accessibilityIdentifier("opening.view")
    }
}

struct OpenFailureView: View {
    let coordinator: ReaderWindowCoordinator
    let failure: OpenFailure

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(failure.title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("openFailure.title")

            Text(failure.message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("openFailure.message")

            HStack(spacing: 10) {
                if failure.canRetry {
                    Button(L10n.string("Try Again")) {
                        coordinator.retryOpen()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("openFailure.retryButton")

                    Button(L10n.string("Open CHM…")) {
                        coordinator.openFromThisWindow()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("openFailure.openButton")
                } else {
                    Button(L10n.string("Open CHM…")) {
                        coordinator.openFromThisWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("openFailure.openButton")
                }
            }
            .padding(.top, 6)
        }
        .padding(36)
        .frame(maxWidth: 500)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openFailure.view")
    }
}

// MARK: - Reading split view

struct ReaderSplitView: View {
    let coordinator: ReaderWindowCoordinator
    let model: ReaderDocumentModel

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { coordinator.sidebarVisible ? .all : .detailOnly },
            set: { newValue in coordinator.setSidebarVisible(newValue != .detailOnly) })
    }

    var body: some View {
        // Re-evaluate the toolbar labels and tooltips in place when the
        // interface language changes.
        let _ = LanguageStore.shared.language
        NavigationSplitView(columnVisibility: columnVisibility) {
            SidebarContainerView(coordinator: coordinator, model: model)
                // A 260pt minimum makes the first layout land on the specified
                // 260pt sidebar even when the split view appears after the
                // window was already shown (reader replacing welcome).
                .navigationSplitViewColumnWidth(min: 260, ideal: 260, max: 380)
        } detail: {
            ArticlePaneView(coordinator: coordinator, model: model)
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        // Keep this on the split view: placing it on sidebar content drops
        // the column-width preference on macOS 27.
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            toolbarContent
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                coordinator.toggleSidebar()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help(L10n.string(coordinator.sidebarVisible ? "Hide Sidebar" : "Show Sidebar"))
            .accessibilityLabel(L10n.string("Toggle Sidebar"))
            .accessibilityIdentifier("toolbar.sidebarToggle")
        }

        ToolbarItemGroup(placement: .navigation) {
            Button {
                coordinator.goBack()
            } label: {
                Image(systemName: "chevron.backward")
            }
            .disabled(!model.canGoBack)
            .help(L10n.string("Back"))
            .accessibilityLabel(L10n.string("Back"))
            .accessibilityIdentifier("toolbar.back")

            Button {
                coordinator.goForward()
            } label: {
                Image(systemName: "chevron.forward")
            }
            .disabled(!model.canGoForward)
            .help(L10n.string("Forward"))
            .accessibilityLabel(L10n.string("Forward"))
            .accessibilityIdentifier("toolbar.forward")

            Button {
                coordinator.goHome()
            } label: {
                Image(systemName: "house")
            }
            .help(L10n.string("Home"))
            .accessibilityLabel(L10n.string("Home"))
            .accessibilityIdentifier("toolbar.home")
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                coordinator.toggleBookSearch()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .help(L10n.string("Search in Book"))
            .accessibilityLabel(L10n.string("Search in Book"))
            .accessibilityIdentifier("toolbar.search")
        }
    }
}

// MARK: - Article pane

/// Reading area: hardened WKWebView plus the floating find bar and notices.
struct ArticlePaneView: View {
    let coordinator: ReaderWindowCoordinator
    let model: ReaderDocumentModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ArticleContentView(coordinator: coordinator, model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if coordinator.isFindBarVisible {
                FindBarView(coordinator: coordinator)
                    .padding(.top, 10)
                    .padding(.trailing, 14)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let key = coordinator.articleNoticeKey {
                ArticleNoticeBanner(message: L10n.string(key)) {
                    coordinator.dismissArticleNotice()
                }
                .padding(.top, 10)
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: coordinator.isFindBarVisible)
        .animation(.easeOut(duration: 0.15), value: coordinator.articleNoticeKey)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hosts the web view for the current model render generation.
struct ArticleContentView: View {
    let coordinator: ReaderWindowCoordinator
    let model: ReaderDocumentModel

    var body: some View {
        Group {
            if let session = coordinator.webSession, let controller = coordinator.webController {
                ArticleWebView(
                    session: session,
                    controller: controller,
                    request: coordinator.webRequest(for: model.renderRequest))
                    .id(session.resolver.documentID)
                    .onChange(of: model.zoom) { _, _ in
                        coordinator.applyZoomToWeb()
                    }
                    .onChange(of: model.scrollRequest) { _, _ in
                        coordinator.applyScrollRequestIfNeeded()
                    }
                    .onChange(of: model.renderRequest) { _, _ in
                        // The next model-initiated load may carry a scroll
                        // request; the web view applies it after didFinish.
                        coordinator.dismissArticleNotice()
                    }
            } else {
                Color(nsColor: .textBackgroundColor)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("reader.article")
    }
}
