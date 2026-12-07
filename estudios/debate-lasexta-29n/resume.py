import wave, numpy as np
from faster_whisper import WhisperModel

OFFSET = 87 * 60  # 87:00
with wave.open("debate16k.wav", "rb") as w:
    sr = w.getframerate()
    w.setpos(OFFSET * sr)
    frames = w.readframes(w.getnframes() - OFFSET * sr)
audio = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0

m = WhisperModel("small", device="cpu", compute_type="int8", cpu_threads=14)
segs, _ = m.transcribe(audio, language="es", vad_filter=True,
                       vad_parameters=dict(min_silence_duration_ms=400))
with open("transcript.txt", "a") as f:
    for s in segs:
        t = OFFSET + int(s.start)
        f.write(f"[{t//60:02d}:{t%60:02d}] {s.text.strip()}\n")
        f.flush()
print("DONE_TAIL")
