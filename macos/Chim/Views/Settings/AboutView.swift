import AppKit
import SwiftUI

/// About tab. Vertical order follows the specification: icon, product name,
/// version/build, author, handle line, link buttons, license panel, footer.
public struct AboutView: View {
    public let content: AboutContent
    public let version: AboutVersion
    public let license: LicenseInfo
    public let bundle: Bundle
    private let iconOverride: NSImage?

    @Environment(\.openURL) private var openURL
    @State private var isShowingLicense = false

    @MainActor
    public init(
        content: AboutContent = .shared,
        version: AboutVersion = AboutVersion(),
        license: LicenseInfo = .chim,
        bundle: Bundle = .main,
        icon: NSImage? = nil
    ) {
        self.content = content
        self.version = version
        self.license = license
        self.bundle = bundle
        self.iconOverride = icon
    }

    public var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)

            Image(nsImage: iconOverride ?? AboutIcon.image(in: bundle))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)

            Text(verbatim: content.appName)
                .font(.system(size: 30, weight: .bold))
                .padding(.top, 10)

            Text(L10n.string("Version %@ (Build %@)", version.shortVersion, version.build))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.top, 4)
                .accessibilityIdentifier("about.version")

            Text(L10n.string("Created by %@", content.authorName))
                .font(.body)
                .padding(.top, 16)

            Text(L10n.string("aka %@ · © %@", content.handle, content.copyrightYear))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .accessibilityIdentifier("about.handle")

            HStack(spacing: 12) {
                Button {
                    openURL(content.projectURL)
                } label: {
                    Label(L10n.string("Project on GitHub"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L10n.string("Project on GitHub"))
                .accessibilityHint(L10n.string("Opens the Chim project page on GitHub in your browser."))
                .help(L10n.string("Open the Chim project page on GitHub"))
                .accessibilityIdentifier("about.githubButton")

                Button {
                    if let emailURL = content.emailURL {
                        openURL(emailURL)
                    }
                } label: {
                    Label(L10n.string("Email the author"), systemImage: "envelope")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L10n.string("Email the author"))
                .accessibilityHint(L10n.string("Opens a new email to the author in your email app."))
                .help(L10n.string("Write to the author in your email app"))
                .accessibilityIdentifier("about.emailButton")
            }
            .padding(.top, 16)

            licensePanel
                .padding(.top, 20)

            Spacer(minLength: 8)

            Text(L10n.string("Native macOS CHM reader. No analytics or tracking."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
                .accessibilityIdentifier("about.footer")
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $isShowingLicense) {
            LicenseViewerSheet(license: license, bundle: bundle)
        }
    }

    private var licensePanel: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "doc.text")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: license.name)
                    .font(.headline)

                Text(L10n.string(license.summaryKey))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L10n.string("Read the license and third-party notices")) {
                    isShowingLicense = true
                }
                .buttonStyle(.link)
                .padding(.top, 2)
                .accessibilityHint(L10n.string("Shows the bundled license and third-party notices offline."))
                .accessibilityIdentifier("about.readLicenseButton")
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("about.licensePanel")
    }
}
