import AppKit
import SwiftUI

/// Shown when no library is open.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                Text("Welcome to Refbin")
                    .font(.title.weight(.semibold))
                Text("Choose how you want to keep your references.")
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 16) {
                OptionCard(
                    symbol: "folder",
                    title: "Mount a Folder",
                    detail: "Browse an existing folder in place. Files stay where they are; Refbin only stores metadata and thumbnails.",
                    action: model.mountFolder
                )
                OptionCard(
                    symbol: "shippingbox",
                    title: "Create a Managed Library",
                    detail: "Refbin copies imported files into a portable library folder of its own.",
                    action: model.createManagedLibrary
                )
            }

            HStack(spacing: 20) {
                Button("Open an Existing Managed Library…", action: model.openManagedLibrary)
                Button("Migrate from Eagle…", action: model.chooseEagleLibrary)
            }
            .buttonStyle(.link)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OptionCard: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(width: 260, height: 150, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}
