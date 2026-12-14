import RefbinCore
import SwiftUI

/// The Software Update window: the result of a check, the release notes of a new version,
/// and the download → verify → install flow.
struct UpdateView: View {
    static let windowID = "software-update"

    @Environment(UpdateController.self) private var updates
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            switch updates.phase {
            case .available, .downloading, .verifying, .readyToInstall, .installing:
                if let release = updates.release, let version = updates.availableVersion {
                    releaseView(release, version: version)
                } else {
                    statusView
                }
            default:
                statusView
            }
        }
        .onDisappear { updates.dismiss() }
    }

    // MARK: Status (checking, up to date, errors)

    private var statusView: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            statusText
            HStack {
                switch updates.phase {
                case .checking:
                    EmptyView()
                case .failed:
                    Button("Open Releases Page") { updates.openReleasePage() }
                    Button("Try Again") { updates.checkForUpdates(userInitiated: true) }
                        .keyboardShortcut(.defaultAction)
                case .idle:
                    Button("Check for Updates") { updates.checkForUpdates(userInitiated: true) }
                        .keyboardShortcut(.defaultAction)
                default:
                    Button("OK") { close() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 380)
    }

    @ViewBuilder
    private var statusText: some View {
        switch updates.phase {
        case .checking:
            ProgressView().controlSize(.small)
            Text("Checking for updates…")
                .font(.headline)
        case let .upToDate(latest):
            Text("Refbin is up to date")
                .font(.headline)
            if let latest, latest.description != SemanticVersion(updates.currentVersion)?.description {
                Text("You have version \(updates.currentVersion). The latest release is \(latest.description).")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            } else {
                Text("Version \(updates.currentVersion) is the latest version.")
                    .foregroundStyle(.secondary)
            }
        case .noReleases:
            Text("Refbin is up to date")
                .font(.headline)
            Text("No releases have been published on GitHub yet.")
                .foregroundStyle(.secondary)
        case let .failed(message):
            Text("Couldn’t check for updates")
                .font(.headline)
            Text(verbatim: message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            Text("Software Update")
                .font(.headline)
            Text("You have Refbin \(updates.currentVersion).")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: New version

    private func releaseView(_ release: GitHubRelease, version: SemanticVersion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("A new version of Refbin is available")
                        .font(.headline)
                    Text("Refbin \(version.description) is available. You have \(updates.currentVersion).")
                        .foregroundStyle(.secondary)
                    if let date = release.publishedAt {
                        Text("Released \(date.formatted(date: .long, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)

            Text("Release Notes")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
            ScrollView {
                ReleaseNotesView(markdown: release.body ?? "")
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 280)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .padding(.horizontal, 20)

            footer(release)
                .padding(20)
        }
        .frame(width: 560)
    }

    @ViewBuilder
    private func footer(_ release: GitHubRelease) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = updates.installLocationProblem {
                Label {
                    Text(verbatim: problem.message)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                }
                .font(.callout)
            } else if updates.diskImage == nil {
                Label("This release has no disk image for this Mac. Download it from the releases page.",
                      systemImage: "info.circle")
                    .font(.callout)
            }

            switch updates.phase {
            case let .downloading(received, expected):
                VStack(alignment: .leading, spacing: 4) {
                    if expected > 0 {
                        ProgressView(value: Double(received), total: Double(max(expected, received)))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text("Downloading… \(byteCount(received)) of \(byteCount(expected))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Spacer()
                    Button("Cancel") { updates.cancelDownload() }
                        .keyboardShortcut(.cancelAction)
                }
            case .verifying:
                ProgressView().progressViewStyle(.linear)
                Text("Verifying the download…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .readyToInstall, .installing:
                Text("The update has been downloaded and verified. Refbin will quit, install the new version and open again.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Later") { close() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Install and Relaunch") {
                        // Closed first, so the relaunched app doesn't restore this window.
                        dismissWindow(id: Self.windowID)
                        updates.installAndRelaunch()
                    }
                        .keyboardShortcut(.defaultAction)
                        .disabled(updates.phase == .installing)
                }
            default:
                HStack {
                    Button("Skip This Version") {
                        updates.skipThisVersion()
                        close()
                    }
                    Spacer()
                    Button("Remind Me Later") { close() }
                        .keyboardShortcut(.cancelAction)
                    if updates.installLocationProblem != nil || updates.diskImage == nil {
                        Button("Open Releases Page") { updates.openReleasePage() }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Download and Install") { updates.downloadUpdate() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
    }

    private func byteCount(_ bytes: Int64) -> String {
        bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : "—"
    }

    private func close() {
        updates.dismiss()
        dismissWindow(id: Self.windowID)
    }
}

/// Markdown release notes: headings, lists and code blocks laid out, inline styles and links kept.
struct ReleaseNotesView: View {
    let markdown: String

    var body: some View {
        let blocks = ReleaseNotesBlock.parse(markdown)
        VStack(alignment: .leading, spacing: 6) {
            if blocks.isEmpty {
                Text("This release has no notes.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block, first: index == 0)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: ReleaseNotesBlock, first: Bool) -> some View {
        switch block {
        case let .heading(level, text):
            Text(inline(text))
                .font(level <= 2 ? .title3.weight(.semibold) : level == 3 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, first ? 0 : (level <= 3 ? 8 : 4))
        case let .listItem(marker, depth, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .foregroundStyle(.secondary)
                Text(inline(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case let .paragraph(text):
            Text(inline(text))
                .fixedSize(horizontal: false, vertical: true)
        case let .code(text):
            Text(verbatim: text)
                .font(.system(.callout, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
