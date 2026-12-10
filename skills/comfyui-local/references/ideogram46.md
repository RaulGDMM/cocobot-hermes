# Ideogram 4.6 Dev — grafo validado (A/B 5/5 t2i + 2/2 edit, 2026-12-10)

Instalado y probado en la caja de referencia (RTX 5090 32 GB, broker :8791). Runner ejecutable de referencia: `/root/workspace/ideogram-ab/runner.py` (sube refs, POST al broker, descarga outputs, lote paralelo).

## Ficheros (todos verificados en disco 2026-12-10)

| File | Folder | Size |
|------|--------|------|
| `ideogram_4.6_int8_convrot.safetensors` | `diffusion_models/` | 9.0 GB |
| `qwen3vl_8b_ideogram_4.6_magic_prompt_lora_bf16.safetensors` | `loras/` | 802 MB |
| `qwen3vl_8b_int8_convrot.safetensors` | `text_encoders/` (CLIPLoader `type: ideogram4`) | 8.8 GB |
| `flux2-vae.safetensors` | `vae/` | 321 MB |

Requiere **ComfyUI ≥0.48** (nodos nativos `Ideogram46MagicPrompt`, `Ideogram46Snapback`, `Ideogram4Scheduler`; detección del modelo vía `ref_latent_proj.weight`). Repo HF gated: `ideogram-ai/Ideogram-4.6-dev-Comfy` (cuenta HF personal con licencia aceptada 2026-12-10).

## Grafo t2i (API plano, probado)

```
UNETLoader(ideogram_4.6_int8_convrot, default) [1]
CLIPLoader(qwen3vl_8b_int8_convrot, type=ideogram4, device=default) [2]
VAELoader(flux2-vae) [3]
LoraLoader(magic LoRA, strength_model=0, strength_clip=1, model=[1,0], clip=[2,0]) [4]
Ideogram46MagicPrompt(clip=[4,1], prompt=<prompt>, width, height, seed=42,
                      max_length=8192, temperature=0.7, top_k=20, top_p=0.8) [7]
CLIPTextEncode(text=[7,0], clip=[2,0])  ← ¡clip SIN LoRA! [9]
EmptyFlux2LatentImage(w,h,1) [17] · RandomNoise(seed) [11] · KSamplerSelect(euler) [10]
Ideogram4Scheduler(steps=12, width, height, mu=1.25, std=2.25, alpha=0.25) [15]
BasicGuider(model=[1,0], conditioning=[9,0]) [12]   ← modelo UNET crudo (LoRA str 0)
SamplerCustomAdvanced(noise=[11,0], guider=[12,0], sampler=[10,0], sigmas=[15,0], latent_image=[17,0]) [13]
VAEDecode([13,0],[3,0]) [14] → SaveImage [18]
```

## Grafo edición (API plano, probado — edit1 repro oficial + edit2 multi-ref)

```
LoadImage(ref N preprocesada a múltiplo de 32, lanczos) [55+i]
Ideogram46MagicPrompt(clip=[4,1], prompt=<instrucción>, images.image1=[55,0], images.image2=[56,0], ...) [7]
   ← imágenes 1-INDEXED, la primera = imagen base a editar
CLIPTextEncode(text=[7,0], clip=[2,0]) [9]
ReferenceMultiLatent(positive=[9,0], vae=[3,0], resolution="keep resolution",
                     images.image0=[55,0], images.image1=[56,0]) [59]
   ← imágenes 0-INDEXED; outputs: positive=slot 0, negative=slot 1, empty_latent=slot 2
BasicGuider(model=[1,0], conditioning=[59,0]) [12]
SamplerCustomAdvanced(..., latent_image=[59,2]) [13]   ← ¡SLOT 2 (empty_latent), NO slot 1!
VAEDecode([13,0],[3,0]) [14]
Ideogram46Snapback(image=[14,0], reference=[55,0], change_threshold=15, blur=8, feather=60, shade_match=True) [61]
SaveImage(images=[61,0]) [18]
```

Para multi-ref: cada imagen va a AMBOS nodos (MagicPrompt `images.imageN` 1-indexed y ReferenceMultiLatent `images.imageN` 0-indexed) en el mismo orden.

## Pitfalls (todos aprendidos a costa de sangre el 2026-12-10)

