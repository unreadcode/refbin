import AppKit
import RefbinCore
import SwiftUI

/// Settings › Local API.
struct LocalAPISettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isTokenVisible = false

    var body: some View {
        @Bindable var api = model.localAPI

        Form {
            Section {
                Toggle("Enable Local REST API", isOn: $api.isEnabled)
                status(api)
            } footer: {
                Text("Lets scripts, browser extensions and other apps on this Mac add and organize items in the open library. Nothing outside this Mac can connect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Port") {
                LabeledContent("Port") {
                    HStack(spacing: 8) {
                        if api.customPort != LocalAPIController.defaultPort {
                            Button("Use Default") { api.customPort = LocalAPIController.defaultPort }
                                .controlSize(.small)
                        }
                        TextField(value: $api.customPort, format: .number.grouping(.never)) { Text("Port") }
                            .labelsHidden()
                            .frame(width: 80)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Text("Refbin uses port \(String(LocalAPIController.defaultPort)) by default. Choose another port if a different program needs this one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Security") {
                Toggle("Require API Token", isOn: $api.requireToken)
                if !api.requireToken {
                    Label("Any app on this Mac can read and change your library.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                LabeledContent("Token") {
                    HStack(spacing: 6) {
                        Text(verbatim: isTokenVisible ? api.token : String(repeating: "•", count: 20))
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            isTokenVisible.toggle()
                        } label: {
                            Image(systemName: isTokenVisible ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .help(isTokenVisible ? Text("Hide Token") : Text("Show Token"))
                        Button("Copy") { copy(api.token) }
                        Button("Regenerate") { api.regenerateToken() }
                    }
                    .controlSize(.small)
                }
                Text("Send the token as “Authorization: Bearer …”, an “X-Refbin-Token” header, or a “token” query parameter.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .settingsPane()
        .onChange(of: api.isEnabled) { Task { await api.apply() } }
        .onChange(of: api.customPort) { Task { await api.apply() } }
        .onChange(of: api.requireToken) { Task { await api.apply() } }
    }

    @ViewBuilder
    private func status(_ api: LocalAPIController) -> some View {
        switch api.status {
        case .off:
            Label("Off", systemImage: "circle")
                .foregroundStyle(.secondary)
        case .starting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Starting…")
            }
        case let .running(port):
            HStack {
                Label {
                    Text("Running at \(String("http://localhost:\(port)/api/v1"))")
                } icon: {
                    Image(systemName: "circle.fill").foregroundStyle(.green)
                }
                Spacer()
                Button("Copy Address") { copy("http://localhost:\(port)/api/v1") }
                    .controlSize(.small)
            }
        case let .portInUse(port, byRefbin):
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(verbatim: APIServer.StartError.portInUse(port, byRefbin: byRefbin).errorDescription ?? "")
                } icon: {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                }
                HStack {
                    if let free = api.suggestedPort() {
                        Button("Use Port \(String(free))") { api.switchToPort(free) }
                    }
                    Button("Try Again") { Task { await api.apply() } }
                }
                .controlSize(.small)
            }
        case let .failed(message):
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(verbatim: message)
                } icon: {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                }
                Button("Try Again") { Task { await api.apply() } }
                    .controlSize(.small)
            }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
