"""Makes `tiny.net`, a net of made-up numbers, and prints what PyTorch says with it.

    python tests/tiny.py

`tests/tiny.rs` holds these numbers. Run it again only when the format changes.
"""

import sys
from pathlib import Path

import torch
from transformers import ElectraConfig, ElectraForTokenClassification

HERE = Path(__file__).parent
sys.path.insert(0, str(HERE.parent))
from convert import pack, plain_names, rounded  # noqa: E402

WORDS = "[PAD] [UNK] [CLS] [SEP] send it to anna , no peter pet ##er . the ##na an".split()
TEXTS = [["Send", "it", "to", "Anna", ",", "no", ",", "to", "Peter", "."], ["Anna's", "no"]]

torch.manual_seed(12)
config = ElectraConfig(
    vocab_size=len(WORDS), embedding_size=8, hidden_size=12, num_hidden_layers=2,
    num_attention_heads=3, intermediate_size=20, max_position_embeddings=16, num_labels=2,
)
net = ElectraForTokenClassification(config).eval()
tensors = plain_names({name: w.detach().numpy() for name, w in net.named_parameters()})
for name, weight in tensors.items():
    weight[:] = torch.randn(weight.shape).numpy() * (0.6 if weight.ndim == 2 else 0.3)
    if "LayerNorm.weight" in name:
        weight += 1
    if "token_type" in name:
        weight[:] = 0
    elif weight.ndim == 2:
        weight[:] = rounded(weight)
(HERE / "tiny.net").write_bytes(pack(config.to_dict(), tensors, WORDS, "en", lower=True))

IDS = {
    "Anna's": ["anna", "[UNK]", "[UNK]"],
}
for text in TEXTS:
    ids, firsts = [WORDS.index("[CLS]")], []
    for word in text:
        firsts.append(len(ids))
        ids += [WORDS.index(piece) for piece in IDS.get(word, [word.lower()])]
    ids.append(WORDS.index("[SEP]"))
    with torch.no_grad():
        chances = net(torch.tensor([ids])).logits.softmax(-1)[0, firsts, 1]
    print(text, [round(chance, 5) for chance in chances.tolist()])
