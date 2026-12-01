import Foundation

/// Pony V7's text tokenizer: the SentencePiece BPE from its `tokenizer.json` (32,000 pieces, Metaspace,
/// byte fallback, `</s>` appended). Prompt tags and weights go through `PromptAttention` before this, like the
/// other engines.
public final class PonyTokenizer {
    public static let padID: Int32 = 0
    public static let eosID: Int32 = 2
    private static let metaspace = "▁"

    private let vocab: [String: Int32]
    /// "piece piece" -> merge rank
    private let ranks: [String: Int]
    private let specials: [String: Int32]
    private let specialsLongestFirst: [String]
    private var byteTokens = [UInt8: Int32]()

    public struct Unsupported: LocalizedError {
        public let errorDescription: String?
    }

    public init(url: URL) throws {
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let model = root["model"] as? [String: Any],
              let pieces = model["vocab"] as? [String: Int],
              let merges = model["merges"] as? [String]
        else { throw Unsupported(errorDescription: "\(url.lastPathComponent) isn't a tokenizer.json") }
        var vocab = [String: Int32]()
        vocab.reserveCapacity(pieces.count)
        for (piece, id) in pieces { vocab[piece] = Int32(id) }
        var ranks = [String: Int]()
        ranks.reserveCapacity(merges.count)
        for (i, merge) in merges.enumerated() { ranks[merge] = i }
        var specials = [String: Int32]()
        for token in root["added_tokens"] as? [[String: Any]] ?? [] {
            if let content = token["content"] as? String, let id = token["id"] as? Int { specials[content] = Int32(id) }
        }
        self.vocab = vocab
        self.ranks = ranks
        self.specials = specials
        specialsLongestFirst = specials.keys.sorted { $0.count > $1.count }
        for b in 0 ..< 256 {
            byteTokens[UInt8(b)] = vocab[String(format: "<0x%02X>", b)]
        }
    }

    /// Token ids of `text`, ending with `</s>` and padded with the pad token to `maxLength`.
    public func encode(_ text: String, maxLength: Int = 768) -> [Int32] {
        var ids: [Int32] = []
        // The few special tokens (</s>, <s>, <extra_id_N>) are kept as themselves; the rest is one BPE word.
        var piece = ""
        func flushText() {
            guard !piece.isEmpty else { return }
            ids.append(contentsOf: encodeText(piece))
            piece = ""
        }
        var rest = Substring(text)
        while !rest.isEmpty {
            if let special = specialsLongestFirst.first(where: { rest.hasPrefix($0) }) {
                flushText()
                ids.append(specials[special]!)
                rest = rest.dropFirst(special.count)
            } else {
                piece.append(rest.removeFirst())
            }
        }
        flushText()
        ids.append(Self.eosID)
        if ids.count > maxLength { ids.removeLast(ids.count - maxLength) }
        if ids.count < maxLength { ids.append(contentsOf: repeatElement(Self.padID, count: maxLength - ids.count)) }
        return ids
    }

    /// Metaspace pre-tokenization (prepend one `▁`, spaces to `▁`, no splitting), then BPE over the characters.
    private func encodeText(_ text: String) -> [Int32] {
        guard !text.isEmpty else { return [] }
        var symbols = Array(Self.metaspace + text.replacingOccurrences(of: " ", with: Self.metaspace)).map { String($0) }
        while symbols.count > 1 {
            // the adjacent pair with the best (lowest) merge rank; unknown pairs never merge
            var best: (rank: Int, i: Int)? = nil
            for i in 0 ..< symbols.count - 1 {
                if let rank = ranks[symbols[i] + " " + symbols[i + 1]], best == nil || rank < best!.rank {
                    best = (rank, i)
                }
            }
            guard let (_, index) = best else { break }
            let pair = (symbols[index], symbols[index + 1])
            var merged: [String] = []
            var i = 0
            while i < symbols.count {
                if i < symbols.count - 1, symbols[i] == pair.0, symbols[i + 1] == pair.1 {
                    merged.append(pair.0 + pair.1)
                    i += 2
                } else {
                    merged.append(symbols[i])
                    i += 1
                }
            }
            symbols = merged
        }
        var ids: [Int32] = []
        for symbol in symbols {
            if let id = vocab[symbol] {
                ids.append(id)
            } else if let fallback = byteIDs(symbol) {
                ids.append(contentsOf: fallback)
            } else {
                ids.append(Self.padID)   // <unk>
            }
        }
        return ids
    }

    private func byteIDs(_ symbol: String) -> [Int32]? {
        var ids: [Int32] = []
        for byte in symbol.utf8 {
            guard let id = byteTokens[byte] else { return nil }
            ids.append(id)
        }
        return ids.isEmpty ? nil : ids
    }
}
