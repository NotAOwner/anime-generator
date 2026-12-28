import SwiftUI

struct CanvasView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showPromptPanel") private var showPrompt = true
    @AppStorage("showGallery") private var showGallery = true
    @FocusState private var panelToggleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ImageStage()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    // hide / show the prompt and the gallery (also View ▸ ⌥⌘P / ⌥⌘G)
                    let visible = showPrompt || showGallery
                    Button {
                        if reduceMotion {
                            showPrompt = !visible
                            showGallery = !visible
                        } else {
                            withAnimation(Theme.Motion.panel) {
                                showPrompt = !visible
                                showGallery = !visible
                            }
                        }
                    } label: {
                        Image(systemName: visible ? "chevron.down" : "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.inkSecondary)
                            .frame(width: 28, height: 24)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.rule))
                    }
                    .buttonStyle(.plain)
                    .focused($panelToggleFocused)
                    .focusOutline(panelToggleFocused, radius: Theme.Radius.sm)
                    .padding(Theme.Space.x5)
                    .help(visible ? "Hide the prompt and gallery" : "Show the prompt and gallery")
                    .accessibilityLabel(visible ? "Hide prompt and gallery" : "Show prompt and gallery")
                }
            if showPrompt {
                Hairline()
                PromptPanel()
                    .padding(.horizontal, Theme.Space.x8)
                    .padding(.vertical, Theme.Space.x6)
                    .background(Theme.surface)
                    .transition(bottomTransition)
            }
            if showGallery {
                Hairline()
                GalleryStrip()
                    .frame(height: Theme.Size.galleryHeight)
                    .background(Theme.sunken)
                    .transition(bottomTransition)
            }
        }
        .background(Theme.canvas)
    }

    private var bottomTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }
}

struct ImageStage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showInfo = false

    var body: some View {
        ZStack {
            Theme.canvas
                .contentShape(Rectangle())
                // clicking the canvas ends text editing, so ← / → browse the gallery
                .onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) }

            stageContent

            if let p = model.progress {
                VStack {
                    Spacer()
                    ProgressCard(info: p) { model.cancel() }
                        .padding(Theme.Space.x8)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Theme.Motion.quick, value: model.progress != nil)
        .overlay(alignment: .top) {
            HStack(alignment: .top, spacing: Theme.Space.x4) {
                if model.showsLivePreview, model.livePreview != nil {
                    LivePreviewBadge()
                }
                Spacer(minLength: 0)
                if let item = model.selection {
                    StageCommandBar(item: item, showInfo: $showInfo)
                }
            }
            .padding(Theme.Space.x6)
        }
    }

    @ViewBuilder private var stageContent: some View {
        if model.showsLivePreview, let preview = model.livePreview {
            Image(nsImage: preview)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .padding(Theme.Space.x6)
                .accessibilityLabel("Live preview of the image being generated")
        } else if let image = model.displayedImage {
            // pinch / ⌘+ ⌘- to zoom, double-click for 100 %, drag out when fitted
            ZoomableImage(image: image, fileURL: model.selection?.url, zoom: model.zoom)
        } else if model.isBusy {
            GeneratingPlaceholder()
        } else {
            EmptyStageView { model.generate() }
        }
    }
}

// MARK: - Stage overlays

private struct LivePreviewBadge: View {
    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            Image(systemName: "eye")
                .font(.system(size: 11, weight: .medium))
                .accessibilityHidden(true)
            Text("Live preview")
                .font(Theme.Typo.label)
        }
        .foregroundStyle(Theme.inkSecondary)
        .padding(.horizontal, Theme.Space.x4)
        .frame(height: 24)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.rule))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live preview")
    }
}

/// Floating command bar for the selected image: upscale, info, Finder, copy, trash.
private struct StageCommandBar: View {
    @Environment(AppModel.self) private var model
    let item: GalleryItem
    @Binding var showInfo: Bool

