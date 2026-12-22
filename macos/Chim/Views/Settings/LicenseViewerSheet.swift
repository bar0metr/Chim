import SwiftUI

/// Offline license viewer shown as a sheet from the About tab's license panel.
/// Shows the bundled Chim license text and the third-party notices (CHMLib,
/// LGPL 2.1) from resources inside the app bundle.
struct LicenseViewerSheet: View {
    let license: LicenseInfo
    let bundle: Bundle

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDocumentID: String

    init(license: LicenseInfo, bundle: Bundle = .main) {
        self.license = license
        self.bundle = bundle
        _selectedDocumentID = State(initialValue: license.documents.first?.id ?? "")
    }

    private var selectedDocument: LicenseInfo.Document? {
        license.documents.first { $0.id == selectedDocumentID } ?? license.documents.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.string("License and third-party notices"))
                    .font(.headline)
                Spacer(minLength: 12)
                Button {
                    dismiss()
                } label: {
                    Text(L10n.string("Close"))
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("license.closeButton")
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            if license.documents.count > 1 {
                Picker(L10n.string("License document"), selection: $selectedDocumentID) {
                    ForEach(license.documents) { document in
                        Text(L10n.string(document.titleKey)).tag(document.id)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
                .accessibilityLabel(L10n.string("License document"))
            }

            Divider()

            ScrollView {
                if let selectedDocument, let text = LicenseDocumentLoader.text(for: selectedDocument, in: bundle) {
                    Text(verbatim: text)
                        .font(.system(size: 12))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .accessibilityLabel(L10n.string(selectedDocument.titleKey))
                } else {
                    Text(L10n.string("The license text is not available in this build."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 620, height: 500)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityIdentifier("licenseViewer")
    }
}
