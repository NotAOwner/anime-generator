import Foundation
import MLX
import MLXNN

/// Pony V7's AuraFlow MMDiT (4 joint blocks + 32 single blocks, 3072 wide, 12 heads), in MLX, from the
/// single-file checkpoint's native keys (`model.double_layers…`). The layer norms have no learned weights,
/// the QK norms are plain LayerNorm over the head, and the feed-forward is SiLU-gated.
public final class AuraFlowDiT {
    private var w: [String: MLXArray]
    /// projections packed to `bits` (see `init`), used by `linear` instead of `w`
    private var qw: [String: (wq: MLXArray, scales: MLXArray, biases: MLXArray?)] = [:]
    private var quantBits: Int? = nil
    private let dtype: DType
    public let doubleLayers: Int
    public let singleLayers: Int
    private let hidden = 3072, heads = 12, headDim = 256, patch = 2, outChannels = 4
    private let posGrid = 96   // positional_encoding is 96 x 96
    private var posCache: [String: MLXArray] = [:]

    /// Fuse the element-wise glue (norm + modulation, gated residuals, SiLU gate) with `MLX.compile`: one kernel
    /// each instead of four to six. Same maths; off: MLXGEN_COMPILE=0.
    public var fuse = ProcessInfo.processInfo.environment["MLXGEN_COMPILE"] != "0"
    private static let fusedNormModulate: ([MLXArray]) -> [MLXArray] = compile { a in
        [MLXFast.layerNorm(a[0], weight: nil, bias: nil, eps: 1e-5) * (1 + a[2].expandedDimensions(axis: 1))
            + a[1].expandedDimensions(axis: 1)]
    }
    private static let fusedGateNorm: ([MLXArray]) -> [MLXArray] = compile { a in
        [MLXFast.layerNorm(a[0] + a[1].expandedDimensions(axis: 1) * a[2], weight: nil, bias: nil, eps: 1e-5)]
    }
    private static let fusedGateAdd: ([MLXArray]) -> [MLXArray] = compile { a in
        [a[0] + a[1].expandedDimensions(axis: 1) * a[2]]
    }
    private static let fusedSwiGLU: ([MLXArray]) -> [MLXArray] = compile { a in [silu(a[0]) * a[1]] }

    public struct Unsupported: LocalizedError {
        public let errorDescription: String?
    }

    /// `quantizeBits`: quantize every 2-D projection while loading (8 = the app's "use less memory": about
    /// 7 GB of weights instead of 14). The 8-bit linears run at roughly the same speed (measured).
    public init(url: URL, dtype: DType = .float16, quantizeBits: Int? = nil) throws {
        var weights: [String: MLXArray] = [:]
        var packed: [String: (wq: MLXArray, scales: MLXArray, biases: MLXArray?)] = [:]
        var all = try loadArrays(url: url)
        for k in Array(all.keys) {
            var key = k
            for prefix in ["model.diffusion_model.", "diffusion_model.", "model."] where key.hasPrefix(prefix) {
                key = String(key.dropFirst(prefix.count))
                break
            }
            guard let v = all.removeValue(forKey: k) else { continue }
            if let bits = quantizeBits, key.hasSuffix(".weight"), v.ndim == 2, v.dim(1) % 64 == 0 {
                let q = quantized(v.asType(dtype), groupSize: 64, bits: bits)
                eval([q.wq, q.scales] + (q.biases.map { [$0] } ?? []))
                packed[key] = (q.wq, q.scales, q.biases)
            } else {
                weights[key] = v.asType(dtype)
            }
        }
        func has(_ key: String) -> Bool { weights[key] != nil || packed[key] != nil }
        guard has("double_layers.0.attn.w1q.weight"), weights["init_x_linear.weight"] != nil,
              weights["positional_encoding"] != nil, weights["register_tokens"] != nil
        else { throw Unsupported(errorDescription: "\(url.lastPathComponent) isn't an AuraFlow model") }
        var d = 0
        while has("double_layers.\(d).attn.w1q.weight") { d += 1 }
        var s = 0
        while has("single_layers.\(s).attn.w1q.weight") { s += 1 }
        doubleLayers = d
        singleLayers = s
        w = weights
        qw = packed
        self.quantBits = quantizeBits
        self.dtype = dtype
        eval(Array(w.values))
        Memory.clearCache()
    }

    // MARK: layers

