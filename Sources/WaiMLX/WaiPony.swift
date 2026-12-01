import Foundation
import MLX
import MLXNN
import MLXRandom

public struct PonyParameters: Sendable {
    public var prompt: String
    public var negativePrompt = ""
    public var width = 1024
    public var height = 1024
    /// Pony V7 recommends at least 30 steps.
    public var steps = 30
    public var cfg: Float = 5.5
    public var seed: Int64 = 42
    /// The FlowMatchEulerDiscreteScheduler's shift from the model's scheduler_config.
    public var shift: Float = 1.73
    /// Pony V7's official ComfyUI workflow uses 768 (base AuraFlow uses 256).
    public var maxSequenceLength = 768
    /// EasyCache reuse threshold (the app's "step cache"); nil = off.
    public var stepCache: Float? = nil
    /// img2img: RGB8 image of width x height; `strength` = denoise (hi-res fix, Upscale, face repair)
    public var initImage: Data? = nil
    public var strength: Float = 0.75
    /// with `initImage`: one byte per pixel, 255 = repaint (masked img2img, as WAI-ANIMA's face repair)
    public var mask: Data? = nil

    public init(prompt: String) { self.prompt = prompt }
}

public struct WaiPonyError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Pony V7 (AuraFlow) text-to-image on MLX: UMT5 text encoder, 4 MMDiT + 32 single DiT blocks, the model's
/// SDXL-style VAE, and the FlowMatchEulerDiscrete schedule with shift 1.73. The latent format is SDXL's
/// (scale 0.13025, no shift), so the live preview and the hi-res/face-repair paths reuse the SDXL helpers.
public final class WaiPony {
    public let dit: AuraFlowDiT
    public let textEncoder: UMT5Encoder
    let vae: Autoencoder
    public let tokenizer: PonyTokenizer
    /// Pony V7's scheduler shift.
    static let shift: Float = 1.73
    private var condCache: [(String, MLXArray)] = []
    public private(set) var lastTimings: (encode: Double, sample: Double, decode: Double) = (0, 0, 0)
    public private(set) var lastSkippedSteps = 0

    /// The tokenizer.json shipped in WaiMLX's resources.
    public static var tokenizerURL: URL? {
        Bundle.module.url(forResource: "pony_v7_tokenizer", withExtension: "json", subdirectory: "Resources")
    }

    public init(diffusionModel: URL, textEncoder teURL: URL, vae vaeURL: URL,
                tokenizer tokenizerURL: URL? = nil, dtype: DType = .float16, ditBits: Int? = nil) throws {
        dit = try AuraFlowDiT(url: diffusionModel, dtype: dtype, quantizeBits: ditBits)
        textEncoder = try UMT5Encoder(url: teURL, dtype: .float32)
        guard let tokenizerURL = tokenizerURL
            ?? Self.tokenizerURL
        else { throw WaiPonyError("the Pony V7 tokenizer is missing") }
        tokenizer = try PonyTokenizer(url: tokenizerURL)
        let config = try JSONDecoder().decode(AutoencoderConfiguration.self, from: Data("""
            {"in_channels": 3, "out_channels": 3, "latent_channels": 4, "block_out_channels": [128, 256, 512, 512],
             "layers_per_block": 2, "norm_num_groups": 32, "scaling_factor": 0.13025}
            """.utf8))
        vae = try loadLDMVAE(try loadArrays(url: vaeURL), prefix: "", configuration: config, dtype: .float32)
        Memory.cacheLimit = (Int(ProcessInfo.processInfo.environment["MLXGEN_CACHE_LIMIT_GB"] ?? "") ?? 2) << 30
    }

    // MARK: schedule

    /// FlowMatchEulerDiscreteScheduler with `shift`: `sigma_min` is the shifted 1/1000 timestep (not 0),
    /// the inference schedule is linspace(1000, sigma_min*1000, steps), shifted, plus the terminal 0.
    public static func sigmas(steps n: Int, shift: Float = 1.73) -> [Float] {
        guard n > 0 else { return [] }
        func shifted(_ t: Float) -> Float { shift * t / (1 + (shift - 1) * t) }
        let sigmaMin = shifted(0.001)
        var out: [Float] = []
        out.reserveCapacity(n + 1)
        for i in 0 ..< n {
            let t = n == 1 ? 1 : 1 + (sigmaMin - 1) * Float(i) / Float(n - 1)
            out.append(shifted(t))
        }
        out.append(0)
        return out
    }

