import SwiftUI
import WaiRemote

/// Settings: generate on another Mac (found with Bonjour on the same network, or typed: a Tailscale name or
/// address), and share this Mac as a generator for others.
struct GeneratorSettingsSections: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var found: [RemoteEndpoint] = []
    @State private var browser: RemoteBrowser?
    /// "local", "service:<name>" or "address"
    @State private var choice = "local"
    @State private var address = ""
    @State private var code = ""
    @State private var sharing = UserDefaults.standard.bool(forKey: AppModel.shareKey)
    @State private var shareCode = AppModel.shareCode
    @State private var api = UserDefaults.standard.bool(forKey: AppModel.apiKey)
    @State private var apiKey = AppModel.imageAPIKey

    var body: some View {
        Section("Generator") {
            Picker("Generate on", selection: $choice) {
                Text("This Mac").tag("local")
                ForEach(services, id: \.self) { name in Text(name).tag("service:" + name) }
                Text("Another address (e.g. Tailscale)…").tag("address")
            }
            if choice == "address" {
                TextField("Address", text: $address, prompt: Text("my-mac.tailnet.ts.net or 100.x.y.z"))
            }
            if choice != "local" {
                TextField("Pairing code", text: $code, prompt: Text("shown in the other Mac's Settings"))
                HStack {
                    Button(isCurrentChoice ? "Reconnect" : "Use this Mac") { apply() }
                        .disabled(code.isEmpty || (choice == "address" && RemoteEndpoint.address(address) == nil))
                    Spacer()
                    connectionStatus
                }
                if isCurrentChoice, model.remoteInfo == nil, let s = model.remoteStatus, !s.hasPrefix("Connecting") {
                    Text(s)
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if s.contains("Local Network") {
                        Button("Open Local Network Settings") {
                            openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
                        }
                    }
                }
            } else if model.isRemote {
                Button("Generate on this Mac again") { model.setGenerator(nil) }
            }
            Text("The other Mac needs Anime Generator open with “Let other Macs generate on this Mac” on. Images are saved here; "
                 + "the models, LoRAs and upscalers are the other Mac's. Macs on the same Wi-Fi appear in the list; over "
                 + "Tailscale type the other Mac's Tailscale name or 100.x address.")
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.inkSecondary)
        }
        Section("Share this Mac") {
            Toggle("Let other Macs generate on this Mac", isOn: $sharing)
                .onChange(of: sharing) { _, on in model.setSharing(on) }
            if sharing {
                LabeledContent("Pairing code") {
                    HStack {
                        Text(shareCode).font(Theme.Typo.code).textSelection(.enabled)
                        Button("New code") {
                            model.setSharing(true, newCode: true)
                            shareCode = AppModel.shareCode
                        }
                    }
                }
                LabeledContent("Addresses") {
                    VStack(alignment: .trailing, spacing: Theme.Space.x1) {
                        ForEach(LocalAddresses.current(), id: \.address) { a in
                            Text("\(a.kind): \(a.address)").textSelection(.enabled)
                        }
                        Text("port \(String(RemoteProtocol.defaultPort))")
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                if let status = model.sharingStatus {
                    Label(status == "listening" ? "Waiting for other Macs" : status,
                          systemImage: status == "listening" ? "dot.radiowaves.left.and.right" : "exclamationmark.triangle")
                        .font(Theme.Typo.caption)
                        .foregroundStyle(status == "listening" ? Theme.inkSecondary : Theme.warning)
                }
                Text("Only Macs on your local network or your Tailscale network can connect, and only with the code. "
                     + "Over Wi-Fi the traffic isn't encrypted (prompts and images); over Tailscale it is.")
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        Section("Image API") {
            Toggle("Let apps on the network generate images (Open WebUI, MLX-Serve)", isOn: $api)
                .onChange(of: api) { _, on in model.setImageAPI(on) }
            if api {
                LabeledContent("API key") {
                    HStack {
                        Text(apiKey).font(Theme.Typo.codeBody).textSelection(.enabled).lineLimit(1)
                        Button("New key") {
                            model.setImageAPI(true, newKey: true)
                            apiKey = AppModel.imageAPIKey
                        }
                    }
                }
                LabeledContent("Addresses") {
                    VStack(alignment: .trailing, spacing: Theme.Space.x1) {
                        ForEach(LocalAddresses.current(), id: \.address) { a in
                            Text("http://\(a.address):\(String(ImageAPIServer.defaultPort))").textSelection(.enabled)
                        }
                        Text("OpenAI API: <address>/v1, MCP: <address>/mcp")
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                if let status = model.apiStatus {
                    Label(status == "listening" ? "Waiting for requests" : status,
                          systemImage: status == "listening" ? "dot.radiowaves.left.and.right" : "exclamationmark.triangle")
                        .font(Theme.Typo.caption)
                        .foregroundStyle(status == "listening" ? Theme.inkSecondary : Theme.warning)
                }
                Text("Open WebUI: Admin → Settings → Images, engine “Default (Open AI)”, URL <address>/v1 and this key. "
                     + "As a tool: add <address>/mcp as an MCP server (Streamable HTTP, Bearer key) in Open WebUI or "
                     + "MLX-Serve. Images use the model selected here with its default settings. Only local-network and "
                     + "Tailscale addresses can connect.")
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.inkSecondary).textSelection(.enabled)
            }
        }
        .onAppear(perform: appear)
        .onDisappear { browser?.stop() }
    }

    private var services: [String] {
        var names = found.map(\.name)
        if let s = model.generator?.endpoint.service, !names.contains(s) { names.append(s) }   // saved but not seen yet
        return names.sorted()
    }

    private var isCurrentChoice: Bool {
        guard let g = model.generator else { return false }
        return choice == tag(for: g.endpoint)
    }

    @ViewBuilder private var connectionStatus: some View {
        if isCurrentChoice {
            if let info = model.remoteInfo {
                Label("Connected: \(info.presets.count) model\(info.presets.count == 1 ? "" : "s"), \(info.loras.count) LoRA\(info.loras.count == 1 ? "" : "s")",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.success)
                    .font(Theme.Typo.numberCaption)
            } else if let s = model.remoteStatus, s.hasPrefix("Connecting") {
                Text(s).font(Theme.Typo.caption).foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    private func tag(for e: RemoteEndpoint) -> String {
        if let s = e.service { return "service:" + s }
        return "address"
    }

    private func appear() {
        if let g = model.generator {
            choice = tag(for: g.endpoint)
            code = g.code
            if g.endpoint.service == nil, let host = g.endpoint.host {
                address = g.endpoint.port.map { $0 == Int(RemoteProtocol.defaultPort) ? host : "\(host):\($0)" } ?? host
            }
        }
        let b = RemoteBrowser()
        let me = Host.current().localizedName
        b.onChange = { list in
            Task { @MainActor in found = list.filter { $0.name != me || !sharing } }
        }
        b.start()
        browser = b
    }

    private func apply() {
        let endpoint: RemoteEndpoint?
        if choice.hasPrefix("service:") {
            let name = String(choice.dropFirst("service:".count))
            endpoint = RemoteEndpoint(name: name, service: name)
        } else {
            endpoint = RemoteEndpoint.address(address)
        }
        guard let endpoint else { return }
        model.setGenerator(AppModel.GeneratorChoice(endpoint: endpoint, code: code.trimmingCharacters(in: .whitespaces)))
    }
}
