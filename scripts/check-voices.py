#!/usr/bin/env python3
"""Exercise the packaged speech filter with the downloaded models. Discard waveforms after checking them."""
import io
import struct
import subprocess
import sys
import wave
from pathlib import Path

contents = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/parry.app/Contents").resolve()
# The Swift tests with PARRY_TEST_CONTENTS install them here.
models = Path(sys.argv[2] if len(sys.argv) > 2 else ".work/speech/Kokoro").resolve()
groups = [
    (range(20), "en-us", "Good morning."),
    (range(20, 28), "en", "Good morning."),
    ([28, 29, 53], "es", "Buenos días."),
    ([30], "fr", "Bonjour."),
    (range(31, 35), "hi", "सुप्रभात।"),
    ([35, 36], "it", "Buongiorno."),
    (range(42, 45), "pt-br", "Bom dia."),
    (range(45, 53), "en-us", "你好世界。"),
]
for mode, folder, args in [("Full precision", "full", []), ("Less memory", "compact", ["--compact"])]:
    count = 0
    with subprocess.Popen([contents / "Helpers/parry-speech", models / folder, *args], cwd=contents / "Resources/Kokoro",
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as helper:
        for speakers, language, text in groups:
            data = text.encode("utf-8")
            for speaker in speakers:
                header = f"{speaker} 100 {language} {len(data)}\n".encode()
                helper.stdin.write(header + data)
                helper.stdin.flush()
                size, = struct.unpack("<I", helper.stdout.read(4))
                with wave.open(io.BytesIO(helper.stdout.read(size))) as wav:
                    samples = wav.readframes(wav.getnframes())
                    if wav.getframerate() != 24000 or len(samples) < 4800 or not any(samples):
                        raise ValueError(f"Bad waveform for voice {speaker}")
                count += 1
            print(f"{mode}: {count} voices checked", flush=True)
        helper.stdin.close()
        if helper.wait(timeout=10) != 0:
            raise RuntimeError("The speech filter did not exit cleanly")
