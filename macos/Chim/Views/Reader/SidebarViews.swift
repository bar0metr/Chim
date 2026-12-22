import AppKit
import SwiftUI

/// Sidebar column: the native outline or the full-book search panel.
struct SidebarContainerView: View {
    let coordinator: ReaderWindowCoordinator
    let model: ReaderDocumentModel

    var body: some View {
        Group {
            switch coordinator.sidebarMode {
            case .outline:
                OutlineSidebarView(coordinator: coordinator, model: model)
            case .search:
                BookSearchPanel(coordinator: coordinator, model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Contents (and optional Index) in a native AppKit outline.
struct OutlineSidebarView: View {
    let coordinator: ReaderWindowCoordinator
    let model: ReaderDocumentModel

    var body: some View {
        let snapshot = SidebarSnapshot(model: model, coordinator: coordinator)
        VStack(alignment: .leading, spacing: 0) {
            SidebarOutlineRepresentable(snapshot: snapshot, coordinator: coordinator)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let notice = model.fallbackContentsNotice, !notice.isEmpty {
                Divider()
                Text(verbatim: notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("sidebar.fallbackNotice")
            }
        }
    }
}

/// Full-book search field, progress/status and partial results.
struct BookSearchPanel: View {
    let coordinator: ReaderWindowCoordinator
    let model: ReaderDocumentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NativeSearchField(
                text: Binding(
                    get: { coordinator.searchFieldText },
                    set: { coordinator.searchQueryChanged($0) }),
                placeholder: L10n.string("Search this book"),
                focusToken: coordinator.searchFocusToken,
                onSubmit: {},
                onCancel: { coordinator.endBookSearch() })
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .accessibilityLabel(L10n.string("Search this book"))
                .accessibilityIdentifier("sidebar.searchField")

            statusView
                .padding(.horizontal, 14)
                .padding(.bottom, 8)

            Divider()

            resultsList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Search Results"))
        .accessibilityIdentifier("sidebar.searchPanel")
    }

    @ViewBuilder
    private var statusView: some View {
        let query = coordinator.searchFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            Text(L10n.string("Search titles and text in this book."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("sidebar.searchHint")
        } else {
            switch model.searchState {
            case .idle:
                Text(L10n.string("Searching…"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .indexing(let progress, let hits):
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: min(max(progress, 0), 1))
                        .progressViewStyle(.linear)
                        .accessibilityLabel(L10n.string("Indexing…"))
                        .accessibilityValue(L10n.string("Indexing… %ld%%", Int((min(max(progress, 0), 1) * 100).rounded())))
                    HStack(spacing: 8) {
                        Text(L10n.string("Indexing… %ld%%", Int((min(max(progress, 0), 1) * 100).rounded())))
                        Spacer(minLength: 0)
                        if !hits.isEmpty {
                            Text(L10n.string("Partial results: %ld", hits.count))
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sidebar.searchProgress")
            case .finished(let hits):
                if hits.isEmpty {
                    statusLabel(L10n.string("No matches found"))
                } else {
                    statusLabel(L10n.string("Found: %ld", hits.count))
                }
            case .cancelled(let hits):
                if hits.isEmpty {
                    statusLabel(L10n.string("Searching…"))
                } else {
                    statusLabel(L10n.string("Partial results: %ld", hits.count))
                }
            case .failed(let hits, let message):
                VStack(alignment: .leading, spacing: 3) {
                    statusLabel(L10n.string("Search failed"))
                    if !hits.isEmpty {
                        statusLabel(L10n.string("Partial results: %ld", hits.count))
                    }
                    if !message.isEmpty {
                        Text(verbatim: message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func statusLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("sidebar.searchStatus")
    }

    @ViewBuilder
    private var resultsList: some View {
        let hits = model.searchState.hits
        if hits.isEmpty {
            Spacer(minLength: 0)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(hits) { hit in
                        SearchResultRow(hit: hit) {
                            coordinator.openSearchHit(hit)
                        }
                        .onExitCommand {
                            coordinator.endBookSearch()
                        }
                        .accessibilityIdentifier("sidebar.searchResult")
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("sidebar.searchResults")
        }
    }
}

/// One search hit: highlighted title, optional highlighted context snippet.
private struct SearchResultRow: View {
    let hit: BookSearchHit
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let snippetText {
                    Text(snippetText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.07 : 0))
                    .padding(.horizontal, 5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(hit.title)
        .accessibilityLabel(Text(verbatim: accessibilityText))
    }

    private var accessibilityText: String {
        if let snippet = snippetPlainText, !snippet.isEmpty {
            return "\(hit.title) — \(snippet)"
        }
        return hit.title
    }

    private var snippetPlainText: String? {
        guard !hit.matchedInTitle, !hit.snippet.isEmpty, hit.snippet != hit.title else { return nil }
        return hit.snippet
    }

    private var titleText: AttributedString {
        var attributed = AttributedString(hit.title)
        if hit.matchedInTitle, !hit.matchedText.isEmpty,
           let range = hit.title.range(of: hit.matchedText, options: [.caseInsensitive], locale: Locale(identifier: "ru_RU")),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = .accentColor
        } else if hit.matchedInTitle, !hit.matchedText.isEmpty {
            // Fallback when the title and matched text differ in composition:
            // keep the whole title visible and emphasize nothing rather than
            // risk a wrong range.
            return attributed
        }
        return attributed
    }

    private var snippetText: AttributedString? {
        guard let snippet = snippetPlainText else { return nil }
        var attributed = AttributedString(snippet)
        let length = snippet.utf16.count
        let location = hit.matchLocation
        if location >= 0, hit.matchLength > 0, location + hit.matchLength <= length,
           let swiftRange = Range(NSRange(location: location, length: hit.matchLength), in: snippet),
           let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
           let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = .primary
            attributed[lower..<upper].font = .system(size: 12, weight: .semibold)
        }
        return attributed
    }
}

// MARK: - Native search field

/// `NSSearchField` wrapper used by both the book-search sidebar and the page
/// find bar: native focus ring, clear button, Return submits and Escape
/// cancels through the field's key handling.
struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> FieldDelegate {
        FieldDelegate(parent: self)
    }

    func makeNSView(context: Context) -> ChimSearchField {
        let field = ChimSearchField()
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = false
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        field.placeholderString = placeholder
        field.stringValue = text
        field.controlSize = .regular
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.focusRingType = .default
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel(placeholder)
        field.onCancel = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onCancel()
        }
        context.coordinator.requestFocusIfNeeded(field: field, token: focusToken)
        return field
    }

    func updateNSView(_ field: ChimSearchField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.onCancel = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onCancel()
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        context.coordinator.requestFocusIfNeeded(field: field, token: focusToken)
    }

    @MainActor
    final class FieldDelegate: NSObject, NSSearchFieldDelegate {
        var parent: NativeSearchField
        private var lastFocusToken: Int?
        private weak var field: ChimSearchField?

        init(parent: NativeSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            let value = field.stringValue
            if value != parent.text {
                parent.text = value
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }

        func requestFocusIfNeeded(field: ChimSearchField, token: Int) {
            self.field = field
            guard lastFocusToken != token else { return }
            lastFocusToken = token
            Task { @MainActor [weak self, weak field] in
                // Let the panel enter the window hierarchy and finish layout.
                await Task.yield()
                guard let self, let field, self.lastFocusToken == token else { return }
                guard let window = field.window else {
                    self.lastFocusToken = nil
                    return
                }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
    }
}

/// Search field subclass that reports Escape even when the field editor does
/// not route it through the delegate.
final class ChimSearchField: NSSearchField {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
