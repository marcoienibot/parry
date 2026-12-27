#!/usr/bin/env python3
"""Make Kokoro end its audio with the length of each token in 25 ms steps, the tokens and their number.

sherpa-onnx drops every other result of the model. An ONNX file is a protobuf message,
so nodes in a graph field at the end of the file join its graph.
"""
import sys
from pathlib import Path


def varint(value):
    return bytes([value]) if value < 128 else bytes([value & 127 | 128]) + varint(value >> 7)


def field(number, value):
    if isinstance(value, int):
        return varint(number << 3) + varint(value)
    data = value.encode() if isinstance(value, str) else value
    return varint(number << 3 | 2) + varint(len(data)) + data


def node(operator, inputs, output, **attributes):
    integers = [field(1, name) + field(3, value) + field(20, 2) for name, value in attributes.items()]
    fields = [field(1, name) for name in inputs] + [field(2, output), field(4, operator)]
    return field(1, b"".join(fields + [field(5, integer) for integer in integers]))


path = Path(sys.argv[1])
model = path.read_bytes()
last = field(2, "audio") + field(3, "/Squeeze_3")
lengths = "onnx::Shape_3411"
if model.count(last) != 1 or model.count(field(2, lengths)) != 1:
    sys.exit(f"{path} is not the Kokoro model that parry adds word timing to")
FLOAT = 1
# The new name has as many letters, so no size in the file changes.
path.write_bytes(model.replace(last, field(2, "voice") + field(3, "/Squeeze_3")) + field(7, b"".join([
    node("Cast", [lengths], "timing/lengths", to=FLOAT),
    node("Squeeze", ["tokens"], "timing/ids"),
    node("Cast", ["timing/ids"], "timing/tokens", to=FLOAT),
    node("Shape", ["timing/ids"], "timing/shape"),
    node("Cast", ["timing/shape"], "timing/count", to=FLOAT),
    node("Concat", ["voice", "timing/lengths", "timing/tokens", "timing/count"], "audio", axis=0),
])) + field(14, field(1, "parry_modification") + field(2, "Added the length of each token to the audio")))