1. **`latent_image` = slot 2** de ReferenceMultiLatent (empty_latent). El slot 1 es la conditioning negativa → ComfyUI rechaza con HTTP 500.
2. **DynamicCombo en API plano** = string pelado (`"resolution": "keep resolution"`) + sub-inputs con puntos (`"resolution.megapixels": 1.0` si option="resize"). Ver precedent: `build_qwen21_edit_workflow` en generate_image.py.
3. **NO reintentar HTTP 500 de validación contra el broker**: cada reintento dispara un ciclo gpu-exec que para/arranca el motor LLM (Basalt) → ventanas duplicadas y VRAM pisada. Solo reintentar errores de CONEXIÓN mientras el broker arranca; los `HTTPError` del body, fail-fast.
4. **Refs preprocesadas a múltiplo de 32** (lanczos) equivalen al ResizeImageMaskNode del template (`stretch to multiple`, 32). Con "keep resolution" el nodo no redimensiona más.
5. **Magic prompt ahora es un nodo de ComfyUI** (Qwen3-VL + LoRA internally) — NO necesita el llama-server externo que exigía la ruta vieja de 4.0.
6. El patrón broker (background+notify, sleep antes del POST, verificar restauración del motor) aplica igual que en H3/Qwen.

## Rendimiento y licencia

~37s/imagen 1024×1024 (12 pasos + magic prompt + encoder, modelo ya cargado); ComfyUI cold-start ~26s. Lote de 7 trabajos en un batch: ~2 min por job en paralelo.

Licencia: no comercial; comercial OK con facturación <1M$/año, **sin exclusión UE** (más limpia que la community license de MiniMax H3).

## A/B 2026-12-10 (suite `openclaw-local-hard`, mismos seeds/medidas que sep-21)

- t2i 5/5 perfectos: p1 FERIA DEL LIBRO (4 líneas exactas), p2 CAPÍTULO V (manos correctas), p3 bodegón 5 objetos + 5 precios exactos, p4 zorro doble exposición + SELVA INTERIOR, p5 cellista 2K.
- Edit 2/2: repro oficial (cara/pecas/pose/pielo intactos, fondo nuevo) y multi-ref (hombre añadido delante del póster con tipografía intacta).
- vs Ideogram 4.0 (sep): este bloqueó p3/p4 con 'Image blocked by safety filter' (gris plano). 4.6 no sobrefiltra.
- vs Qwen-Image 2.1: empate en texto (p1/p3 perfectos ambos); Qwen sigue siendo el editor multi-ref/RGBA por defecto.
- vs FLUX2-klein: FLUX erró una letra ('octumre') en p1; FLUX/Qwen ganan en fotorrealismo puro de personas (p5); 4.6 gana en texto+diseño.
- z-image-turbo: sigue siendo el de velocidad/borradores (4 pasos).

## Histórico: Ideogram 4.0 (ELIMINADO 2026-12-10)

9.3B single-stream DiT (jun 2026), #1 AA open-weights (Elo ~1012). Dual-branch CFG: DiT condicional + incondicional fp8 (`ideogram4_fp8_scaled.safetensors` + `ideogram4_unconditional_fp8_scaled.safetensors`), `DualModelGuider` cfg=7, `CFGOverride` cfg=3 desde 70% del schedule, `Ideogram4Scheduler`. Filtro de seguridad entrenado en pesos: prompts natural-language lo disparaban con alta tasa de falsos positivos (placeholder gris 'Image blocked by safety filter'); el fix eran captions JSON estructurados vía magic prompt externo (llama-server :30000, `ideogram4_magic_prompt_v1.txt`).

JSON caption schema (histórico): `{high_level_description, style_description{aesthetics,lighting,photo|art_style,medium,color_palette[#RRGGBB]}, compositional_deconstruction{background, elements[{type:"obj"|"text", bbox:[y1,x1,y2,x2] 0-1000, desc|text}]}}` — el orden de claves importa. Guía: https://github.com/ideogram-oss/ideogram4/blob/main/docs/prompting.md

Presets 4.0: `quality` (48 steps, mu 0.0, std 1.5), `default` (20), `turbo` (12, mu 0.5). Resoluciones múltiplos de 16, 256-2048, aspect hasta 6:1.

Los ficheros se borraron el 2026-12-10 (limpieza agresiva post-A/B, OK de Raúl): 18.6 GB del 4.0 + 20 GB staging crudo 4.6 + 8.7 GB conversión fp8 no usada = 46 GiB liberados en F:. Los 18 outputs `openclaw-local-hard_*` de sep-21 se conservan como evidencia.