    var body: some View {
        HStack(spacing: 2) {
            UpscaleMenu(item: item) {
                Label("Upscale", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 28, height: 26)
            .help("Upscale this image")
            .accessibilityLabel("Upscale")

            StageBarButton(symbol: "info.circle", label: "Image info", help: "Image info") { showInfo.toggle() }
                .popover(isPresented: $showInfo, arrowEdge: .bottom) { ImageInfoView(item: item) }

            barDivider

            StageBarButton(symbol: "folder", label: "Show in Finder", help: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
            StageBarButton(symbol: "doc.on.doc", label: "Copy image", help: "Copy image (⇧⌘C)") {
                model.copyImage(item)
            }

            barDivider

            StageBarButton(
                symbol: "trash",
                label: "Move to Trash",
                help: model.canTrash(item) ? "Move to Trash (⌘⌫)" : "Waiting to be upscaled: can't move it to the Trash yet"
            ) {
                model.moveToTrash(item)
            }
            .disabled(!model.canTrash(item))
        }
        .padding(.horizontal, Theme.Space.x2)
        .frame(height: Theme.Size.stageBarHeight)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .shadow(color: Theme.shadow.opacity(0.45), radius: 6, y: 2)
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Theme.rule)
            .frame(width: 1, height: 16)
            .padding(.horizontal, Theme.Space.x1)
            .accessibilityHidden(true)
    }
}

private struct StageBarButton: View {
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering && enabled ? Theme.ink : Theme.inkSecondary)
                .frame(width: 28, height: 26)
                .background(hovering && enabled ? Theme.hover : Color.clear,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusOutline(focused, radius: Theme.Radius.sm)
        .onHover { hovering = $0 }
        .opacity(enabled ? 1 : 0.45)
        .help(help)
        .accessibilityLabel(label)
    }
}

private struct EmptyStageView: View {
    let generate: () -> Void

    var body: some View {
        VStack(spacing: Theme.Space.x5) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(Theme.sunken)
                    .frame(width: 64, height: 64)
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(Theme.rule, lineWidth: 1)
                    .frame(width: 64, height: 64)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .accessibilityHidden(true)
            VStack(spacing: Theme.Space.x2) {
                Text("Your canvas is empty")
                    .font(Theme.Typo.title)
                    .foregroundStyle(Theme.ink)
                Text("Pick a character or style in the library, describe the scene in the prompt dock, then generate.")
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }
            HStack(spacing: Theme.Space.x3) {
                Button("Generate image", action: generate)
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                ShortcutHint(keys: "⌘↩")
            }
            .padding(.top, Theme.Space.x1)
        }
        .padding(Theme.Space.x8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ShortcutHint: View {
    let keys: String

    var body: some View {
        Text(keys)
            .font(Theme.Typo.mono)
            .foregroundStyle(Theme.inkSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.xs))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xs).strokeBorder(Theme.rule))
            .accessibilityLabel("Shortcut: Command Return")
    }
}

/// Aspect-correct placeholder while the first step of a generation has not produced a preview yet.
private struct GeneratingPlaceholder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { proxy in
            let aspect = CGFloat(max(model.settings.width, 1)) / CGFloat(max(model.settings.height, 1))
            let availableW = max(proxy.size.width - 96, 120)
            let availableH = max(proxy.size.height - 96, 120)
            let w = min(availableW, availableH * aspect)
            let h = w / aspect
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(Theme.sunken)
                    .frame(width: w, height: h)
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(Theme.rule, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .frame(width: w, height: h)
                VStack(spacing: Theme.Space.x3) {
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Theme.inkTertiary)
                        .accessibilityHidden(true)
                    Text("Waiting for the first preview")
                        .font(Theme.Typo.bodyMedium)
                        .foregroundStyle(Theme.inkSecondary)
                    Text("\(model.settings.width) × \(model.settings.height)")
                        .font(Theme.Typo.numberCaption)
                        .foregroundStyle(Theme.inkTertiary)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Generating. Waiting for the first preview.")
    }
}

struct ProgressCard: View {
    let info: ProgressInfo
    let stop: () -> Void
    @FocusState private var stopFocused: Bool

