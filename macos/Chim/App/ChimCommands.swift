import AppKit
import SwiftUI

/// The focused reader window, published by each reader root with
/// `.focusedSceneValue`. Menu commands act on this value.
struct ReaderWindowFocusKey: FocusedValueKey {
    typealias Value = ReaderWindowCoordinator
}

extension FocusedValues {
    var readerWindow: ReaderWindowCoordinator? {
        get { self[ReaderWindowFocusKey.self] }
        set { self[ReaderWindowFocusKey.self] = newValue }
    }
}

/// All Chim-owned menu commands.
///
/// Titles are resolved through `L10n.string` on every rebuild, so a runtime
/// language switch updates menus in place. Enabled states are derived from
/// the focused window's coordinator and document model.
struct ChimCommands: Commands {
    @ObservedObject var relay: MenuBarRelay
    @FocusedValue(\.readerWindow) private var reader: ReaderWindowCoordinator?

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L10n.string("About Chim")) {
                openAboutSettings()
            }
        }

        CommandGroup(replacing: .newItem) {
            fileMenuItems
        }

        CommandGroup(after: .pasteboard) {
            findMenuItems
        }

        CommandGroup(after: .toolbar) {
            viewMenuItems
        }

        CommandMenu(L10n.string("History")) {
            historyMenuItems
        }
    }

    // MARK: - File

    @ViewBuilder
    private var fileMenuItems: some View {
        Button(L10n.string("New Window")) {
            ReaderWindowRouter.shared.newWindow()
        }
        .keyboardShortcut("n", modifiers: .command)

        Button(L10n.string("Open CHM…")) {
            ReaderWindowRouter.shared.chooseFilesToOpen()
        }
        .keyboardShortcut("o", modifiers: .command)

        Menu(L10n.string("Open Recent")) {
            let items = RecentDocumentsStore.shared.menuItems
            if items.isEmpty {
                Button(L10n.string("No Recent Documents")) {}
                    .disabled(true)
            } else {
                ForEach(items) { item in
                    Button(item.title) {
                        ReaderWindowRouter.shared.openRecent(item.entry)
                    }
                }
                Divider()
                Button(L10n.string("Clear Menu")) {
                    RecentDocumentsStore.shared.removeAll()
                }
            }
        }

        Divider()

        Button(L10n.string("Close Window")) {
            (reader?.attachedWindow ?? NSApp.keyWindow)?.performClose(nil)
        }
        .keyboardShortcut("w", modifiers: .command)
    }

    // MARK: - Edit → Find

    @ViewBuilder
    private var findMenuItems: some View {
        Divider()
        Button(L10n.string("Find…")) {
            reader?.showFindBar()
        }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(reader?.isReady != true)

        Button(L10n.string("Find Next")) {
            reader?.findNext()
        }
        .keyboardShortcut("g", modifiers: .command)
        .disabled(reader?.canStepFind != true)

        Button(L10n.string("Find Previous")) {
            reader?.findPrevious()
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(reader?.canStepFind != true)

        Divider()

        Button(L10n.string("Search in Book")) {
            reader?.beginBookSearch()
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .disabled(reader?.isReady != true)
    }

    // MARK: - View

    @ViewBuilder
    private var viewMenuItems: some View {
        Divider()

        Menu(L10n.string("Text Encoding")) {
            encodingMenuItems
        }

        Divider()

        Button(L10n.string("Zoom In")) {
            reader?.zoomIn()
        }
        .keyboardShortcut("+", modifiers: .command)
        .disabled(reader?.isReady != true)

        Button(L10n.string("Zoom Out")) {
            reader?.zoomOut()
        }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(reader?.isReady != true)

        Button(L10n.string("Actual Size")) {
            reader?.actualSize()
        }
        .keyboardShortcut("0", modifiers: .command)
        .disabled(reader?.isReady != true)

        Divider()

        Button(reader?.sidebarVisible == true ? L10n.string("Hide Sidebar") : L10n.string("Show Sidebar")) {
            reader?.toggleSidebar()
        }
        .keyboardShortcut("s", modifiers: [.command, .option])
        .disabled(reader?.isReady != true)
    }

    @ViewBuilder
    private var encodingMenuItems: some View {
        if let reader, let model = reader.activeDocument {
            let state = model.encodingState

            Button(L10n.string("Document: %@", ReaderWindowCoordinator.effectiveDocumentText(state))) {}
                .disabled(true)
            Button(L10n.string("Contents & Index: %@", ReaderWindowCoordinator.effectiveNavigationText(state))) {}
                .disabled(true)
            if let page = ReaderWindowCoordinator.actualPageText(state) {
                Button(L10n.string("Page: %@", page)) {}
                    .disabled(true)
            }

            Divider()

            Menu(L10n.string("Document")) {
                ForEach(TextEncodingID.allCases, id: \.self) { encoding in
                    encodingChoice(encoding, selected: model.documentEncoding) {
                        reader.selectDocumentEncoding(encoding)
                    }
                }
            }

            Menu(L10n.string("Contents & Index")) {
                ForEach(TextEncodingID.allCases, id: \.self) { encoding in
                    encodingChoice(encoding, selected: model.navigationEncoding) {
                        reader.selectNavigationEncoding(encoding)
                    }
                }
            }

            Divider()

            Button(L10n.string("Reset Encoding")) {
                reader.resetEncodings()
            }
            .disabled(model.documentEncoding == .automatic && model.navigationEncoding == .automatic)
        } else {
            Button(L10n.string("Document: %@", "—")) {}
                .disabled(true)
            Button(L10n.string("Contents & Index: %@", "—")) {}
                .disabled(true)

            Divider()

            Menu(L10n.string("Document")) {
                ForEach(TextEncodingID.allCases, id: \.self) { encoding in
                    Button(L10n.string(encoding.localizationKey)) {}
                        .disabled(true)
                }
            }
            .disabled(true)

            Menu(L10n.string("Contents & Index")) {
                ForEach(TextEncodingID.allCases, id: \.self) { encoding in
                    Button(L10n.string(encoding.localizationKey)) {}
                        .disabled(true)
                }
            }
            .disabled(true)

            Divider()

            Button(L10n.string("Reset Encoding")) {}
                .disabled(true)
        }
    }

    private func encodingChoice(
        _ encoding: TextEncodingID,
        selected: TextEncodingID,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button {
            action()
        } label: {
            if encoding == selected {
                Label(L10n.string(encoding.localizationKey), systemImage: "checkmark")
            } else {
                Text(L10n.string(encoding.localizationKey))
            }
        }
    }

    // MARK: - History

    @ViewBuilder
    private var historyMenuItems: some View {
        Button(L10n.string("Back")) {
            reader?.goBack()
        }
        .keyboardShortcut("[", modifiers: .command)
        .disabled(reader?.document?.canGoBack != true)

        Button(L10n.string("Forward")) {
            reader?.goForward()
        }
        .keyboardShortcut("]", modifiers: .command)
        .disabled(reader?.document?.canGoForward != true)

        Divider()

        Button(L10n.string("Home")) {
            reader?.goHome()
        }
        .disabled(reader?.isReady != true)
    }
}
