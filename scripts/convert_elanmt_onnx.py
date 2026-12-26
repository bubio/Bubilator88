#!/usr/bin/env python3
"""
Convert ElanMT (Japanese to English) to ONNX for the Windows translation overlay.

Source: https://huggingface.co/Mitsua/elan-mt-bt-ja-en, licensed CC BY-SA 4.0
(ELAN MITSUA Project / Abstract Engine). The converted files are an adaptation,
so they carry the same licence; it is recorded in the metadata of both models.

Two models are written, with the weights stored as fp16 and widened to fp32 when
the session loads. int8 was half the size but changed two thirds of the test
translations, usually for the worse. The encoder also carries the vocabulary in
its metadata ("pieces", one "piece<TAB>score" row per token id), so the app needs
no separate tokenizer file. The decoder takes every token so far, of one or more
candidate translations, and returns the logits of the next one: screen lines are
too short for a key/value cache to pay for its complexity.

Requirements:
    pip install torch transformers sentencepiece onnx

Usage:
    python scripts/convert_elanmt_onnx.py <model dir> <output dir>

where <model dir> holds model.safetensors, config.json, generation_config.json,
vocab.json, source.spm and target.spm from the pinned revision below.
"""

import hashlib
import json
import sys
from pathlib import Path

import numpy as np
import onnx
import torch
from onnx import numpy_helper
from sentencepiece import sentencepiece_model_pb2
from transformers import MarianMTModel

REVISION = '539f80eb05306e27a166b45e4264c7fa2eb4de97'


class Encoder(torch.nn.Module):
  def __init__(self, model):
    super().__init__()
    self.encoder = model.model.encoder

  def forward(self, ids):
    return self.encoder(input_ids=ids, attention_mask=torch.ones_like(ids)).last_hidden_state


class Decoder(torch.nn.Module):
  def __init__(self, model):
    super().__init__()
    self.decoder = model.model.decoder
    self.embedding = model.model.decoder.embed_tokens.weight
    self.register_buffer('bias', model.final_logits_bias)

  def forward(self, ids, memory):
    # One source text, several candidate translations.
    memory = memory.expand(ids.shape[0], -1, -1)
    hidden = self.decoder(input_ids=ids, encoder_hidden_states=memory, use_cache=False).last_hidden_state
    # The output layer is the embedding transposed; spelled out so that the file
    # holds the matrix once.
    return hidden[:, -1] @ self.embedding.T + self.bias


def pieces(directory):
  proto = sentencepiece_model_pb2.ModelProto()
  proto.ParseFromString((directory / 'source.spm').read_bytes())
  score = {p.piece: p.score for p in proto.pieces}
  vocab = json.loads((directory / 'vocab.json').read_text(encoding='utf-8'))
  rows = [None] * len(vocab)
  for piece, index in vocab.items():
    assert '\t' not in piece and '\n' not in piece
    rows[index] = f'{piece}\t{score.get(piece, 0)}'
  return '\n'.join(rows)


def finish(raw, target, metadata):
  model = onnx.load(raw)
  casts = []
  for weight in model.graph.initializer:
    if weight.data_type != onnx.TensorProto.FLOAT or np.prod(weight.dims) <= 1024:
      continue
    name = weight.name
    half = numpy_helper.to_array(weight).astype(np.float16)
    weight.CopyFrom(numpy_helper.from_array(half, name + '_half'))
    casts.append(onnx.helper.make_node('Cast', [name + '_half'], [name], to=onnx.TensorProto.FLOAT))
  nodes = casts + list(model.graph.node)
  del model.graph.node[:]
  model.graph.node.extend(nodes)
  onnx.helper.set_model_props(model, metadata)
  onnx.save(model, target)
  data = target.read_bytes()
  print(target.name, len(data), hashlib.sha256(data).hexdigest())


def main():
  source, output = map(Path, sys.argv[1:3])
  output.mkdir(parents=True, exist_ok=True)
  model = MarianMTModel.from_pretrained(source, attn_implementation='eager').float().eval()
  credit = {
    'source': f'https://huggingface.co/Mitsua/elan-mt-bt-ja-en/tree/{REVISION}',
    'author': 'ELAN MITSUA Project / Abstract Engine',
    'license': 'CC BY-SA 4.0 https://creativecommons.org/licenses/by-sa/4.0/',
    'changes': 'Converted to ONNX for Bubilator88',
  }
  assert torch.equal(model.lm_head.weight, model.model.decoder.embed_tokens.weight)
  ids = torch.tensor([[5, 6, 7, 0]])
  memory = Encoder(model)(ids)
  raw = output / 'raw.onnx'
  with torch.no_grad():
    torch.onnx.export(Encoder(model), (ids,), raw, input_names=['ids'], output_names=['memory'],
                      dynamic_axes={'ids': {1: 'source'}, 'memory': {1: 'source'}}, opset_version=17,
                      do_constant_folding=False, dynamo=False)
    finish(raw, output / 'ElanMT_ja_en_encoder.onnx', credit | {'pieces': pieces(source)})
    torch.onnx.export(Decoder(model), (torch.tensor([[32000, 5, 6], [32000, 7, 8]]), memory), raw,
                      input_names=['ids', 'memory'], output_names=['logits'],
                      dynamic_axes={'ids': {0: 'beams', 1: 'target'}, 'memory': {1: 'source'}}, opset_version=17,
                      do_constant_folding=False, dynamo=False)
    finish(raw, output / 'ElanMT_ja_en_decoder.onnx', credit)
  raw.unlink()


if __name__ == '__main__':
  main()
