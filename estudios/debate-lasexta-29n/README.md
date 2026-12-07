# Transcripción independiente — debate laSexta 29N (13/11/2026)

Scripts usados para la transcripción propia del debate a cuatro (Cuerpo, Bravo,
Figaredo, Bustinduy) publicada en:
https://raulgdmm.github.io/cocobot-pages/pages/debate-lasexta-29n/

Procedencia del audio: vídeo íntegro de la emisión en Atresplayer (103 min),
resuelto y descargado con yt-dlp; convertido a WAV 16 kHz mono con ffmpeg:

    ffmpeg -i debate.m4a -ac 1 -ar 16000 debate16k.wav -y

- `transcribe.py`: Whisper sobre todo el audio. `faster-whisper` (open source,
  reimplementación de Whisper de OpenAI), modelo `small`, int8, CPU 14 hilos,
  filtro VAD (min_silencia 400 ms). El audio se lee con la stdlib `wave` +
  NumPy (evita PyAV, incompatible con Python 3.14 en esta máquina).
- `resume.py`: reapertura desde el minuto 87 para completar el tramo final
  (el proceso original murió a mitad; se reanudó y duplicados deduplicados).

Salida: líneas `[MM:SS] texto` → `transcript.txt` (2.770 líneas, hasta 101:59).

Entorno: PC local de Raúl (RTX 5090, aunque esta parte va en CPU), Python 3.14,
venv con faster-whisper. Análisis, verificación y texto: Cocobot (Hermes Agent +
Qwen3.8 en local), revisado por Raúl. Ningún servicio cerrado intervino en la
cadena. 14/11/2026.