    private func linear(_ x: MLXArray, _ name: String) -> MLXArray {
        let key = name + ".weight"
        if let q = qw[key], let bits = quantBits {
            var y = quantizedMM(x, q.wq, scales: q.scales, biases: q.biases, transpose: true, groupSize: 64, bits: bits)
            if let b = w[name + ".bias"] { y = y + b }
            return y
        }
        var y = matmul(x, w[key]!.T)
        if let b = w[name + ".bias"] { y = y + b }
        return y
    }

    private func layerNorm(_ x: MLXArray) -> MLXArray {
        MLXFast.layerNorm(x, weight: nil, bias: nil, eps: 1e-5)
    }

    private func modulate(_ x: MLXArray, _ shift: MLXArray, _ scale: MLXArray) -> MLXArray {
        x * (1 + scale.expandedDimensions(axis: 1)) + shift.expandedDimensions(axis: 1)
    }

    /// The six (shift, scale, gate) chunks of a modulation linear, from the timestep embedding.
    private func modulation(_ temb: MLXArray, _ name: String, chunks: Int) -> [MLXArray] {
        let e = linear(silu(temb), name)
        return split(e, parts: chunks, axis: -1).map { $0 }
    }

    /// Q, K, V of one attention path: [1, heads, L, headDim], with the plain (no affine) LayerNorm on Q and K.
    private func qkv(_ x: MLXArray, _ p: String) -> (MLXArray, MLXArray, MLXArray) {
        let n = x.dim(0), l = x.dim(1)
        var q = linear(x, p + "q").reshaped(n, l, heads, headDim)
        var k = linear(x, p + "k").reshaped(n, l, heads, headDim)
        let v = linear(x, p + "v").reshaped(n, l, heads, headDim).transposed(0, 2, 1, 3)
        q = layerNorm(q).transposed(0, 2, 1, 3)
        k = layerNorm(k).transposed(0, 2, 1, 3)
        return (q, k, v)
    }

