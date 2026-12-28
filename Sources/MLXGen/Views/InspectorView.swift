import SwiftUI

struct InspectorView: View {
    @Environment(AppModel.self) private var model

    // collapsible sections (remembered)
    @AppStorage("inspector.openImage") private var openImage = true
    @AppStorage("inspector.openHires") private var openHires = true
    @AppStorage("inspector.openLoRA") private var openLoRA = true
    @AppStorage("inspector.openFaceRepair") private var openFaceRepair = true
    @AppStorage("inspector.openPrompt") private var openPrompt = true

    private static let sizes: [(Int, Int)] = [(1024, 1344), (832, 1216), (896, 1152), (1024, 1024), (1152, 896), (1216, 832),
                                              (1344, 1024)] + Wallpaper.all.map { ($0.width, $0.height) }

    var body: some View {
        let preset = model.preset
        let missing = model.missingModelFiles

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                statusBlock(preset: preset, missing: missing)
                    .padding(.top, Theme.Space.x5)
                    .padding(.bottom, Theme.Space.x5)

                InspectorSection(title: "Image", isExpanded: $openImage) {
                    imageSection(preset: preset)
                }
                InspectorSection(title: "Hi-res fix", isExpanded: $openHires) {
                    hiresSection(preset: preset)
                }
                InspectorSection(title: "LoRA", isExpanded: $openLoRA) {
                    loraSection(preset: preset)
                }
                InspectorSection(title: "Face repair", isExpanded: $openFaceRepair) {
                    faceRepairSection
                }
                InspectorSection(title: "Prompt", isExpanded: $openPrompt) {
                    promptSection
                }
            }
            .padding(.horizontal, Theme.Space.x8)
            .padding(.bottom, Theme.Space.x12)
        }
        .background(Theme.surface)
        .toolbar {
            ToolbarItem {
                // a toolbar Picker only shows its arrows; a Menu shows the model's name
                Menu {
                    Picker("Model", selection: Binding(get: { preset }, set: { model.selectModel($0) })) {
                        ForEach(ModelCatalog.presets) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(preset.name).font(Theme.Typo.bodyMedium)
                }
                .menuIndicator(.visible)
                .fixedSize()
                .help("Model (⌘1 / ⌘2 / ⌘3)")
                .accessibilityLabel("Model: \(preset.name)")
            }
        }
    }

    // MARK: Status

    @ViewBuilder private func statusBlock(preset: ModelPreset, missing: [String]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.x4) {
            if model.isRemote {
                if let info = model.remoteInfo {
                    statusRow(icon: "network", tint: Theme.accentText, text: "Generating on \(info.name)")
                        .help("Settings ▸ Generator chooses where images are made")
                    if !info.loadedModels.isEmpty {
                        statusRow(icon: "memorychip", tint: Theme.inkTertiary,
                                  text: "In memory there: \(info.loadedModels.joined(separator: ", "))",
                                  font: Theme.Typo.caption, color: Theme.inkSecondary)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
                        statusRow(icon: "network.slash", tint: Theme.warning,
                                  text: model.remoteStatus ?? "Not connected to \(model.generatorName)")
                        Spacer(minLength: 8)
                        Button("Retry") { model.connectGenerator() }
                            .controlSize(.small)
                            .accessibilityLabel("Retry connection to \(model.generatorName)")
                    }
                }
            }
            if let client = model.servingClient {
                statusRow(icon: "arrow.down.left.and.arrow.up.right", tint: Theme.inkTertiary,
                          text: "Generating for \(client)", font: Theme.Typo.caption, color: Theme.inkSecondary)
            }
            if !missing.isEmpty {
                statusRow(icon: "exclamationmark.triangle.fill", tint: Theme.warning,
                          text: model.isRemote ? "Not available on \(model.generatorName)" : "Model files missing")
                    .help(missing.joined(separator: "\n"))
            } else if model.settings.matches(preset) {
                statusRow(icon: "checkmark.circle.fill", tint: Theme.success,
                          text: "Preset applied, \(preset.engine.rawValue)")
                    .help(preset.source)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
                    statusRow(icon: "slider.horizontal.3", tint: Theme.inkSecondary, text: "Changed from preset")
                    Spacer(minLength: 8)
                    Button("Reset") { model.resetToPreset() }
                        .controlSize(.small)
                        .accessibilityLabel("Reset settings to preset")
                }
                .help(preset.source)
            }
            if model.isRemote {
                EmptyView()
            } else if let loading = model.backgroundLoading {
                statusRow(icon: "arrow.down.circle", tint: Theme.inkTertiary,
                          text: "Loading \(loading) in the background…",
                          font: Theme.Typo.caption, color: Theme.inkSecondary)
            } else if !model.loadedModels.isEmpty {
                statusRow(icon: "memorychip", tint: Theme.inkTertiary,
                          text: "In memory: \(model.loadedModels.joined(separator: ", "))",
                          font: Theme.Typo.caption, color: Theme.inkSecondary)
                    .help("Model ▸ Unload All Models frees the memory")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusRow(icon: String, tint: Color, text: String,
                           font: Font = Theme.Typo.body, color: Color = Theme.ink) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }

    // MARK: Image

    @ViewBuilder private func imageSection(preset: ModelPreset) -> some View {
        @Bindable var model = model

        InspectorPicker(
            title: "Size",
            selection: Binding(
                get: { "\(model.settings.width)x\(model.settings.height)" },
                set: { v in
                    let p = v.split(separator: "x").compactMap { Int($0) }
                    if p.count == 2 { model.settings.width = p[0]; model.settings.height = p[1] }
                }
            )
        ) {
            // id must be the whole size: 1024×1344 and 1024×1024 share a width
            ForEach(Self.sizes.map { "\($0.0)x\($0.1)" }, id: \.self) { key in
                let wall = Wallpaper.all.first { "\($0.width)x\($0.height)" == key }
                Text(verbatim: key.replacingOccurrences(of: "x", with: " × ") + (wall.map { "  (\($0.device))" } ?? ""))
                    .tag(key)
            }
            if !Self.sizes.contains(where: { $0 == (model.settings.width, model.settings.height) }) {
                Text(verbatim: "\(model.settings.width) × \(model.settings.height)")
                    .tag("\(model.settings.width)x\(model.settings.height)")
            }
        }

        if let wall = Wallpaper.matching(width: model.settings.width, height: model.settings.height) {
            note("\(wall.device) wallpaper. When it's done, Upscale → \(wall.device) wallpaper makes the \(wall.screenWidth) × \(wall.screenHeight) file.")
        }

        SliderRow(title: "Steps",
                  value: Binding(get: { Double(model.settings.steps) }, set: { model.settings.steps = Int($0) }),
                  range: 8 ... 60, step: 1, format: "%.0f")
        SliderRow(title: "CFG", value: $model.settings.cfg, range: 1 ... 12, step: 0.5, format: "%.1f")

        if preset.defaults.distilled {
            note(model.settings.cfg <= 1
                 ? "Distilled model: CFG 1 and about \(preset.defaults.steps) steps. The negative prompt isn't used at CFG 1."
                 : "Distilled model: made for CFG 1; above 1 each step takes twice as long.")
        }

        InspectorPicker(title: "Sampler", selection: $model.settings.sampler) {
            ForEach(Sampler.allCases.filter { $0.available(for: preset.engine) || $0 == model.settings.sampler }) {
                Text($0.label).tag($0)
            }
        }
        InspectorPicker(title: "Schedule", selection: $model.settings.scheduler) {
            ForEach(Scheduler.allCases.filter { $0.available(for: preset.engine) || $0 == model.settings.scheduler }) {
                Text($0.label).tag($0)
            }
        }
        SeedRow(seed: $model.settings.seed)

        HStack(spacing: Theme.Space.x4) {
            Text("Images")
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Text("\(model.settings.batchCount)")
                .font(Theme.Typo.number)
                .foregroundStyle(Theme.inkSecondary)
            Stepper("Images: \(model.settings.batchCount)", value: $model.settings.batchCount, in: 1 ... 16)
                .labelsHidden()
                .accessibilityLabel("Images per generation")
                .accessibilityValue("\(model.settings.batchCount)")
        }

        Toggle(isOn: $model.settings.livePreview) {
            Text("Live preview").font(Theme.Typo.body).foregroundStyle(Theme.ink)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .help("Shows the image forming at every step. It's computed together with each step, so it doesn't slow generation down.")

        // distilled few-step models (Z-Image Turbo, Anima Turbo): no Fast mode or step cache
        if !preset.defaults.distilled {
            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                Toggle(isOn: $model.settings.fastMode) {
                    Text("Fast mode").font(Theme.Typo.body).foregroundStyle(Theme.ink)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                note("\(preset.defaults.fast.sampler.label), \(preset.defaults.fast.scheduler.label), \(preset.defaults.fast.steps) steps: about 30 % faster, a slightly different look")
            }
            if preset.allowsStepCache {
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Toggle(isOn: $model.settings.stepCache) {
                        Text("Step cache").font(Theme.Typo.body).foregroundStyle(Theme.ink)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    note("Reuses the model's output on steps where it barely changes: about 25 % faster, nearly the same image")
                    let sampler = model.settings.fastMode ? preset.defaults.fast.sampler : model.settings.sampler
                    if model.settings.stepCache, !sampler.supportsStepCache {
                        note("Not used with \(sampler.label)\(model.settings.fastMode ? " (Fast mode)" : ""): it only works with Euler a; with other samplers it skips too much and the image gets grainy",
                             color: Theme.warning)
                    }
                }
            }
        }
    }

    // MARK: Hi-res fix

    @ViewBuilder private func hiresSection(preset: ModelPreset) -> some View {
        @Bindable var model = model

        Toggle(isOn: $model.settings.hiresEnabled) {
            Text("Enabled").font(Theme.Typo.body).foregroundStyle(Theme.ink)
        }
        .toggleStyle(.switch)
        .controlSize(.small)

        if model.settings.hiresEnabled {
            SliderRow(title: "Scale", value: $model.settings.hiresScale,
                      range: 1.1 ... preset.defaults.maxHiresScale, step: 0.05, format: "%.2f×")
            SliderRow(title: "Steps",
                      value: Binding(get: { Double(model.settings.hiresSteps) }, set: { model.settings.hiresSteps = Int($0) }),
                      range: 5 ... 40, step: 1, format: "%.0f")
            SliderRow(title: "Denoise", value: $model.settings.hiresDenoise, range: 0.1 ... 0.8, step: 0.05, format: "%.2f")

            if !preset.defaults.distilled, preset.engine.fastHiresGuidanceEvery > 1 {   // guidance can be reused
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Toggle(isOn: $model.settings.fastHiresGuidance) {
                        Text("Faster hi-res guidance").font(Theme.Typo.body).foregroundStyle(Theme.ink)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    note(preset.engine == .sdxl
                         ? "Computes the guidance on every other hi-res step and reuses it in between: about 10 % faster per image, nearly the same image"
                         : "Computes the guidance on every 3rd hi-res step and reuses it in between: about 10-20 % faster per image, nearly the same image")
                }
                .help("Also used by the gallery's Upscale with detail pass.")
            }

            InspectorPicker(title: "Upscaler", selection: $model.settings.hiresUpscaler) {
                Text(preset.engine == .sdxl ? "Built-in (bicubic)" : "Built-in (high-quality resize)").tag("")
                ForEach(model.upscalerFiles, id: \.name) { f in
                    Text("\((f.name as NSString).deletingPathExtension) ×\(f.scale)").tag(f.name)
                }
                if !model.settings.hiresUpscaler.isEmpty,
                   !model.upscalerFiles.contains(where: { $0.name == model.settings.hiresUpscaler }) {
                    Text("\(model.settings.hiresUpscaler) (not found)").tag(model.settings.hiresUpscaler)
                }
            }
            .help("ESRGAN-type models in models/upscale_models. WAI's authors use R-ESRGAN 4x+ Anime6B.")

            note("\(Int(Double(model.settings.width) * model.settings.hiresScale / 8) * 8) × \(Int(Double(model.settings.height) * model.settings.hiresScale / 8) * 8) final")
        }
    }

    // MARK: LoRA

    @ViewBuilder private func loraSection(preset: ModelPreset) -> some View {
        @Bindable var model = model

        if preset.engine == .zimage {
            note("Z-Image takes LoRAs made for Z-Image (Turbo), in the usual LoRA format; LoHa / LoKr aren't supported yet.")
        } else if preset.engine == .auraflow {
            note("Pony V7 LoRAs (AuraFlow) aren't merged yet: the model ignores them.")
        }

        ForEach($model.settings.loras) { $sel in
            let file = model.loraFiles.first { $0.relativePath == sel.relativePath }
            VStack(alignment: .leading, spacing: Theme.Space.x3) {
                HStack(spacing: Theme.Space.x3) {
                    if let preview = file?.preview {
                        LoRAThumbnail(url: preview, title: sel.name, subtitle: file?.baseModel)
                    }
                    Toggle(isOn: $sel.enabled) {
                        Text(sel.name).font(Theme.Typo.body).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Enable \(sel.name)")
                    Spacer(minLength: 0)
                    if file == nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.danger)
                            .help("Not in the loras folder anymore. Remove it to generate.")
                            .accessibilityLabel("\(sel.name) is missing from the loras folder")
                    } else if let file, file.fits(preset.engine) == false {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.warning)
                            .help("Made for \(file.baseModel ?? "another model"), not \(preset.name). Skipped when generating.")
                            .accessibilityLabel("\(sel.name) was made for \(file.baseModel ?? "another model") and is skipped")
                    }
                    if let tags = file?.triggerTags, !tags.isEmpty {
                        SmallIconButton(
                            symbol: "text.badge.plus",
                            label: "Add trigger words for \(sel.name)",
                            help: "Add trigger words: \(tags.prefix(4).joined(separator: ", "))"
                        ) {
                            let add = tags.prefix(4).joined(separator: ", ")
                            let p = model.settings.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.settings.prompt = p.isEmpty ? add : p + (p.hasSuffix(",") ? " " : ", ") + add
                        }
                    }
                    SmallIconButton(symbol: "minus.circle", label: "Remove \(sel.name)", help: "Remove") {
                        model.settings.loras.removeAll { $0.id == sel.id }
                    }
                }
                SliderRow(title: "Strength", value: $sel.strength, range: -1 ... 2, step: 0.05, format: "%.2f")
            }
            .padding(.vertical, Theme.Space.x2)
        }

        Menu("Add LoRA") {
            if model.loraFiles.isEmpty {
                Text("No LoRAs in \(LoRACatalog.folder.path)")
            }
            ForEach(model.loraFiles) { f in
                Button(f.baseModel.map { "\(f.name)  (\($0))" } ?? f.name) { model.addLoRA(f) }
                    .disabled(model.settings.loras.contains { $0.relativePath == f.relativePath })
            }
            Divider()
            Button("Refresh list") { model.refreshLoRAs() }
            Button("Open LoRA folder") { NSWorkspace.shared.open(LoRACatalog.folder) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(Theme.accentText)
        .help("Add a LoRA from the loras folder")
        .accessibilityLabel("Add LoRA")
    }

    // MARK: Face repair

    @ViewBuilder private var faceRepairSection: some View {
        @Bindable var model = model

        Toggle(isOn: $model.settings.faceRepair) {
            Text("Enabled").font(Theme.Typo.body).foregroundStyle(Theme.ink)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .help("Finds faces with a YOLOv8 detector and repaints each one at 1024×1024, like ADetailer")

        if model.settings.faceRepair {
            if !FileManager.default.fileExists(atPath: AppPaths.faceDetector.path) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                        .accessibilityHidden(true)
                    Text("Face detector missing")
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.warning)
                }
                .help("Expected at \(AppPaths.faceDetector.path)")
            }
            SliderRow(title: "Strength", value: $model.settings.faceStrength, range: 0.2 ... 0.7, step: 0.05, format: "%.2f")
            SliderRow(title: "Detection confidence", value: $model.settings.faceConfidence, range: 0.1 ... 0.9, step: 0.05, format: "%.2f")

            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                Text("Face prompt")
                    .font(Theme.Typo.label)
                    .foregroundStyle(Theme.inkSecondary)
                TextField("Face prompt", text: $model.settings.facePrompt,
                          prompt: Text("Same as the prompt"), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1 ... 3)
                    .help("Optional extra tags for the faces, e.g. \"detailed eyes, smile\". Characters and quality tags are added automatically.")
                    .accessibilityLabel("Face prompt")
            }
        }
    }

    // MARK: Prompt

    @ViewBuilder private var promptSection: some View {
        @Bindable var model = model

        Toggle(isOn: $model.settings.useQualityPrefix) {
            Text("Quality tags").font(Theme.Typo.body).foregroundStyle(Theme.ink)
        }
        .toggleStyle(.switch)
        .controlSize(.small)

        if model.settings.useQualityPrefix {
            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                Text("Quality tags")
                    .font(Theme.Typo.label)
                    .foregroundStyle(Theme.inkSecondary)
                TextField("Quality tags", text: $model.settings.qualityPrefix, axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Typo.caption)
                    .lineLimit(1 ... 3)
                    .accessibilityLabel("Quality tags")
            }
        }

        Toggle(isOn: $model.settings.tagAssist) {
            Text("Tag assist").font(Theme.Typo.body).foregroundStyle(Theme.ink)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .help("Adds the extra tags SAA's dataset lists for some characters")

        let wildcards = Wildcards.available()
        if !wildcards.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                Text("Wildcards")
                    .font(Theme.Typo.label)
                    .foregroundStyle(Theme.inkSecondary)
                Text(wildcards.map { "__\($0)__" }.joined(separator: " "))
                    .font(Theme.Typo.mono)
                    .foregroundStyle(Theme.inkSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Available wildcards: \(wildcards.joined(separator: ", "))")
            }
        }
    }

    // MARK: Helpers

    private func note(_ text: String, color: Color = Theme.inkSecondary) -> some View {
        Text(text)
            .font(Theme.Typo.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Inspector controls

/// A restrained section: hairline above, sentence-case title button with rotating chevron, flat content below.
struct InspectorSection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(Theme.Motion.panel) { isExpanded.toggle() }
                }
            } label: {
                HStack(spacing: Theme.Space.x4) {
                    Text(title)
                        .font(Theme.Typo.sectionTitle)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.inkTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : Theme.Motion.panel, value: isExpanded)
                }
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .focusOutline(focused, radius: Theme.Radius.sm)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Collapses the section" : "Expands the section")

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.Space.x5) {
                    content()
                }
                .padding(.top, Theme.Space.x3)
                .padding(.bottom, Theme.Space.x6)
            }
        }
        .overlay(alignment: .top) { Hairline() }
    }
}

