# ACE-Step 1.5 — modo Cover y parámetros (30/11/2026)

Nodo oficial: `AceStepSFTCoverRemix` (plugin ComfyUI-AceStep_SFT). El script `generate_song.py` expone:

- `--remix-strength` (= official `audio_cover_strength`): fracción de los pasos de denoising guiados por el contexto de la fuente.
  - Default oficial 0.4 está calibrado para CAMBIO DE GÉNERO dramático.
  - Cover same-genre que debe clavar melodía/entonación: 0.65–0.8.
- `--cover-noise` (= official `cover_noise_strength`): cuánto de la grabación fuente sobrevive (más alto = más cerca del original). Default 0.2.
- `preserve_singer_identity`: False con `--ref-mode cover` (regenera voz); True con `cover-preserve` (clona timbre de la fuente). `--voice-ref` da identidad de cantante separada.

## Comportamiento del modo cover (verificado en nodes.py)

- El cover **NO carga el LM** (ruta audio-codes forzada off, misma política que el Remix oficial de Gradio) → **menos VRAM que text2music** (observado por Raúl: el motor cubierto carga solo DiT ~4.5 GB sin el TE/LM de 9 GB) y versos **comidos/emborronados** mientras el estribillo se reconoce. Es un trade-off INTRÍNSECO del modo oficial, no un bug de cableado.
- `cover_noise_strength>0` → muestrea desde el latent limpio de la fuente empezando en sigma `1-noise` con schedule propio (`_calculate_acestep_official_sigmas`); el contexto cover se corta tras `remix_strength` de los pasos.
- La duración de salida tiende a seguir la duración de la fuente (`_match_latent_length`).

## Elección de herramienta (A/B real villancico "Ya vienen los fachas", 30/11/2026)

| Ruta | Melodía del villancico | Dicción letra |
|---|---|---|
| ACE cover defaults (0.4/0.2) | ✅ aproximada | ❌ chapurreo |
| ACE cover adherente (0.75/0.45) | ✅✅ | ⚠️ por probar |
| ACE text2music (sin ref) | ❌ libre | ✅ muy buena |
| MiniMax Music 3 (caption) | ❌ libre | ✅✅ la mejor |

Regla: si la prioridad es QUE SE ENTIENDA → MM3 o ACE noref. Si la prioridad es entonación calcada → ACE cover con remix 0.75 / noise 0.45 de salida. La referencia siempre ≥ duración pedida.
