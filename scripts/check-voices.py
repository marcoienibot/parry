#!/usr/bin/env python3
"""Exercise the packaged speech filter. Discard waveforms after checking them."""
import io
import struct
import subprocess
import sys
import wave
from array import array
from math import log10
from pathlib import Path

contents = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/parry.app/Contents").resolve()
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
for mode, args in [("Full precision", []), ("Less memory", ["--compact"])]:
    count = 0
    levels = []
    with subprocess.Popen([contents / "Helpers/parry-speech", *args], cwd=contents / "Resources/Kokoro",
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
                    power = [x * x for x in array("h", samples) if abs(x) > 327]
                    if wav.getframerate() != 24000 or len(samples) < 4800 or not power:
                        raise ValueError(f"Bad waveform for voice {speaker}")
                    levels.append(10 * log10(sum(power) / len(power)))
                count += 1
            print(f"{mode}: {count} voices checked", flush=True)
        if max(levels) - min(levels) > 5:
            raise ValueError("Some voices are much louder than others")
        helper.stdin.close()
        if helper.wait(timeout=10) != 0:
            raise RuntimeError("The speech filter did not exit cleanly")
