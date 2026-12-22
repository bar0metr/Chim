import SwiftUI

/// General tab: interface language, restoration and override persistence,
/// plus the destructive Clear saved document state flow.
struct GeneralSettingsView: View {
    let settings: AppSettings

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section {
                Picker(L10n.string("Interface language"), selection: $settings.interfaceLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }
                .accessibilityLabel(L10n.string("Interface language"))
                .accessibilityIdentifier("settings.languagePicker")

                Toggle(L10n.string("Restore last topic and scroll position"), isOn: $settings.restoreLastTopicAndScroll)
                    .accessibilityIdentifier("settings.restoreLastTopicAndScroll")

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        L10n.string("Remember encoding overrides for each document"),
                        isOn: $settings.rememberEncodingOverrides
                    )
                    .accessibilityIdentifier("settings.rememberEncodingOverrides")

                    Text(L10n.string("Saved overrides are removed when you turn this off. Open documents keep their current choice until you close them."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.string("Clear saved document state"))
                        Text(L10n.string("Removes saved reading positions, expanded sections and encoding overrides for all documents. Files and preferences stay unchanged."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(role: .destructive) {
                        settings.requestClearSavedDocumentState()
                    } label: {
                        Text(L10n.string("Clear…"))
                    }
                    .accessibilityLabel(L10n.string("Clear saved document state"))
                    .accessibilityHint(L10n.string("Asks for confirmation, then clears saved reading positions, expanded sections and encoding overrides."))
                    .accessibilityIdentifier("settings.clearSavedDocumentState")
                }
            }
        }
        .formStyle(.grouped)
        .alert(L10n.string("Clear saved document state?"), isPresented: $settings.isConfirmingClearSavedDocumentState) {
            Button(role: .destructive) {
                settings.confirmClearSavedDocumentState()
            } label: {
                Text(L10n.string("Clear"))
            }
            .accessibilityIdentifier("settings.clearSavedDocumentState.confirm")

            Button(role: .cancel) {
                settings.cancelClearSavedDocumentState()
            } label: {
                Text(L10n.string("Cancel"))
            }
            .accessibilityIdentifier("settings.clearSavedDocumentState.cancel")
        } message: {
            Text(L10n.string("This removes saved reading positions, expanded sections and encoding overrides for all documents. Your files and preferences stay unchanged."))
        }
    }
}