/// Label leading, menu picker trailing. Label stays visible above/beside the field for scannability.
private struct InspectorPicker<Selection: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Selection
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
            Text(title)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            Picker(title, selection: $selection) { content() }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: Theme.Size.inspectorPickerMax, alignment: .trailing)
                .accessibilityLabel(title)
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String

    var body: some View {
        let readout = String(format: format, value)
        VStack(alignment: .leading, spacing: Theme.Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
                Text(title)
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Text(readout)
                    .font(Theme.Typo.number)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = $0 }),
                   in: range, step: step)
                .labelsHidden()
                .tint(Theme.accent)
                .accessibilityLabel(title)
                .accessibilityValue(readout)
        }
    }
}

struct SeedRow: View {
    @Binding var seed: Int64
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: Theme.Space.x4) {
            Text("Seed")
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            // in a Form the title shows as a label: hide it, "Random" is only the empty field's placeholder
            TextField("Seed", text: $text, prompt: Text("Random"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(Theme.Typo.number)
                .multilineTextAlignment(.trailing)
                .frame(width: 112)
                .focused($fieldFocused)
                .accessibilityLabel("Seed")
                // applies as you type (Generate right after typing uses it); empty = random
                .onChange(of: text) { _, t in
                    let s = t.trimmingCharacters(in: .whitespaces)
                    if s.isEmpty {
                        if seed != -1 { seed = -1 }
                    } else if let v = Int64(s), v >= 0, v != seed {
                        seed = v
                    }
                }
                .onSubmit { text = seed < 0 ? "" : String(seed) }   // drops anything that isn't a number
            SmallIconButton(symbol: "dice", label: "Random seed for every image",
                            help: "Random seed for every image") {
                seed = -1
            }
        }
        .onAppear { text = seed < 0 ? "" : String(seed) }
        .onChange(of: seed) { _, v in text = v < 0 ? "" : String(v) }
    }
}