    // MARK: text, latents

    static let minSequenceLength = 256

    func condition(_ text: String, maxSequenceLength: Int = 768) -> MLXArray {
        if let hit = condCache.first(where: { $0.0 == text }) { return hit.1 }
        // UMT5 reads plain text: turn the A1111 weight syntax into words, as the Z-Image path does
        let plain = PromptAttention.parse(text).map(\.0).joined()
        // AuraFlow's text context is padded to 256 tokens (diffusers' max_sequence_length); a longer prompt
        // grows it up to `maxSequenceLength`. Every extra padded token costs attention and matmul time.
        var ids = tokenizer.encode(plain, maxLength: maxSequenceLength)
        let real = ids.firstIndex(of: PonyTokenizer.padID) ?? ids.count
        ids = Array(ids.prefix(max(Self.minSequenceLength, real)))
        let c = textEncoder(ids)
        condCache.append((text, c))
        if condCache.count > 4 { condCache.removeFirst() }
        return c
    }

    /// Sampler latent [1, 4, h, w] -> RGB8 [8h, 8w, 3].
    public func decode(_ latent: MLXArray) -> MLXArray {
        let img = decodeRaw(latent).transposed(0, 2, 3, 1)   // back to NHWC for RGBImage
        let out = (clip(img / 2 + 0.5, min: 0, max: 1) * 255).round().asType(.uint8)[0]
        eval(out)
        return out
    }

    /// The VAE alone: sampler latent [1, 4, h, w] -> [1, 3, 8h, 8w] in -1...1 (for parity checks).
    public func decodeRaw(_ latent: MLXArray) -> MLXArray {
        let z = latent.transposed(0, 2, 3, 1)   // the VAE works in NHWC
        return vae.decode(z.asType(.float32)).asType(.float32).transposed(0, 3, 1, 2)
    }

    /// RGB8 [H, W, 3] -> sampler latent [1, 4, H/8, W/8] (the VAE's mean, scaled).
    func encode(_ rgb: MLXArray) -> MLXArray {
        let x = (rgb.asType(.float32) / 255 * 2 - 1)[.newAxis].asType(.bfloat16)
        let (mean, _) = vae.encode(x)
        // Autoencoder.encode already applies the VAE's scaling factor (0.13025)
        return mean.asType(.float32).transposed(0, 3, 1, 2)
    }

    /// SDXL latent preview projection (ComfyUI latent_formats.SDXL): RGB8 [h, w, 3].
    func preview(_ latent: MLXArray) -> MLXArray {
        let factors = MLXArray(converting: [
            0.3651, 0.4232, 0.4341,
            -0.2533, -0.0042, 0.1068,
            0.1076, 0.1111, -0.0362,
            -0.3165, -0.2492, -0.2188,
        ]).reshaped(4, 3)
        let bias = MLXArray(converting: [0.1084, -0.0175, -0.0011])
        let rgb = matmul(latent[0].transposed(1, 2, 0).asType(.float32), factors) + bias
        return (clip((rgb + 1) / 2, min: 0, max: 1) * 255).round().asType(.uint8)
    }

    // MARK: generate

