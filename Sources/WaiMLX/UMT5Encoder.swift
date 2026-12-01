import Foundation
import MLX
import MLXNN

/// The UMT5-XXL text encoder Pony V7 uses (config: 24 layers, 2048 hidden, 32 heads, 5120 FFN, gated GELU).
/// UMT5 differs from T5 in three ways that matter here: every layer has its own relative-position bias,
/// the layer norms are RMSNorm, and the attention scores are not scaled by 1/sqrt(d) (the scale is 1).
/// Padding is masked, and padded positions come out zeroed, as the AuraFlow pipeline expects.
public final class UMT5Encoder {
    private var w: [String: MLXArray]
    private let dtype: DType
    public let layers: Int
    public let hidden: Int
    public let heads: Int
    public let headDim: Int
    private var bucketsCache: [Int: MLXArray] = [:]

    public struct Unsupported: LocalizedError {
        public let errorDescription: String?
    }

    public init(url: URL, dtype: DType = .float16) throws {
        var weights: [String: MLXArray] = [:]
        for (k, v) in try loadArrays(url: url) {
            var key = k
            for prefix in ["text_encoder.", "model."] where key.hasPrefix(prefix) {
                key = String(key.dropFirst(prefix.count))
                break
            }
            weights[key] = v.asType(dtype)
        }
        guard let embedding = weights["shared.weight"],
              let q = weights["encoder.block.0.layer.0.SelfAttention.q.weight"],
              let bias = weights["encoder.block.0.layer.0.SelfAttention.relative_attention_bias.weight"]
        else { throw Unsupported(errorDescription: "\(url.lastPathComponent) isn't a UMT5 text encoder") }
        var n = 0
        while weights["encoder.block.\(n).layer.0.SelfAttention.q.weight"] != nil { n += 1 }
        layers = n
        hidden = embedding.dim(1)
        heads = q.dim(0) / 64
        headDim = q.dim(0) / heads
        _ = bias
        w = weights
        self.dtype = dtype
        eval(Array(w.values))
        Memory.clearCache()
    }

    /// Debug: the input embedding and the state after each layer index in `stop` (0-based), before the final norm.
    public func debugStates(_ ids: [Int32], stop: Set<Int>) -> [Int: MLXArray] {
        let n = ids.count
        var x = w["shared.weight"]![MLXArray(ids)][.newAxis].asType(dtype)
        var mask = ids.map { $0 == 0 ? 0 : 1 }
        if mask.allSatisfy({ $0 == 1 }) { mask = [] }
        var out: [Int: MLXArray] = [-1: x]
        for i in 0 ..< layers {
            let p = "encoder.block.\(i)"
            let h = rms(x, p + ".layer.0.layer_norm.weight")
            x = x + attention(h, p + ".layer.0.SelfAttention", mask: mask, length: n)
            let h2 = rms(x, p + ".layer.1.layer_norm.weight")
            x = x + linear(gelu(h2, p + ".layer.1.DenseReluDense.wi_0") * linear(h2, p + ".layer.1.DenseReluDense.wi_1"),
                           p + ".layer.1.DenseReluDense.wo")
            if stop.contains(i) { out[i] = x }
        }
        return out
    }

    /// `ids` includes padding; returns [1, length, hidden] with the padded rows zeroed.
    public func callAsFunction(_ ids: [Int32]) -> MLXArray {
        let n = ids.count
        var x = w["shared.weight"]![MLXArray(ids)][.newAxis].asType(dtype)   // [1, n, hidden]
        var mask = ids.map { $0 == 0 ? 0 : 1 }
        if mask.allSatisfy({ $0 == 1 }) { mask = [] }   // no padding: skip the additive mask
        for i in 0 ..< layers {
            let p = "encoder.block.\(i)"
            let h = rms(x, p + ".layer.0.layer_norm.weight")
            x = x + attention(h, p + ".layer.0.SelfAttention", mask: mask, length: n)
            let h2 = rms(x, p + ".layer.1.layer_norm.weight")
            x = x + linear(gelu(h2, p + ".layer.1.DenseReluDense.wi_0") * linear(h2, p + ".layer.1.DenseReluDense.wi_1"),
                           p + ".layer.1.DenseReluDense.wo")
        }
        x = rms(x, "encoder.final_layer_norm.weight")
        if !mask.isEmpty {
            x = x * MLXArray(mask, [1, n, 1]).asType(dtype)
        }
        return x
    }

    private func linear(_ x: MLXArray, _ name: String) -> MLXArray {
        matmul(x, w[name + ".weight"]!.T)
    }

    /// UMT5's RMSNorm computes the variance in float32 (transformers casts half inputs up), then scales.
    private func rms(_ x: MLXArray, _ name: String) -> MLXArray {
        let x = x.asType(.float32)
        let variance = mean(x * x, axis: -1, keepDims: true)
        let y = x * rsqrt(variance + 1e-6) * w[name]!.asType(.float32)
        return y.asType(dtype)
    }

    private func gelu(_ x: MLXArray, _ name: String) -> MLXArray {
        geluApproximate(linear(x, name))   // T5's "gelu_new"
    }

    private func attention(_ x: MLXArray, _ p: String, mask: [Int], length: Int) -> MLXArray {
        let n = x.dim(0), l = x.dim(1)
        var q = linear(x, p + ".q").reshaped(n, l, heads, headDim).transposed(0, 2, 1, 3)
        var k = linear(x, p + ".k").reshaped(n, l, heads, headDim).transposed(0, 2, 1, 3)
        let v = linear(x, p + ".v").reshaped(n, l, heads, headDim).transposed(0, 2, 1, 3)
        // the relative-position bias of this layer, [1, heads, L, L]
        var bias = w[p + ".relative_attention_bias.weight"]![buckets(length)].transposed(2, 0, 1)
            .expandedDimensions(axis: 0)
        if !mask.isEmpty {
            let pad = MLXArray(mask.map { $0 == 1 ? Float(0) : -30000 })[.newAxis, .newAxis, .newAxis, 0...]
            bias = (bias + pad).asType(dtype)
        }
        bias = bias.asType(dtype)
        var scores = matmul(q, k.transposed(0, 1, 3, 2))   // UMT5's scale is 1
        scores = scores + bias
        let probs = softmax(scores.asType(.float32), axis: -1).asType(dtype)
        let o = matmul(probs, v)
        return linear(o.transposed(0, 2, 1, 3).reshaped(n, l, heads * headDim), p + ".o")
    }

    /// The T5 relative-position bucket for every (query, key) pair, as [L, L] int32. The query is the
    /// first index, the key the second: bucket 0..31, half of them for exact nearby offsets, half logarithmic.
    private func buckets(_ length: Int) -> MLXArray {
        if let b = bucketsCache[length] { return b }
        var values = [Int32](repeating: 0, count: length * length)
        for i in 0 ..< length {
            for j in 0 ..< length {
                let relative = j - i
                let positive = relative > 0
                let distance = abs(relative)
                var bucket = positive ? 16 : 0
                if distance < 8 {
                    bucket += distance
                } else {
                    let logRatio = log(Double(distance) / 8) / log(128.0 / 8.0) * 8
                    bucket += min(8 + Int(logRatio), 15)
                }
                values[i * length + j] = Int32(bucket)
            }
        }
        let b = MLXArray(values, [length, length])
        bucketsCache[length] = b
        return b
    }
}