    private func attend(_ q: MLXArray, _ k: MLXArray, _ v: MLXArray) -> MLXArray {
        let o = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: v,
                                                  scale: 1 / Float(headDim).squareRoot(), mask: nil)
        let n = o.dim(0), l = o.dim(2)
        return o.transposed(0, 2, 1, 3).reshaped(n, l, heads * headDim)
    }

    private func mlp(_ x: MLXArray, _ p: String) -> MLXArray {
        let a = linear(x, p + "c_fc1"), b = linear(x, p + "c_fc2")
        return linear(fuse ? Self.fusedSwiGLU([a, b])[0] : silu(a) * b, p + "c_proj")
    }

    /// layerNorm(x) · (1 + scale) + shift
    private func normModulate(_ x: MLXArray, _ shift: MLXArray, _ scale: MLXArray) -> MLXArray {
        fuse ? Self.fusedNormModulate([x, shift, scale])[0] : modulate(layerNorm(x), shift, scale)
    }

    /// layerNorm(res + gate · y)
    private func gateNorm(_ res: MLXArray, _ gate: MLXArray, _ y: MLXArray) -> MLXArray {
        fuse ? Self.fusedGateNorm([res, gate, y])[0] : layerNorm(res + gate.expandedDimensions(axis: 1) * y)
    }

    /// res + gate · y
    private func gateAdd(_ res: MLXArray, _ gate: MLXArray, _ y: MLXArray) -> MLXArray {
        fuse ? Self.fusedGateAdd([res, gate, y])[0] : res + gate.expandedDimensions(axis: 1) * y
    }

    // MARK: positions

    /// Centred h x w window of the learned 96 x 96 positional grid, flattened row-major.
    private func positional(h: Int, w: Int) -> MLXArray {
        let key = "\(h)x\(w)"
        if let p = posCache[key] { return p }
        let startH = posGrid / 2 - h / 2, startW = posGrid / 2 - w / 2
        var indices = [Int32]()
        indices.reserveCapacity(h * w)
        for i in 0 ..< h {
            for j in 0 ..< w { indices.append(Int32((startH + i) * posGrid + startW + j)) }
        }
        let p = self.w["positional_encoding"]![0, MLXArray(indices)]   // [h*w, hidden]
        posCache[key] = p
        return p
    }

    // MARK: forward

    /// `x` [N, 4, H, W] latents, `timesteps` [N] in 0...1, `context` [N, L, 2048] UMT5 states -> [N, 4, H, W].
    public func callAsFunction(_ xIn: MLXArray, timesteps: MLXArray, context: MLXArray,
                               debug: ((String, MLXArray) -> Void)? = nil) -> MLXArray {
        let (n, ch, hh, ww) = (xIn.dim(0), xIn.dim(1), xIn.dim(2), xIn.dim(3))
        let h = hh / patch, wd = ww / patch
        var x = xIn.asType(dtype)
        x = x.reshaped(n, ch, h, patch, wd, patch).transposed(0, 2, 4, 1, 3, 5).reshaped(n, h * wd, ch * patch * patch)
        x = linear(x, "init_x_linear")
        x = x + positional(h: h, w: wd)
        debug?("patch", x)

        var c = linear(context.asType(dtype), "cond_seq_linear")
        let registers = w["register_tokens"]!.reshaped(1, 8, hidden)
        c = concatenated([broadcast(registers, to: [n, 8, hidden]), c], axis: 1)

        // timestep: 1000-scaled [cos, sin], 256 wide
        let half = 128
        let freqs = MLXArray((0 ..< half).map { 1000 * exp(-Float(log(10000.0)) * Float($0) / Float(half)) })
        let args = timesteps.asType(.float32).expandedDimensions(axis: 1) * freqs.expandedDimensions(axis: 0)
        let tFreq = concatenated([cos(args), sin(args)], axis: -1).asType(dtype)
        let temb = linear(silu(linear(tFreq, "t_embedder.mlp.0")), "t_embedder.mlp.2")
        debug?("temb", temb)

        for i in 0 ..< doubleLayers {
            let p = "double_layers.\(i)."
            let xm = modulation(temb, p + "modX.1", chunks: 6)
            let cm = modulation(temb, p + "modC.1", chunks: 6)
            let xres = x, cres = c
            let nx = normModulate(x, xm[0], xm[1])
            let nc = normModulate(c, cm[0], cm[1])
            let (xq, xk, xv) = qkv(nx, p + "attn.w2")
            let (cq, ck, cv) = qkv(nc, p + "attn.w1")
            let q = concatenated([cq, xq], axis: 2)   // text first, image second
            let k = concatenated([ck, xk], axis: 2)
            let v = concatenated([cv, xv], axis: 2)
            let o = attend(q, k, v)
            let lc = c.dim(1)
            let cAttn = linear(o[0..., 0 ..< lc, 0...], p + "attn.w1o")
            let xAttn = linear(o[0..., lc..., 0...], p + "attn.w2o")
            c = gateNorm(cres, cm[2], cAttn)
            c = gateAdd(cres, cm[5], mlp(modulate(c, cm[3], cm[4]), p + "mlpC."))
            x = gateNorm(xres, xm[2], xAttn)
            x = gateAdd(xres, xm[5], mlp(modulate(x, xm[3], xm[4]), p + "mlpX."))
            if i == 0 || i == doubleLayers - 1 { debug?("double\(i)_c", c); debug?("double\(i)_x", x) }
        }

        if singleLayers > 0 {
            let lc = c.dim(1)
            var cx = concatenated([c, x], axis: 1)
            for i in 0 ..< singleLayers {
                let p = "single_layers.\(i)."
                let m = modulation(temb, p + "modCX.1", chunks: 6)
                let res = cx
                let nx = normModulate(cx, m[0], m[1])
                let (q, k, v) = qkv(nx, p + "attn.w1")
                cx = gateNorm(res, m[2], linear(attend(q, k, v), p + "attn.w1o"))
                cx = gateAdd(res, m[5], mlp(modulate(cx, m[3], m[4]), p + "mlp."))
                if i == 0 || i == singleLayers - 1 { debug?("single\(i)", cx) }
            }
            x = cx[0..., lc..., 0...]
        }

        let fm = modulation(temb, "modF.1", chunks: 2)
        x = modulate(x, fm[0], fm[1])
        debug?("norm_out", x)
        x = linear(x, "final_linear")
        debug?("proj_out", x)
        x = x.reshaped(n, h, wd, patch, patch, outChannels).transposed(0, 5, 1, 3, 2, 4)
            .reshaped(n, outChannels, h * patch, wd * patch)
        debug?("final", x)
        return x
    }

    /// Debug: the named intermediates of one forward, for the reference check.
    public func debugStates(_ x: MLXArray, timesteps: MLXArray, context: MLXArray) -> [String: MLXArray] {
        var out: [String: MLXArray] = [:]
        _ = callAsFunction(x, timesteps: timesteps, context: context) { name, value in
            if ["patch", "temb", "double0_c", "double0_x", "double3_c", "double3_x", "single0", "single31", "norm_out", "proj_out", "final"]
                .contains(name) { out[name] = value }
        }
        return out
    }
}