    /// Text to image; returns RGB8 [height, width, 3]. `noise` [1, 4, H/8, W/8] replaces the seeded start noise
    /// (to compare with the diffusers pipeline on the same noise). `progress(step, total)`.
    public func generate(_ p: PonyParameters, noise: MLXArray? = nil, isCancelled: () -> Bool = { false },
                         preview: ((MLXArray) -> Void)? = nil,
                         progress: (Int, Int) -> Void = { _, _ in }) throws -> MLXArray {
        defer { Memory.clearCache() }
        guard p.width % 16 == 0, p.height % 16 == 0 else { throw WaiPonyError("width and height must be multiples of 16") }
        let (h, w) = (p.height / 8, p.width / 8)
        var sigmas = Self.sigmas(steps: p.steps, shift: p.shift)
        var initLatent = MLXArray.zeros([1, 4, h, w])
        var mask: MLXArray? = nil
        if let initImage = p.initImage {
            guard initImage.count == p.width * p.height * 3 else { throw WaiPonyError("init image size mismatch") }
            initLatent = encode(MLXArray(initImage, [p.height, p.width, 3], type: UInt8.self))
            if p.strength < 1 {   // run the last steps × strength of the schedule
                let total = sigmas.count - 1
                var tEnc = Int(Float(total) * p.strength)
                if tEnc >= total { tEnc = total - 1 }
                sigmas = Array(sigmas[(total - tEnc - 1)...])
            }
            if let m = p.mask {
                guard m.count == p.width * p.height else { throw WaiPonyError("mask size mismatch") }
                let full = (MLXArray(m, [p.height, p.width], type: UInt8.self).asType(.float32) / 255).round()
                let lm = full.reshaped(h, 8, w, 8).max(axes: [1, 3]).reshaped(1, 1, h, w)
                if lm.min().item(Float.self) < 1 { mask = lm }
            }
        }
        let tEncode = Date()
        let cond = condition(p.prompt, maxSequenceLength: p.maxSequenceLength)
        let uncond: MLXArray? = p.cfg > 1
            ? (p.negativePrompt.isEmpty ? MLXArray.zeros(like: cond) : condition(p.negativePrompt, maxSequenceLength: p.maxSequenceLength)) : nil
        if let uncond { eval(uncond) }
        lastTimings.encode = Date().timeIntervalSince(tEncode)
        let tSample = Date()

        let keys = MLXRandom.split(key: MLXRandom.key(UInt64(bitPattern: p.seed)), into: sigmas.count + 1)
        let start = noise ?? MLXRandom.normal([1, 4, h, w], key: keys[0])
        var x = initLatent * (1 - sigmas[0]) + start * sigmas[0]
        eval(x)

        func denoise(_ x: MLXArray, _ sigma: Float) -> MLXArray {
            let t = MLXArray([sigma])
            var d: MLXArray
            if let uncond {
                // two passes: batching the branches was slower on Apple silicon (5.2 vs 4.0 s/step)
                let c = dit(x, timesteps: t, context: cond)
                eval(c)
                let u = dit(x, timesteps: t, context: uncond)
                d = u + p.cfg * (c - u)
            } else {
                d = dit(x, timesteps: t, context: cond)
            }
            if let mask { d = d * mask + initLatent * (1 - mask) }
            return d
        }

        let totalSteps = sigmas.count - 1   // img2img runs only the last strength × steps of the schedule
        progress(0, totalSteps)
        let cache = p.stepCache.map { StepCache(threshold: $0, sigmas: sigmas) }
        lastSkippedSteps = 0
        for i in 0 ..< totalSteps {
            if isCancelled() { throw WaiCancelled() }
            let d = cache.map { c in c(x, sigma: sigmas[i]) { denoise(x, sigmas[i]) } } ?? denoise(x, sigmas[i])
            let next = sigmas[i + 1]
            x = x + (next - sigmas[i]) * d
            if let preview { preview(self.preview(x)) }
            progress(i + 1, totalSteps)
            eval(x)
        }
        lastSkippedSteps = cache?.skipped ?? 0
        lastTimings.sample = Date().timeIntervalSince(tSample)
        let tDecode = Date()
        let image = decode(x)
        lastTimings.decode = Date().timeIntervalSince(tDecode)
        return image
    }
}

extension WaiPony {
    /// Face repair like the other engines (ADetailer geometry), each crop repainted with Pony's masked img2img.
    public func repairFaces(
        rgb: Data, width: Int, height: Int, faces: [FaceBox], _ p: PonyParameters, settings s: FaceRepairSettings,
        isCancelled: () -> Bool = { false }, progress: (Int, Int, Int) -> Void = { _, _, _ in }
    ) throws -> Data {
        let size = s.inpaintSize
        return try FaceRepairGeometry.apply(rgb: rgb, width: width, height: height, faces: faces, settings: s) { crop, mask, i in
            var q = p
            q.width = size
            q.height = size
            q.initImage = Data(crop)
            q.mask = Data(mask.map { $0 > 0 ? 255 : 0 })
            q.strength = s.strength
            q.seed = p.seed &+ Int64(i)
            let out = try generate(q, isCancelled: isCancelled) { progress(i, $0, $1) }
            return out.asArray(UInt8.self)
        }
    }
}
