import AppKit
import SwiftUI

/// Tag autocomplete state for one prompt editor.
@MainActor @Observable
final class CompletionController {
    var suggestions: [TagSuggestion] = []
    var selected = 0
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored private var tokenRange: NSRange?
    @ObservationIgnored let index: TagIndex

    init(index: TagIndex) { self.index = index }

    /// Find the tag being typed (text since the last comma/newline) and look it up.
    func update(for tv: NSTextView) {
        textView = tv
        let ns = tv.string as NSString
        let cursor = tv.selectedRange().location
        guard tv.selectedRange().length == 0, cursor <= ns.length, index.isLoaded else { return clear() }
        var start = cursor
        while start > 0 {
            let c = ns.character(at: start - 1)
            if c == 44 /* , */ || c == 10 /* \n */ { break }
            start -= 1
        }
        var range = NSRange(location: start, length: cursor - start)
        var token = ns.substring(with: range)
        let lead = token.prefix { $0 == " " }.count
        range.location += lead
        range.length -= lead
        token = String(token.dropFirst(lead))
        guard token.count >= 2, !token.contains("__"), !token.hasSuffix(" ") else { return clear() }
        // strip a leading "(" of a weight group so "(long ha" still completes
        let core = token.trimmingCharacters(in: CharacterSet(charactersIn: "("))
        let results = index.complete(core)
        // nothing to suggest once the typed text is already a complete tag
        if results.contains(where: { $0.tag.caseInsensitiveCompare(core) == .orderedSame }) { return clear() }
        tokenRange = NSRange(location: range.location + (token.count - core.count), length: core.utf16.count)
        suggestions = results
        selected = 0
    }

    func move(_ delta: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (selected + delta + suggestions.count) % suggestions.count
    }

    func accept(_ suggestion: TagSuggestion? = nil) {
        guard let tv = textView, let range = tokenRange else { return clear() }
        let s = suggestion ?? suggestions[min(selected, suggestions.count - 1)]
        let ns = tv.string as NSString
        let after = range.location + range.length
        let nextChar = after < ns.length ? ns.character(at: after) : 0
        let insert = escapeTag(s.tag) + (nextChar == 44 ? "" : ", ")
        tv.insertText(insert, replacementRange: range)
        clear()
    }

    func clear() {
        if !suggestions.isEmpty { suggestions = [] }
        tokenRange = nil
    }
}

/// Plain-text prompt editor (NSTextView) with optional tag autocomplete.
struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    var completion: CompletionController?
    var accessibilityLabel: String = "Prompt"
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 13)
        tv.textColor = .labelColor
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.setAccessibilityLabel(accessibilityLabel)
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text {
            tv.string = text
            completion?.clear()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView
        init(_ parent: PromptTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            MainActor.assumeIsolated { parent.completion?.update(for: tv) }
        }

        func textDidBeginEditing(_ notification: Notification) {
            MainActor.assumeIsolated { parent.onFocusChange(true) }
        }

        func textDidEndEditing(_ notification: Notification) {
            MainActor.assumeIsolated { parent.onFocusChange(false) }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            MainActor.assumeIsolated {
                guard let c = parent.completion, !c.suggestions.isEmpty else { return false }
                switch selector {
                case #selector(NSResponder.moveDown(_:)): c.move(1)
                case #selector(NSResponder.moveUp(_:)): c.move(-1)
                case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)): c.accept()
                case #selector(NSResponder.cancelOperation(_:)): c.clear()
                default: return false
                }
                return true
            }
        }
    }
}

/// Editor + placeholder + suggestion list, styled like a text field with a visible focus outline.
struct PromptField<Accessory: View>: View {
    let title: String
    @Binding var text: String
    let placeholder: String
    let completion: CompletionController?
    let minHeight: CGFloat
    let accessory: () -> Accessory
    @State private var focused = false

    init(
        title: String,
        text: Binding<String>,
        placeholder: String,
        completion: CompletionController? = nil,
        minHeight: CGFloat = 56,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        self._text = text
        self.placeholder = placeholder
        self.completion = completion
        self.minHeight = minHeight
        self.accessory = accessory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x3) {
            HStack(alignment: .center, spacing: Theme.Space.x4) {
                Text(title)
                    .font(Theme.Typo.label)
                    .foregroundStyle(Theme.inkSecondary)
                Spacer(minLength: 0)
                accessory()
            }
            .frame(minHeight: 18)

            ZStack(alignment: .topLeading) {
                PromptTextView(
                    text: $text,
                    completion: completion,
                    accessibilityLabel: title,
                    onFocusChange: { focused = $0 }
                )
                .frame(height: minHeight)
                if text.isEmpty {
                    Text(placeholder)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.inkTertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .strokeBorder(focused ? Theme.accent : Theme.controlRule, lineWidth: focused ? 2 : 1)
            )

            if let c = completion, !c.suggestions.isEmpty {
                SuggestionList(controller: c)
            }
        }
    }
}

extension PromptField where Accessory == EmptyView {
    init(
        title: String,
        text: Binding<String>,
        placeholder: String,
        completion: CompletionController? = nil,
        minHeight: CGFloat = 56
    ) {
        self.init(
            title: title,
            text: text,
            placeholder: placeholder,
            completion: completion,
            minHeight: minHeight
        ) { EmptyView() }
    }
}

struct SuggestionList: View {
    let controller: CompletionController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(controller.suggestions.enumerated()), id: \.element.id) { i, s in
                HStack(spacing: Theme.Space.x4) {
                    Text(s.tag)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.ink)
                    if let a = s.matchedAlias {
                        Text("from \(a)")
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer(minLength: 8)
                    Text(categoryLabel(s.category))
                        .font(Theme.Typo.micro)
                        .foregroundStyle(Theme.inkSecondary)
                    Text(s.count.formatted(.number.notation(.compactName)))
                        .font(Theme.Typo.numberCaption)
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(minWidth: 34, alignment: .trailing)
                }
                .padding(.horizontal, Theme.Space.x4)
                .frame(minHeight: 26)
                .background(i == controller.selected ? Theme.accentWash : Color.clear,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.xs))
                .contentShape(Rectangle())
                .onTapGesture { controller.accept(s) }
                .accessibilityLabel("\(s.tag), \(categoryLabel(s.category)), \(s.count) posts")
                .accessibilityValue(i == controller.selected ? "Selected" : "")
                .accessibilityAddTraits(i == controller.selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { controller.accept(s) }
            }
            Text("↑↓ to choose. Tab or Return inserts. Esc closes.")
                .font(Theme.Typo.micro)
                .foregroundStyle(Theme.inkTertiary)
                .padding(.horizontal, Theme.Space.x4)
                .padding(.top, Theme.Space.x1)
        }
        .padding(Theme.Space.x1)
        .frame(maxWidth: 400, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .shadow(color: Theme.shadow.opacity(0.5), radius: 8, y: 3)
    }

    /// Danbooru categories: 0 general, 1 artist, 3 copyright, 4 character, 5 meta.
    /// A text label replaces the old color-only dots so the category is readable and not color-dependent.
    private func categoryLabel(_ category: Int) -> String {
        switch category {
        case 1: "artist"
        case 3: "copyright"
        case 4: "character"
        case 5: "meta"
        default: "tag"
        }
    }
}
