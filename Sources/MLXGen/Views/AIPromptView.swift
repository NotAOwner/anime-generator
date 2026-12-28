import SwiftUI

/// Popover: describe a scene, get Danbooru tags from the local LLM, insert them into the prompt.
struct AIPromptView: View {
    @Environment(AppModel.self) private var model
    @State private var brief = ""
    @State private var result = ""
    @State private var models: [String] = []
    @State private var selected = AIPrompt.model ?? ""
    @State private var busy = false
    @State private var loadingModels = false
    @State private var error: String?
    @State private var style: AIPrompt.Style?
    private var currentStyle: AIPrompt.Style { style ?? .default(for: model.preset.engine) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x5) {
            Text("AI prompt")
                .font(Theme.Typo.title)
                .foregroundStyle(Theme.ink)

            VStack(alignment: .leading, spacing: Theme.Space.x3) {
                Text("Scene")
                    .font(Theme.Typo.label)
                    .foregroundStyle(Theme.inkSecondary)
                TextField("Describe the scene", text: $brief,
                          prompt: Text("She sits on a rooftop at night, smiling, city lights behind her"),
                          axis: .vertical)
                    .labelsHidden()
                    .lineLimit(2 ... 5)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Typo.body)
                    .accessibilityLabel("Describe the scene")
                    .onSubmit(run)
            }

            HStack(alignment: .bottom, spacing: Theme.Space.x6) {
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Text("Model")
                        .font(Theme.Typo.label)
                        .foregroundStyle(Theme.inkSecondary)
                    Picker("Model", selection: $selected) {
                        if models.isEmpty { Text(selected.isEmpty ? "No models" : selected).tag(selected) }
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 208, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Text("Style")
                        .font(Theme.Typo.label)
                        .foregroundStyle(Theme.inkSecondary)
                    Picker("Style", selection: Binding(get: { currentStyle }, set: { style = $0 })) {
                        ForEach(AIPrompt.Style.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Tags for the Danbooru-trained models; sentences for Z-Image, which reads plain English")
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x4) {
                if loadingModels {
                    SidebarLoadingRow(message: "Loading models…")
                } else if busy {
                    HStack(spacing: Theme.Space.x3) {
                        ProgressView().controlSize(.small)
                        Text("Writing…")
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                Spacer(minLength: 0)
                Button(currentStyle == .tags ? "Write tags" : "Write prompt", action: run)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(busy || brief.trimmingCharacters(in: .whitespaces).isEmpty || selected.isEmpty)
            }

            if let error {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.danger)
                        .accessibilityHidden(true)
                    Text(error)
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if models.isEmpty {
                        Button("Try again") { Task { await loadModels() } }
                            .controlSize(.small)
                            .disabled(loadingModels)
                            .accessibilityLabel("Try loading the models again")
                    }
                }
                .padding(Theme.Space.x5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.dangerWash, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            }

            if !result.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.x4) {
                    Text(currentStyle == .tags ? "Tags" : "Prompt")
                        .font(Theme.Typo.label)
                        .foregroundStyle(Theme.inkSecondary)
                    Text(result)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Space.x6)
                        .background(Theme.sunken, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    HStack(spacing: Theme.Space.x4) {
                        Spacer()
                        Button("Append to prompt") {
                            let p = model.settings.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.settings.prompt = p.isEmpty ? result : p + (p.hasSuffix(",") || p.hasSuffix(".") ? " " : ", ") + result
                        }
                        .accessibilityLabel("Append result to the prompt")
                        Button("Replace prompt") { model.settings.prompt = result }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("Replace the prompt with the result")
                    }
                }
            }

            Text("Uses \(AIPrompt.baseURL) (change it in Settings)")
                .font(Theme.Typo.micro)
                .foregroundStyle(Theme.inkSecondary)
        }
        .padding(Theme.Space.x8)
        .frame(width: 460)
        .tint(Theme.accent)
        .task { await loadModels() }
        .onChange(of: selected) { _, v in AIPrompt.model = v }
    }

    private func loadModels() async {
        loadingModels = true
        defer { loadingModels = false }
        do {
            let list = try await AIPrompt.models()
            models = list
            if selected.isEmpty || !list.contains(selected) {
                // a model the server already has loaded, else a Qwen model, else the first one
                selected = list.first { AIPrompt.loadedModels.contains($0) }
                    ?? list.first { $0.localizedCaseInsensitiveContains("qwen") } ?? list.first ?? ""
            }
            error = nil
        } catch {
            self.error = "Couldn't reach the AI server at \(AIPrompt.baseURL). Is MLX-Serve running?"
        }
    }

    private func run() {
        let text = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !selected.isEmpty, !busy else { return }
        busy = true
        error = nil
        Task {
            do {
                result = try await AIPrompt.write(for: text, model: selected, style: currentStyle)
                if result.isEmpty { error = "The model didn't return anything. Try again or pick another model." }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
