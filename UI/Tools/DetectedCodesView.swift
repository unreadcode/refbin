import AppKit
import RefbinCore
import SwiftUI

/// QR codes and barcodes found in an image, each with Copy and (for web links) Open.
struct DetectedCodesList: View {
    let codes: [DetectedCode]
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(codes) { code in
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(verbatim: code.kindName)
                    } icon: {
                        Image(systemName: code.symbology.lowercased().contains("qr") ? "qrcode" : "barcode")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    Text(verbatim: code.payload)
                        .font(code.webURL != nil ? .callout : .callout.monospaced())
                        .lineLimit(4)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code.payload, forType: .string)
                            copied = code.id
                        } label: {
                            Label(copied == code.id ? "Copied" : "Copy", systemImage: copied == code.id ? "checkmark" : "doc.on.doc")
                        }
                        if let url = code.webURL {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label("Open in Browser", systemImage: "safari")
                            }
                            .help(Text(verbatim: url.absoluteString))
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

/// Floating card over the image viewer.
struct DetectedCodesCard: View {
    let codes: [DetectedCode]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(codes.count == 1 ? LocalizedStringKey("Code Found") : LocalizedStringKey("Codes Found"))
                .font(.headline)
            DetectedCodesList(codes: codes)
        }
        .padding(12)
        .frame(width: 300, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
    }
}
