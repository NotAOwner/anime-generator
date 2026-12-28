import SwiftUI

/// The sidebar: characters or artist styles.
struct LibrarySidebar: View {
    enum Tab: String { case characters, styles }
    @Environment(AppModel.self) private var model
    @AppStorage("sidebarTab") private var tab: Tab = .characters
    @State private var characterQuery = ""
    @State private var styleQuery = ""

    var body: some View {
        Group {
            switch tab {
            case .characters: CharacterSidebar(query: characterQuery)
            case .styles: StyleSidebar(query: styleQuery)
            }
        }
        // one search field for both lists (a field declared inside each list doesn't come back after switching)
        .searchable(text: tab == .characters ? $characterQuery : $styleQuery, placement: .sidebar, prompt: searchPrompt)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                Picker("Show", selection: $tab) {
                    Text("Characters").tag(Tab.characters)
                    Text("Styles").tag(Tab.styles)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, Theme.Space.x5)
                .padding(.vertical, Theme.Space.x4)
                Hairline()
            }
            .background(Theme.surface)
            .tint(Theme.accent)
        }
    }

    private var searchPrompt: String {
        switch tab {
        case .characters:
            let n = model.characters.characters.count
            return n == 0 ? "Search characters" : "Search \(n.formatted()) characters"
        case .styles:
            let n = model.styles.styles.count
            return n == 0 ? "Search styles" : "Search \(n.formatted()) styles"
        }
    }
}

/// Artist styles with a sample each (same prompt, only the style changes); a click adds the artist's tag.
struct StyleSidebar: View {
    @Environment(AppModel.self) private var model
    /// the sidebar's search text (LibrarySidebar owns the field)
    let query: String
    @FocusState private var shuffleFocused: Bool

    var body: some View {
        @Bindable var store = model.styles
        let results = store.search(query)
        let favorites = results.filter { store.favorites.contains($0.tag) }

        // a List (two styles a row) rather than a grid in a ScrollView: the sidebar's search field only attaches
        // to a List, and List rows load lazily
        List {
            switch store.state {
            case .loading, .idle:
                SidebarLoadingRow(message: "Loading styles…")
                    .listRowSeparator(.hidden)
            case .failed(let message):
                SidebarErrorRow(message: "Couldn't load styles: \(message)", retryLabel: "Try again") {
                    store.loadIfNeeded()
                }
                .listRowSeparator(.hidden)
            case .ready:
                if !favorites.isEmpty {
                    Section("Favorites") { rows(favorites) }
                }
                Section(query.isEmpty ? "\(results.count.formatted()) styles"
                        : "\(results.count.formatted()) match\(results.count == 1 ? "" : "es")") {
                    rows(results)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.surface)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Hairline()
                VStack(alignment: .leading, spacing: Theme.Space.x3) {
                    Text(model.preset.engine == .anima
                         ? "Samples made with Illustrious XL. On WAI-ANIMA the artist goes in as @name, as Anima expects, "
                           + "and may look different."
                         : "Samples made with Illustrious XL, the base of WAI v16. Click one to add the artist to the prompt.")
                        .font(Theme.Typo.micro)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(3)   // not fixedSize: a narrow width while the sidebar lays out would make it very tall
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Theme.Space.x4) {
                        LabeledMenuPicker(title: "Sort", help: "Popularity: the artist's number of works on Danbooru") {
                            Picker("Sort", selection: $store.sort) {
                                ForEach(StyleStore.Sort.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                        Button { store.shuffle() } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.inkSecondary)
                                .frame(width: Theme.Size.controlHeight, height: Theme.Size.controlHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($shuffleFocused)
                        .focusOutline(shuffleFocused, radius: Theme.Radius.sm)
                        .help("Shuffle the styles")
                        .accessibilityLabel("Shuffle the styles")
                    }
                    Link("From ThetaCursed's Style Explorer (MIT)", destination: StyleStore.page)
                        .font(Theme.Typo.micro)
                        .foregroundStyle(Theme.accentText)
                }
                .padding(.horizontal, Theme.Space.x6)
                .padding(.top, Theme.Space.x4)
                .padding(.bottom, Theme.Space.x4)
            }
            .background(Theme.surface)
        }
        .onAppear { store.loadIfNeeded() }
    }

    @ViewBuilder private func rows(_ list: [StyleEntry]) -> some View {
        ForEach(Array(stride(from: 0, to: list.count, by: 2)), id: \.self) { i in
            HStack(alignment: .top, spacing: Theme.Space.x4) {
                StyleCell(entry: list[i])
                if i + 1 < list.count {
                    StyleCell(entry: list[i + 1])
                } else {
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: Theme.Space.x2, leading: Theme.Space.x4,
                                     bottom: Theme.Space.x2, trailing: Theme.Space.x4))
        }
    }
}

struct StyleCell: View {
    @Environment(AppModel.self) private var model
    let entry: StyleEntry
    @State private var image: NSImage?
    @FocusState private var focused: Bool

    var body: some View {
        let selected = model.settings.artists.contains(entry.tag)
        let favorite = model.styles.favorites.contains(entry.tag)

        Button { model.toggleStyle(entry.tag) } label: {
            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                Rectangle().fill(Theme.sunken)
                    .aspectRatio(520.0 / 760.0, contentMode: .fit)
                    .overlay {
                        if let image { Image(nsImage: image).resizable().scaledToFill() }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.sm)
                            .strokeBorder(selected ? Theme.accent : Theme.rule, lineWidth: selected ? 2.5 : 1)
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(Theme.Typo.symbolLarge)
                                .foregroundStyle(Theme.accentInk, Theme.accent)
                                .padding(Theme.Space.x2)
                                .accessibilityHidden(true)
                        }
                    }
                    .hoverPreview(image, id: "style:" + entry.id, title: entry.tag,
                                  subtitle: "\(entry.works.formatted()) works on Danbooru")
                Text(entry.tag)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: Theme.Space.x1) {
                    Text("\(entry.works.formatted()) works")
                    if favorite {
                        Image(systemName: "star.fill")
                            .foregroundStyle(Theme.warning)
                            .accessibilityHidden(true)
                    }
                }
                .font(Theme.Typo.microNumber)
                .foregroundStyle(Theme.inkSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusOutline(focused, radius: Theme.Radius.sm)
        .accessibilityLabel("\(entry.tag), \(entry.works.formatted()) works")
        .accessibilityValue(selected ? "In the prompt" : "Not in the prompt")
        .accessibilityHint(selected ? "Removes the artist from the prompt" : "Adds the artist to the prompt")
        .task(id: entry.id) {
            image = model.styles.cachedSample(entry)
            if image == nil { image = await model.styles.sample(entry) }
        }
        .contextMenu {
            Button(selected ? "Remove from prompt" : "Add to prompt") { model.toggleStyle(entry.tag) }
            Button(favorite ? "Remove from favorites" : "Add to favorites") { model.styles.toggleFavorite(entry.tag) }
            Divider()
            Button("Copy tag") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.styleTag(entry.tag), forType: .string)
            }
        }
        .help(selected ? "\(entry.tag): click to remove from the prompt" : "\(entry.tag): click to add to the prompt")
    }
}