/// Small bordered icon button (24 pt target) with a visible keyboard focus outline.
private struct SmallIconButton: View {
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: Theme.Size.controlHeight, height: Theme.Size.controlHeight)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).strokeBorder(Theme.controlRule))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusOutline(focused, radius: Theme.Radius.sm)
        .help(help)
        .accessibilityLabel(label)
    }
}

// MARK: - Image info popover

struct ImageInfoView: View {
    @Environment(AppModel.self) private var model
    let item: GalleryItem

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x5) {
            if let r = item.record {
                Text(r.modelName)
                    .font(Theme.Typo.title)
                    .foregroundStyle(Theme.ink)
                Grid(alignment: .leading, horizontalSpacing: Theme.Space.x6, verticalSpacing: Theme.Space.x3) {
                    // an upscaled image's record holds the final size; "Upscaled from" below says the rest
                    infoRow("Size", "\(r.width) × \(r.height)" + (r.upscaledFrom != nil ? ""
                        : r.hiresScale.map { " → hi-res \(String(format: "%.2f", $0))×" } ?? ""))
                    infoRow("Sampler", "\(r.sampler), \(r.scheduler), \(r.steps) steps, CFG \(String(format: "%.1f", r.cfg))")
                    infoRow("Seed", "\(r.seed)")
                    infoRow("Time", String(format: "%.1f s, %@", r.seconds, r.engine))
                    if let src = r.upscaledFrom {
                        infoRow("Upscaled from", src + (r.upscaleDetailPass == false ? " (upscaler only)" : " (with detail pass)"))
                    }
                    if let fs = r.faceRepairStrength {
                        infoRow("Face repair", String(format: "strength %.2f, confidence %.2f%@", fs, r.faceRepairConfidence ?? 0.3,
                                                      r.faceRepairSeconds.map { String(format: ", %.1f s", $0) } ?? ""))
                    }
                }
                Hairline()
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Text("Prompt")
                        .font(Theme.Typo.label)
                        .foregroundStyle(Theme.inkSecondary)
                    Text(r.positive)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Text("Negative")
                        .font(Theme.Typo.label)
                        .foregroundStyle(Theme.inkSecondary)
                    Text(r.negative.isEmpty ? "None" : r.negative)
                        .font(Theme.Typo.body)
                        .foregroundStyle(r.negative.isEmpty ? Theme.inkTertiary : Theme.inkSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Theme.Space.x4) {
                    Button("Use settings") { model.reuse(item, seed: false) }
                        .controlSize(.small)
                        .accessibilityLabel("Use prompt and settings")
                    Button("Use with seed") { model.reuse(item, seed: true) }
                        .controlSize(.small)
                        .accessibilityLabel("Use prompt, settings and seed")
                    Spacer()
                    Button("Copy parameters") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(r.parametersText, forType: .string)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Copy generation parameters")
                }
                .padding(.top, Theme.Space.x1)
            } else {
                Text(item.url.lastPathComponent)
                    .font(Theme.Typo.title)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                Text("No Anime Generator information in this image.")
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .padding(Theme.Space.x8)
        .frame(width: 420)
    }

    @ViewBuilder private func infoRow(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.inkSecondary)
                .gridColumnAlignment(.leading)
            Text(v)
                .font(Theme.Typo.number)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A LoRA's preview image in the inspector; hover it for the big version beside the sidebar.
struct LoRAThumbnail: View {
    let url: URL
    let title: String
    let subtitle: String?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Rectangle().fill(Theme.sunken) }
        }
        .frame(width: 26, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xs))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xs).strokeBorder(Theme.rule))
        .hoverPreview(image, id: "lora:" + url.path, title: title, subtitle: subtitle)
        .task(id: url) {
            let u = url
            image = await Task.detached(priority: .utility) { NSImage(contentsOf: u) }.value
        }
    }
}
