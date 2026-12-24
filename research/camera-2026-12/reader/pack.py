"""FLARE Large, as Speechless converts it, into one GGUF file for lips.c. pack.py FLARE_DIR OUT.gguf"""
import re, sys
import numpy as np
from gguf import GGMLQuantizationType as Q, GGUFWriter
from gguf.quants import quantize
from safetensors.numpy import load_file

PLAIN = re.compile(r"(norm|gamma|dwconv|stem|net\.0|net\.4|net\.6|embed_tokens|\.bias)")


def name(k):
    k = re.sub(r"^feature_extractor_video_(face|lip)\.", r"\1.", k)
    k = k.replace("resnet.frontend3D.0", "stem").replace("resnet.frontend3D.1", "stem_norm").replace("resnet.trunk.", "")
    k = re.sub(r"downsample_layers\.(\d)\.0", r"down.\1.norm", k)
    k = re.sub(r"downsample_layers\.(\d)\.1", r"down.\1.conv", k)
    return re.sub(r"^encoder\.layers\.", "enc.", k)


def shape(k, v):
    """rows and columns the way lips.c walks through them"""
    if k.endswith("stem.weight"):
        return v.reshape(96, 80)
    if ".down." in k and k.endswith("conv.weight"):
        return v.transpose(0, 2, 3, 1).reshape(len(v), -1)
    if k.endswith("dwconv.weight"):
        return v.reshape(len(v), -1).T
    if k.endswith("net.4.conv.weight"):
        return v[:, 0].T
    return v


def main(src, out):
    w = GGUFWriter(out, "flare-lips")
    w.add_name("FLARE Large, lips to words, Q8_0")
    w.add_license("MIT")
    for part, front in (("encoder", ""), ("decoder", "dec.")):
        for k, v in load_file(f"{src}/{part}.safetensors").items():
            k = front + (name(k) if part == "encoder" else k.removeprefix("layers."))
            v = np.ascontiguousarray(shape(k, v).astype(np.float32))
            if v.ndim == 2 and k.endswith(".weight") and not PLAIN.search(k):
                w.add_tensor(k, quantize(v, Q.Q8_0), raw_dtype=Q.Q8_0)
            else:
                w.add_tensor(k, v)
    w.write_header_to_file()
    w.write_kv_data_to_file()
    w.write_tensors_to_file()
    w.close()


if __name__ == "__main__":
    main(*sys.argv[1:3])
