import AppKit
import SwiftUI

/// Settings › MCP: connects AI assistants to Refbin through refbin-mcp.
struct MCPSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var api = model.localAPI
        let helper = LocalAPIController.mcpHelperURL
        let isInstalled = FileManager.default.isExecutableFile(atPath: helper.path)

        Form {
            if !isInstalled {
                Section {
                    Label("refbin-mcp is missing from this copy of Refbin.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else if !api.isEnabled {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Label("RefbinMCP works through the Local REST API, which is off.", systemImage: "info.circle")
                        Spacer()
                        Button("Turn On") {
                            api.isEnabled = true
                            Task { await api.apply() }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Server")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    // Its own full-width row: one line, middle truncation, full path on hover.
                    Text(verbatim: helper.path)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(Text(verbatim: helper.path))
                    HStack {
                        Button("Copy Path") { copy(helper.path) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([helper]) }
                    }
                    .controlSize(.small)
                    .disabled(!isInstalled)
                }
                .padding(.vertical, 2)

                HStack {
                    Button("Copy MCP JSON Configuration") { copy(LocalAPIController.mcpJSON()) }
                        .buttonStyle(.borderedProminent)
                    Menu("Other Formats") {
                        Button("Copy Claude Code Command") { copy(LocalAPIController.claudeCodeCommand()) }
                        Button("Copy Codex Configuration (TOML)") { copy(LocalAPIController.codexTOML()) }
                    }
                    .fixedSize()
                    Spacer()
                }
                .disabled(!isInstalled)
            } header: {
                Text("AI Assistants (MCP)")
            } footer: {
                Text("Paste the configuration into Claude Desktop, Claude Code, Cursor, Codex or another MCP client to let it search, import, tag and organize items in the open library. Assistants move items to the trash; permanent deletion always asks for your Mac password or Touch ID in Refbin. refbin-mcp reads the port and token from Refbin, so copy the configuration again only if you move Refbin.app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .settingsPane()
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