    var body: some View {
        HStack(spacing: Theme.Space.x6) {
            VStack(alignment: .leading, spacing: Theme.Space.x3) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
                    Text(info.title)
                        .font(Theme.Typo.bodyMedium)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(info.detail)
                        .font(Theme.Typo.numberCaption)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                }
                if let f = info.fraction {
                    ProgressView(value: f)
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                }
            }
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(Theme.sunken, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.rule))
            }
            .buttonStyle(.plain)
            .focused($stopFocused)
            .focusOutline(stopFocused, radius: Theme.Radius.sm)
            .help("Stop (⌘.)")
            .accessibilityLabel("Stop generating")
        }
        .padding(.horizontal, Theme.Space.x6)
        .padding(.vertical, Theme.Space.x5)
        .frame(width: Theme.Size.progressWidth)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .shadow(color: Theme.shadow.opacity(0.55), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Prompt dock

struct PromptPanel: View {
    @Environment(AppModel.self) private var model
    @State private var completion: CompletionController?
    @State private var showAI = false
    @FocusState private var aiButtonFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Theme.Space.x5) {
            castRows
            HStack(alignment: .top, spacing: Theme.Space.x6) {
                PromptField(
                    title: "Prompt",
                    text: $model.settings.prompt,
                    placeholder: "1girl, solo, cowboy shot, night city, neon lights",
                    completion: completion,
                    minHeight: Theme.Size.promptHeight
                ) {
                    Button { showAI.toggle() } label: {
                        Label("Write with AI", systemImage: "wand.and.stars")
                            .labelStyle(.titleAndIcon)
                            .font(Theme.Typo.label)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.accentText)
                    .frame(minHeight: Theme.Size.controlHeight)
                    .focused($aiButtonFocused)
                    .focusOutline(aiButtonFocused, radius: Theme.Radius.xs, inset: -2)
                    .help("Write tags from a description with your local LLM")
                    .accessibilityLabel("Write prompt with AI")
                    .popover(isPresented: $showAI, arrowEdge: .top) { AIPromptView() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                PromptField(
                    title: "Negative",
                    text: $model.settings.negative,
                    placeholder: "bad quality, worst quality",
                    completion: nil,
                    minHeight: Theme.Size.promptHeight
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { if completion == nil { completion = CompletionController(index: model.tags) } }
    }

    @ViewBuilder private var castRows: some View {
        let characters = model.settings.characters
        let artists = model.settings.artists
        if characters.isEmpty && artists.isEmpty {
            Text("No characters or styles yet. Click one in the library to add it to the prompt.")
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.inkTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.x3) {
                if !characters.isEmpty {
                    castRow(label: "Characters", tags: characters) { tag in model.toggleCharacter(tag) }
                }
                if !artists.isEmpty {
                    castRow(label: "Styles", tags: artists) { tag in model.toggleStyle(tag) }
                }
            }
        }
    }

    private func castRow(label: String, tags: [String], remove: @escaping (String) -> Void) -> some View {
        FlowLayout(spacing: Theme.Space.x3) {
            Text(label)
                .font(Theme.Typo.label)
                .foregroundStyle(Theme.inkSecondary)
                .frame(height: 24)
            ForEach(tags, id: \.self) { tag in
                CharacterChip(tag: tag) { remove(tag) }
            }
        }
    }
}

struct CharacterChip: View {
    let tag: String
    let remove: () -> Void
    @State private var hovering = false
    @FocusState private var removeFocused: Bool

    var body: some View {
        HStack(spacing: Theme.Space.x1) {
            Text(tag)
                .font(Theme.Typo.label)
                .foregroundStyle(Theme.accentText)
                .lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.accentText)
                    .frame(width: Theme.Size.controlHeight, height: Theme.Size.controlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($removeFocused)
            .focusOutline(removeFocused, radius: Theme.Radius.xs)
            .help("Remove \(tag)")
            .accessibilityLabel("Remove \(tag)")
        }
        .padding(.leading, Theme.Space.x4)
        .frame(height: Theme.Size.controlHeight)
        .background(Theme.accentWash, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm)
            .strokeBorder(hovering ? Theme.accent : Theme.accentRule, lineWidth: 1))
        .onHover { hovering = $0 }
    }
}

// MARK: - Gallery contact strip

struct GalleryStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.gallery.isEmpty, !model.isBusy {
            HStack(spacing: Theme.Space.x4) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(Theme.inkTertiary)
                    .accessibilityHidden(true)
                Text("No images yet. Generated images collect here, newest first.")
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Theme.Space.x4) {
                        // the image being generated: its tile fills in as the preview arrives, click it to see it big
                        if model.isBusy {
                            LivePreviewThumb()
                                .id(Self.previewID)
                        }
                        ForEach(model.gallery) { item in
                            GalleryThumb(item: item, selected: model.selection == item) {
                                // end text editing so ← / → browse the gallery
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                model.show(item)
                            }
                            .id(item.id)
                            // drag a thumbnail out to Finder or another app: the PNG file itself
                            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
                            .contextMenu {
                                UpscaleMenu(item: item) { Text("Upscale") }
                                Divider()
                                if item.record != nil {
                                    Button("Use prompt and settings") { model.reuse(item, seed: false) }
                                    Button("Use prompt, settings and seed") { model.reuse(item, seed: true) }
                                    Divider()
                                }
                                Button("Copy Image") { model.copyImage(item) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                Button("Move to Trash", role: .destructive) { model.moveToTrash(item) }
                                    .disabled(!model.canTrash(item))
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Space.x8)
                    .padding(.vertical, Theme.Space.x4)
                }
                .onChange(of: model.selection) { _, item in
                    if let item { scroll(to: item.id, anchor: nil, scroller: scroller) }
                }
                .onChange(of: model.isBusy) { _, busy in
                    // a generation started: show its tile at the front of the strip
                    if busy { scroll(to: Self.previewID, anchor: .leading, scroller: scroller) }
                }
            }
        }
    }

    private func scroll<ID: Hashable>(to id: ID, anchor: UnitPoint?, scroller: ScrollViewProxy) {
        if reduceMotion {
            scroller.scrollTo(id, anchor: anchor)
        } else {
            withAnimation(Theme.Motion.selection) { scroller.scrollTo(id, anchor: anchor) }
        }
    }

    private static let previewID = "live-preview"
}

