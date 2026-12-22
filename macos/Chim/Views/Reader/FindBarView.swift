import SwiftUI

/// Floating find bar for the current page, overlaid on the top trailing edge
/// of the article. Uses the native WKWebView find API through the controller.
struct FindBarView: View {
    let coordinator: ReaderWindowCoordinator

    var body: some View {
        HStack(spacing: 6) {
            NativeSearchField(
                text: Binding(
                    get: { coordinator.findQuery },
                    set: { coordinator.findQueryChanged($0) }),
                placeholder: L10n.string("Find in Page"),
                focusToken: coordinator.findFocusToken,
                onSubmit: { coordinator.findNext() },
                onCancel: { coordinator.hideFindBar() })
                .frame(minWidth: 150, idealWidth: 210, maxWidth: 250)
                .accessibilityLabel(L10n.string("Find in Page"))
                .accessibilityIdentifier("find.field")

            if coordinator.findHasMatch == false {
                Text(L10n.string("No Matches"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityIdentifier("find.status")
            }

            Button {
                coordinator.findPrevious()
            } label: {
                Image(systemName: "chevron.up")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(!coordinator.canStepFind)
            .help(L10n.string("Previous Match"))
            .accessibilityLabel(L10n.string("Previous Match"))
            .accessibilityIdentifier("find.previous")
            .onExitCommand { coordinator.hideFindBar() }

            Button {
                coordinator.findNext()
            } label: {
                Image(systemName: "chevron.down")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(!coordinator.canStepFind)
            .help(L10n.string("Next Match"))
            .accessibilityLabel(L10n.string("Next Match"))
            .accessibilityIdentifier("find.next")
            .onExitCommand { coordinator.hideFindBar() }

            Button {
                coordinator.hideFindBar()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help(L10n.string("Close Find Bar"))
            .accessibilityLabel(L10n.string("Close Find Bar"))
            .accessibilityIdentifier("find.close")
            .onExitCommand { coordinator.hideFindBar() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Find in Page"))
        .accessibilityIdentifier("find.bar")
    }
}

/// Dismissible inline notice for blocked links or a failed page load.
struct ArticleNoticeBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .help(L10n.string("Dismiss"))
            .accessibilityLabel(L10n.string("Dismiss"))
            .accessibilityIdentifier("article.notice.dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: message))
        .accessibilityIdentifier("article.notice")
    }
}
