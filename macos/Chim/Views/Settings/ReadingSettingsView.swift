import SwiftUI

/// Reading tab: default zoom for new windows, automatic reveal, sidebar default.
struct ReadingSettingsView: View {
    let settings: AppSettings

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 12) {
                        Slider(
                            value: $settings.defaultZoom,
                            in: AppSettings.defaultZoomRange,
                            step: AppSettings.defaultZoomStep
                        )
                        .frame(minWidth: 210)
                        .accessibilityLabel(L10n.string("Default zoom"))
                        .accessibilityValue(AppSettings.zoomPercentText(settings.defaultZoom))
                        .accessibilityIdentifier("settings.defaultZoomSlider")

                        Text(verbatim: AppSettings.zoomPercentText(settings.defaultZoom))
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 46, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Text(L10n.string("Default zoom"))
                }

                Text(L10n.string("Default zoom applies to new windows. Zoom in open windows stays independent."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle(L10n.string("Reveal current topic in Contents"), isOn: $settings.revealCurrentTopic)
                    .accessibilityIdentifier("settings.revealCurrentTopic")
                Toggle(L10n.string("Show sidebar in new windows"), isOn: $settings.showSidebarInNewWindows)
                    .accessibilityIdentifier("settings.showSidebarInNewWindows")
            }
        }
        .formStyle(.grouped)
    }
}