/// The tile of the image being generated. It shows the live preview as it forms (a spinner until the first one
/// arrives); clicking it shows the forming image on the canvas again after browsing the gallery.
struct LivePreviewThumb: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            NSApp.keyWindow?.makeFirstResponder(nil)
            model.showsLivePreview = true
        } label: {
            ZStack {
                if let preview = model.livePreview {
                    Image(nsImage: preview).resizable().scaledToFill()
                } else {
                    Rectangle().fill(Theme.raised)
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: Theme.Size.thumbWidth, height: Theme.Size.thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay(alignment: .bottom) {
                if let f = model.progress?.fraction {
                    ProgressView(value: f)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .tint(Theme.accent)
                        .padding(Theme.Space.x1)
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.livePreview != nil {
                    Image(systemName: "eye")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 17, height: 17)
                        .background(Theme.raised, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.rule))
                        .padding(3)
                        .accessibilityHidden(true)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .strokeBorder(model.showsLivePreview ? Theme.accent : (hovering ? Theme.ruleStrong : Theme.rule),
                              lineWidth: model.showsLivePreview ? 2 : 1))
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusOutline(focused, radius: Theme.Radius.sm, inset: -2)
        .onHover { hovering = $0 }
        .help("The image forming now (live preview)")
        .accessibilityLabel(model.livePreview == nil ? "Generating, waiting for the first preview" : "Live preview of the image forming now")
    }
}

struct GalleryThumb: View {
    let item: GalleryItem
    let selected: Bool
    let action: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(Theme.raised)
                }
            }
            .frame(width: Theme.Size.thumbWidth, height: Theme.Size.thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .strokeBorder(selected ? Theme.accent : (hovering ? Theme.ruleStrong : Theme.rule),
                              lineWidth: selected ? 2 : 1))
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accentInk, Theme.accent)
                        .padding(Theme.Space.x1)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusOutline(focused, radius: Theme.Radius.sm, inset: -2)
        .onHover { hovering = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: item.id) {
            let url = item.url
            image = await Task.detached(priority: .utility) { ImageFiles.thumbnail(url) }.value
        }
    }

    private var helpText: String {
        if let r = item.record {
            return "Seed \(r.seed), \(r.width) × \(r.height), \(r.modelName)"
        }
        return item.url.lastPathComponent
    }

    private var accessibilityText: String {
        if let r = item.record {
            return "Image, seed \(r.seed), \(r.width) by \(r.height), \(r.modelName)"
        }
        return "Image, \(item.url.lastPathComponent)"
    }
}

/// "Upscale" menu for a saved image: detail pass at the hi-res scale, or upscaler-only x2.
struct UpscaleMenu<Label: View>: View {
    @Environment(AppModel.self) private var model
    let item: GalleryItem
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            let detail = model.upscaleTarget(item, detail: true)
            let quick = model.upscaleTarget(item, detail: false)
            let scale = String(format: "%.2g", model.settings.hiresScale)
            Button(detail.map { "Upscale ×\(scale) with detail pass  (\($0.0) × \($0.1))" } ?? "Upscale with detail pass") {
                model.upscale(item, detail: true)
            }
            .disabled(detail.map { $0.0 * $0.1 > 4_500_000 } ?? true)
            Button(quick.map { "Upscale ×2, upscaler only  (\($0.0) × \($0.1))" } ?? "Upscale ×2, upscaler only") {
                model.upscale(item, detail: false)
            }
            .disabled(model.settings.hiresUpscaler.isEmpty)
            Divider()
            ForEach(Wallpaper.all) { wall in
                Button("\(wall.device) wallpaper  (\(wall.screenWidth) × \(wall.screenHeight))") { model.saveWallpaper(item, wall) }
                    .disabled(model.settings.hiresUpscaler.isEmpty)
            }
            Divider()
            Text("Uses the hi-res scale, steps, denoise and upscaler from the inspector; wallpapers are upscaled and cropped to the screen")
        } label: {
            label()
        }
    }
}

/// Wrapping horizontal layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = Theme.Space.x3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, s.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}
