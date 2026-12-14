import RefbinCore
import SwiftUI

/// Sheet for organising tags into groups, renaming (or merging) and deleting them.
struct TagManager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Prompt: Identifiable {
        case newGroup
        case renameGroup(TagGroup)
        case renameTag(Tag)

        var id: String {
            switch self {
            case .newGroup: "new"
            case let .renameGroup(group): "g\(group.id ?? 0)"
            case let .renameTag(tag): "t\(tag.id ?? 0)"
            }
        }
    }

    @State private var prompt: Prompt?
    @State private var promptText = ""

    var body: some View {
        let catalog = model.tagCatalog
        VStack(spacing: 0) {
            HStack {
                Text("Tags").font(.title3.bold())
                Spacer()
                Button {
                    promptText = ""
                    prompt = .newGroup
                } label: {
                    Label("New Group", systemImage: "folder.badge.plus")
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)

            List {
                if catalog.tags.isEmpty {
                    Text("Add tags to items in the inspector; they appear here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(catalog.groups) { group in
                    Section {
                        tagRows(catalog.tags(in: group.id), groups: catalog.groups)
                    } header: {
                        HStack {
                            Text(verbatim: group.name)
                            Spacer()
                            Button {
                                promptText = group.name
                                prompt = .renameGroup(group)
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help(Text("Rename Group"))
                            Button(role: .destructive) {
                                if let id = group.id { model.runInSession { try await $0.deleteTagGroup(id) } }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help(Text("Delete Group (keeps its tags)"))
                        }
                    }
                }
                Section {
                    tagRows(catalog.tags(in: nil), groups: catalog.groups)
                } header: {
                    Text("Ungrouped")
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 520)
        .alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField(text: $promptText) { Text("Name") }
            Button("OK") { commitPrompt() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if case .renameTag = prompt {
                Text("Renaming to an existing tag merges the two.")
            }
        }
    }

    @ViewBuilder
    private func tagRows(_ tags: [TagUsage], groups: [TagGroup]) -> some View {
        ForEach(tags, id: \.tag.id) { usage in
            HStack {
                Image(systemName: "tag")
                    .foregroundStyle(.secondary)
                Text(verbatim: usage.tag.name)
                Spacer()
                Text(usage.count, format: .number)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Menu {
                    Button("Show Items") {
                        if let id = usage.tag.id {
                            model.quickFilter.tagIDs = [id]
                            model.isFilterBarVisible = true
                            dismiss()
                        }
                    }
                    Button("Rename…") {
                        promptText = usage.tag.name
                        prompt = .renameTag(usage.tag)
                    }
                    Menu("Move to Group") {
                        ForEach(groups) { group in
                            Button(group.name) { move(usage.tag, to: group.id) }
                                .disabled(usage.tag.groupID == group.id)
                        }
                        Divider()
                        Button("Ungrouped") { move(usage.tag, to: nil) }
                            .disabled(usage.tag.groupID == nil)
                    }
                    Divider()
                    Button("Delete Tag", role: .destructive) {
                        if let id = usage.tag.id { model.runInSession { try await $0.deleteTag(id) } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private var promptTitle: Text {
        switch prompt {
        case .newGroup, nil: Text("New Tag Group")
        case .renameGroup: Text("Rename Group")
        case .renameTag: Text("Rename Tag")
        }
    }

    private func move(_ tag: Tag, to group: Int64?) {
        guard let id = tag.id else { return }
        model.runInSession { try await $0.moveTags([id], toGroup: group) }
    }

    private func commitPrompt() {
        let name = promptText
        switch prompt {
        case .newGroup:
            model.runInSession { _ = try await $0.createTagGroup(named: name, color: nil) }
        case let .renameGroup(group):
            if let id = group.id { model.runInSession { try await $0.renameTagGroup(id, to: name, color: group.color) } }
        case let .renameTag(tag):
            if let id = tag.id { model.runInSession { try await $0.renameTag(id, to: name) } }
        case nil:
            break
        }
        prompt = nil
    }
}
