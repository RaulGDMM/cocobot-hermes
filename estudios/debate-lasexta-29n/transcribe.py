import time, wave, sys
import numpy as np
t0 = time.time()
from faster_whisper import WhisperModel

w = wave.open("debate16k.wav", "rb")
n = w.getnframes()
pcm = np.frombuffer(w.readframes(n), dtype=np.int16)
audio = pcm.astype(np.float32) / 32768.0
w.close()
print(f"audio loaded: {len(audio)/16000/60:.1f} min", flush=True)

m = WhisperModel("small", device="cpu", compute_type="int8", cpu_threads=14)
segs, info = m.transcribe(audio, language="es", vad_filter=True,
                          vad_parameters=dict(min_silence_duration_ms=400))
with open("transcript.txt", "w", encoding="utf-8") as f:
    for s in segs:
        line = f"[{int(s.start)//60:02d}:{int(s.start)%60:02d}] {s.text.strip()}"
        f.write(line + "\n")
        f.flush()
print(f"DONE in {time.time()-t0:.0f}s", flush=True)
