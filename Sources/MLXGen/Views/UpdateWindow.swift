import AppKit
import SwiftUI

/// The Software Update window: opens by itself when an automatic check finds a new version, and from
/// Anime Generator → Check for Updates… and the toolbar's "Update to …" button. Shows what's new, downloads, checks and
/// installs the update, then Anime Generator reopens. The channel and automatic checks are in Settings → Updates.
struct SoftwareUpdateView: View {
    static let windowID = "update"
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow

    private var updater: Updater { model.updater }
    private var release: Updater.Release? { updater.available ?? updater.installing }
    /// Installing waits until nothing is generating here or for another Mac.
    private var busy: Bool { model.queueCount > 0 || model.servingClient != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x6) {
            HStack(alignment: .center, spacing: Theme.Space.x6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.x2) {
                    Text(heading)
                        .font(Theme.Typo.display)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subheading)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let release, !release.notes.isEmpty {
                ScrollView {
                    Text(Self.notes(release.notes))
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Space.x6)
                }
                .frame(height: 220)
                .background(Theme.sunken, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .accessibilityLabel("Release notes")
            }
            HStack(spacing: Theme.Space.x5) {
                if let release {
                    Button("View on GitHub") { NSWorkspace.shared.open(release.page) }
                }
                Spacer()
                status
                buttons
            }
        }
        .padding(.horizontal, Theme.Space.x12)
        .padding(.bottom, Theme.Space.x10)
        // room for the window's traffic lights
        .padding(.top, 44)
        .frame(width: 540)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private var heading: String {
        switch updater.state {
        case .checking: "Checking for updates…"
        case .upToDate: "Anime Generator is up to date"
        case .failed: release == nil ? "Couldn't check for updates" : "Couldn't install the update"
        case .idle: "Software Update"
        case .available, .downloading, .installing:
            "Anime Generator \(release?.version ?? "")\(release?.prerelease == true ? " (beta)" : "") is available"
        }
    }

    private var subheading: String {
        let current = Updater.currentVersion
        switch updater.state {
        case .checking: return "You have version \(current)."
        case .upToDate:
            return "You have version \(current), the newest \(updater.channel == .beta ? "on the Beta channel" : "release")."
        case .failed(let message): return message
        case .idle:
            let last = updater.lastCheck.map { " Last checked \($0.formatted(.relative(presentation: .named)))." } ?? ""
            return "You have version \(current).\(last)"
        case .available, .downloading, .installing:
            return "You have \(current). The update installs in place and Anime Generator reopens by itself; your models, "
                + "images and settings stay."
        }
    }

    @ViewBuilder private var status: some View {
        switch updater.state {
        case .checking:
            ProgressView().controlSize(.small)
                .accessibilityLabel("Checking for updates")
        case .downloading:
            if let f = updater.downloadProgress {
                ProgressView(value: f).frame(width: 120).tint(Theme.accent)
                    .accessibilityLabel("Download progress")
                Text("\(Int(f * 100)) %")
                    .font(Theme.Typo.numberCaption)
                    .foregroundStyle(Theme.inkSecondary)
            } else {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Downloading the update")
                Text("Downloading…").font(Theme.Typo.body).foregroundStyle(Theme.inkSecondary)
            }
        case .installing:
            ProgressView().controlSize(.small)
            Text("Installing…").font(Theme.Typo.body).foregroundStyle(Theme.inkSecondary)
        case .available:
            if busy {
                Text(model.servingClient != nil ? "Waiting for the other Mac's image" : "Waiting for the queue")
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.inkSecondary)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch updater.state {
        case .available(let release):
            Button("Later") { dismissWindow(id: Self.windowID) }
                .keyboardShortcut(.cancelAction)
            Button("Install and Relaunch") { Task { await updater.install(release) } }
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
        case .downloading, .installing:
            EmptyView()
        case .failed:
            Button("Close") { dismissWindow(id: Self.windowID) }
                .keyboardShortcut(.cancelAction)
            Button("Try Again") { Task { await updater.check() } }
                .keyboardShortcut(.defaultAction)
        case .idle:
            Button("Close") { dismissWindow(id: Self.windowID) }
                .keyboardShortcut(.cancelAction)
            Button("Check Now") { Task { await updater.check() } }
                .keyboardShortcut(.defaultAction)
        case .checking, .upToDate:
            Button("OK") { dismissWindow(id: Self.windowID) }
                .keyboardShortcut(.defaultAction)
        }
    }

    /// Release notes are Markdown: bold, code and links render; list dashes and line breaks stay as written.
    static func notes(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}
