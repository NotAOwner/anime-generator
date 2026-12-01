import json, os, torch, sys
from pathlib import Path
from safetensors.torch import load_file, save_file
from tokenizers import Tokenizer
from transformers import UMT5Config, UMT5EncoderModel
from diffusers import AuraFlowTransformer2DModel, AutoencoderKL

ROOT = Path(os.environ.get("PONY_MODELS", str(Path.home() / "ComfyUI-Shared/models")))
OUT = Path(os.environ.get("PONY_REF_DIR", "/tmp/pony-ref"))
DEV = "mps"
DT = torch.float16

prompt = sys.argv[1] if len(sys.argv) > 1 else "1girl, solo, long hair, smile, outdoors, sky, masterpiece, best quality"

# tokenizer
tok = Tokenizer.from_file(str(ROOT / "pony-v7-tokenizer/tokenizer.json"))
enc = tok.encode(prompt)
ids = enc.ids
print("tokens", ids)
mask = [1] * len(ids)

# text encoder
te_cfg = UMT5Config(**{k: v for k, v in json.load(open(OUT / "te_config.json")).items() if not k.startswith("_")})
te = UMT5EncoderModel(te_cfg)
sd = load_file(str(ROOT / "text_encoders/umt5_xxl_fp16.safetensors"))
missing, unexpected = te.load_state_dict(sd, strict=False)
print("TE missing", [k for k in missing if "decoder" not in k][:5], "unexpected", unexpected[:5])
te = te.to(DEV, DT).eval()
L = 768
input_ids = torch.tensor([ids + [0] * (L - len(ids))], device=DEV)
attn = torch.tensor([mask + [0] * (L - len(ids))], device=DEV)
with torch.no_grad():
    cond = te(input_ids=input_ids, attention_mask=attn).last_hidden_state
    cond = cond * attn.unsqueeze(-1).to(cond.dtype)
print("cond", cond.shape, cond.dtype, cond.float().abs().mean().item())
del te, sd
torch.mps.empty_cache()

# transformer
cfg = {k: v for k, v in json.load(open(OUT / "transformer_config.json")).items() if not k.startswith("_")}
tr = AuraFlowTransformer2DModel(**cfg).to(DT)
sd = load_file(str(ROOT / "diffusion_models/pony-v7-base.safetensors"))
sd = {k.removeprefix("model."): v for k, v in sd.items()}
mapped = {}
for k, v in sd.items():
    if k.startswith("double_layers."):
        i, rest = k.split(".")[1], ".".join(k.split(".")[2:])
        m = {
            "attn.w1q.weight": "attn.add_q_proj.weight", "attn.w1k.weight": "attn.add_k_proj.weight",
            "attn.w1v.weight": "attn.add_v_proj.weight", "attn.w1o.weight": "attn.to_add_out.weight",
            "attn.w2q.weight": "attn.to_q.weight", "attn.w2k.weight": "attn.to_k.weight",
            "attn.w2v.weight": "attn.to_v.weight", "attn.w2o.weight": "attn.to_out.0.weight",
            "mlpC.c_fc1.weight": "ff_context.linear_1.weight", "mlpC.c_fc2.weight": "ff_context.linear_2.weight",
            "mlpC.c_proj.weight": "ff_context.out_projection.weight",
            "mlpX.c_fc1.weight": "ff.linear_1.weight", "mlpX.c_fc2.weight": "ff.linear_2.weight",
            "mlpX.c_proj.weight": "ff.out_projection.weight",
            "modC.1.weight": "norm1_context.linear.weight", "modX.1.weight": "norm1.linear.weight",
        }[rest]
        mapped[f"joint_transformer_blocks.{i}.{m}"] = v
    elif k.startswith("single_layers."):
        i, rest = k.split(".")[1], ".".join(k.split(".")[2:])
        m = {
            "attn.w1q.weight": "attn.to_q.weight", "attn.w1k.weight": "attn.to_k.weight",
            "attn.w1v.weight": "attn.to_v.weight", "attn.w1o.weight": "attn.to_out.0.weight",
            "mlp.c_fc1.weight": "ff.linear_1.weight", "mlp.c_fc2.weight": "ff.linear_2.weight",
            "mlp.c_proj.weight": "ff.out_projection.weight", "modCX.1.weight": "norm1.linear.weight",
        }[rest]
        mapped[f"single_transformer_blocks.{i}.{m}"] = v
    elif k == "init_x_linear.weight":
        mapped["pos_embed.proj.weight"] = v
    elif k == "init_x_linear.bias":
        mapped["pos_embed.proj.bias"] = v
    elif k == "positional_encoding":
        mapped["pos_embed.pos_embed"] = v
    elif k == "register_tokens":
        mapped["register_tokens"] = v
    elif k == "cond_seq_linear.weight":
        mapped["context_embedder.weight"] = v
    elif k.startswith("t_embedder.mlp.0."):
        mapped["time_step_proj.linear_1." + k.split(".")[-1]] = v
    elif k.startswith("t_embedder.mlp.2."):
        mapped["time_step_proj.linear_2." + k.split(".")[-1]] = v
    elif k == "final_linear.weight":
        mapped["proj_out.weight"] = v
    elif k == "modF.1.weight":
        # native is [shift, scale]; diffusers takes [scale, shift]
        mapped["norm_out.linear.weight"] = torch.cat([v[3072:], v[:3072]], dim=0)
print("mapped", len(mapped), "of", len(sd))
missing, unexpected = tr.load_state_dict(mapped, strict=False)
print("DiT missing", missing[:10], "unexpected", unexpected[:10])
tr = tr.to(DEV).eval()

g = torch.Generator().manual_seed(42)
noise = torch.randn(1, 4, 64, 64, generator=g).to(DEV, DT)
t = torch.tensor([0.5], device=DEV, dtype=DT)
with torch.no_grad():
    out = tr(noise, encoder_hidden_states=cond, timestep=t).sample
print("dit", out.shape, out.dtype, out.float().abs().mean().item())

# VAE
vae_cfg = {k: v for k, v in json.load(open(OUT / "vae_config.json")).items() if not k.startswith("_")}
vae = AutoencoderKL(**vae_cfg)
vsd = {k.removeprefix("vae."): v for k, v in load_file(str(ROOT / "vae/pony_v7_vae_fp16.safetensors")).items()}
missing, unexpected = vae.load_state_dict(vsd, strict=False)
print("VAE missing", missing[:5], "unexpected", unexpected[:5])
vae = vae.to(DEV, DT).eval()
with torch.no_grad():
    img = vae.decode(noise / 0.13025).sample
print("vae", img.shape, img.dtype)

save_file({
    "tokens": torch.tensor(ids, dtype=torch.int32),
    "cond": cond.float().cpu(),
    "noise": noise.float().cpu(),
    "timestep": torch.tensor([0.5]),
    "dit_out": out.float().cpu(),
    "vae_latent": noise.float().cpu(),
    "vae_decoded": img.float().cpu(),
}, str(OUT / "ref.safetensors"))
print("wrote", OUT / "ref.safetensors")
