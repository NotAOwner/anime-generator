import SwiftUI

struct CharacterSidebar: View {
    @Environment(AppModel.self) private var model
    /// the sidebar's search text (LibrarySidebar owns the field)
    let query: String

    var body: some View {
        let store = model.characters
        let results = store.search(query)
        let favorites = results.filter { store.favorites.contains($0.tag) }

        List {
            switch store.state {
            case .loading(let message):
                SidebarLoadingRow(message: message)
                    .listRowSeparator(.hidden)
            case .failed(let message):
                SidebarErrorRow(message: "Couldn't load characters: \(message)", retryLabel: "Try again") {
                    store.load(model.characterList)
                }
                .listRowSeparator(.hidden)
            default:
                EmptyView()
            }

            if !favorites.isEmpty {
                Section("Favorites") {
                    ForEach(favorites) { CharacterRow(entry: $0) }
                }
            }
            if store.state == .ready {
                Section(query.isEmpty ? "\(results.count.formatted()) characters"
                        : "\(results.count.formatted()) match\(results.count == 1 ? "" : "es")") {
                    ForEach(results) { CharacterRow(entry: $0) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.surface)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            @Bindable var store = model.characters
            VStack(alignment: .leading, spacing: 0) {
                Hairline()
                VStack(spacing: Theme.Space.x2) {
                    LabeledMenuPicker(title: "Sort", help: "Popularity: the character's number of posts on Danbooru") {
                        Picker("Sort", selection: $store.sort) {
                            ForEach(CharacterStore.Sort.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    LabeledMenuPicker(title: "Model", help: "Thumbnails and tags were made with this model") {
                        Picker("Character list", selection: Binding(
                            get: { model.characterList }, set: { model.characterList = $0 })) {
                            ForEach(CharacterListID.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
                .padding(.horizontal, Theme.Space.x6)
                .padding(.vertical, Theme.Space.x4)
            }
            .background(Theme.surface)
        }
    }
}

struct CharacterRow: View {
    @Environment(AppModel.self) private var model
    let entry: CharacterEntry
    @State private var thumb: NSImage?
    @FocusState private var focused: Bool

    var body: some View {
        let selected = model.settings.characters.contains(entry.tag)
        let favorite = model.characters.favorites.contains(entry.tag)

        Button { model.toggleCharacter(entry.tag) } label: {
            HStack(spacing: Theme.Space.x4) {
                ZStack {
                    Theme.raised
                    if let thumb {
                        Image(nsImage: thumb).resizable().scaledToFill()
                    }
                }
                .frame(width: Theme.Size.sidebarThumbWidth, height: Theme.Size.sidebarThumbHeight)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xs))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.xs)
                        .strokeBorder(selected ? Theme.accent : Theme.rule, lineWidth: selected ? 1.5 : 1)
                )
                .hoverPreview(thumb, id: "character:" + entry.tag, title: entry.tag, subtitle: entry.localName)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.tag)
                        .font(Theme.Typo.bodyMedium)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Group {
                        if let posts = model.characters.posts(entry) {
                            Text("\(posts.formatted()) posts, \(entry.localName)")
                        } else {
                            Text(entry.localName)
                        }
                    }
                    .font(Theme.Typo.numberCaption)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                if favorite {
                    Image(systemName: "star.fill")
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.warning)
                        .accessibilityHidden(true)
                }
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Theme.Space.x2)
            .padding(.vertical, Theme.Space.x1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Theme.accentWash : Color.clear,
                in: RoundedRectangle(cornerRadius: Theme.Radius.sm)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusOutline(focused, radius: Theme.Radius.sm)
        .accessibilityLabel("\(entry.tag), \(entry.localName)")
        .accessibilityValue(selected ? "In the prompt" : "Not in the prompt")
        .accessibilityHint(selected ? "Removes the character from the prompt" : "Adds the character to the prompt")
        .task(id: entry.id) { thumb = model.characters.thumbnail(for: entry) }
        .contextMenu {
            Button(selected ? "Remove from prompt" : "Add to prompt") { model.toggleCharacter(entry.tag) }
            Button(favorite ? "Remove from favorites" : "Add to favorites") {
                model.characters.toggleFavorite(entry.tag)
            }
            Divider()
            Button("Copy tag") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(escapeTag(entry.tag), forType: .string)
            }
        }
        .help(selected ? "Click to remove from the prompt" : "Click to add to the prompt")
    }
}
