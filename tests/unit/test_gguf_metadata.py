"""Tests for the minimal GGUF metadata reader used by KV cache planning."""

from __future__ import annotations

import struct
from pathlib import Path

import pytest

from core import gguf_metadata


def _gguf_string(value: str) -> bytes:
    encoded = value.encode("utf-8")
    return struct.pack("<Q", len(encoded)) + encoded


def _gguf_value(value: object) -> bytes:
    if isinstance(value, bool):
        return struct.pack("<I", 7) + struct.pack("<?", value)
    if isinstance(value, int):
        return struct.pack("<I", 4) + struct.pack("<I", value)
    if isinstance(value, float):
        return struct.pack("<I", 6) + struct.pack("<f", value)
    if isinstance(value, str):
        return struct.pack("<I", 8) + _gguf_string(value)
    if isinstance(value, list):
        body = struct.pack("<I", 4) + struct.pack("<Q", len(value))
        body += b"".join(struct.pack("<I", int(item)) for item in value)
        return struct.pack("<I", 9) + body
    raise TypeError(f"unsupported test metadata value: {value!r}")


def write_gguf(path: Path, metadata: dict[str, object], *, size_bytes: int | None = None) -> Path:
    """Write a GGUF header with ``metadata`` and no tensors."""
    payload = b"GGUF" + struct.pack("<I", 3)
    payload += struct.pack("<QQ", 0, len(metadata))
    for key, value in metadata.items():
        payload += _gguf_string(key) + _gguf_value(value)
    path.write_bytes(payload)
    if size_bytes is not None and size_bytes > len(payload):
        with path.open("r+b") as handle:
            handle.truncate(size_bytes)
    return path


def _qwen_shaped_metadata(**overrides: object) -> dict[str, object]:
    metadata: dict[str, object] = {
        "general.architecture": "qwen3",
        "qwen3.block_count": 36,
        "qwen3.attention.head_count": 32,
        "qwen3.attention.head_count_kv": 8,
        "qwen3.attention.key_length": 128,
        "qwen3.attention.value_length": 128,
        "qwen3.embedding_length": 2560,
        "qwen3.context_length": 40960,
    }
    metadata.update(overrides)
    return metadata


def test_read_gguf_metadata_returns_header_pairs(tmp_path: Path):
    path = write_gguf(tmp_path / "model.gguf", _qwen_shaped_metadata())

    metadata = gguf_metadata.read_gguf_metadata(path)

    assert metadata["general.architecture"] == "qwen3"
    assert metadata["qwen3.block_count"] == 36
    assert metadata["qwen3.context_length"] == 40960


def test_read_gguf_metadata_rejects_non_gguf(tmp_path: Path):
    path = tmp_path / "weights.bin"
    path.write_bytes(b"not a model at all")

    with pytest.raises(gguf_metadata.GGUFError):
        gguf_metadata.read_gguf_metadata(path)


def test_read_gguf_architecture_extracts_attention_shape(tmp_path: Path):
    path = write_gguf(tmp_path / "model.gguf", _qwen_shaped_metadata())

    architecture = gguf_metadata.read_gguf_architecture(path)

    assert architecture is not None
    assert architecture["architecture"] == "qwen3"
    assert architecture["block_count"] == 36
    assert architecture["head_count_kv"] == 8
    assert architecture["key_length"] == 128
    assert architecture["value_length"] == 128


def test_read_gguf_architecture_derives_head_dim_from_embedding_length(tmp_path: Path):
    metadata = _qwen_shaped_metadata()
    del metadata["qwen3.attention.key_length"]
    del metadata["qwen3.attention.value_length"]
    path = write_gguf(tmp_path / "model.gguf", metadata)

    architecture = gguf_metadata.read_gguf_architecture(path)

    assert architecture is not None
    # embedding_length // head_count = 2560 // 32
    assert architecture["key_length"] == 80
    assert architecture["value_length"] == 80


def test_read_gguf_architecture_handles_per_layer_kv_heads(tmp_path: Path):
    path = write_gguf(
        tmp_path / "model.gguf",
        _qwen_shaped_metadata(**{"qwen3.attention.head_count_kv": [8, 8, 4]}),
    )

    architecture = gguf_metadata.read_gguf_architecture(path)

    assert architecture is not None
    assert architecture["head_count_kv"] == [8, 8, 4]


def test_read_gguf_architecture_returns_none_without_required_keys(tmp_path: Path):
    path = write_gguf(tmp_path / "model.gguf", {"general.architecture": "qwen3"})

    assert gguf_metadata.read_gguf_architecture(path) is None

    missing = tmp_path / "missing.gguf"
    assert gguf_metadata.read_gguf_architecture(missing) is None


def test_estimate_kv_bytes_per_token_counts_layers_heads_and_both_caches(tmp_path: Path):
    path = write_gguf(tmp_path / "model.gguf", _qwen_shaped_metadata())
    architecture = gguf_metadata.read_gguf_architecture(path)

    per_token = gguf_metadata.estimate_kv_bytes_per_token(architecture)

    # (key 128 + value 128) * 36 layers * 8 kv heads * q8_0 34/32 bytes
    assert per_token == 78336


def test_estimate_kv_bytes_per_token_sums_per_layer_kv_heads(tmp_path: Path):
    path = write_gguf(
        tmp_path / "model.gguf",
        _qwen_shaped_metadata(**{"qwen3.attention.head_count_kv": [8, 8, 4]}),
    )
    architecture = gguf_metadata.read_gguf_architecture(path)

    per_token = gguf_metadata.estimate_kv_bytes_per_token(architecture)

    # (128 + 128) * (8 + 8 + 4) * 34/32
    assert per_token == 5440


def test_estimate_kv_bytes_per_token_returns_none_without_architecture():
    assert gguf_metadata.estimate_kv_bytes_per_token(None) is None
    assert gguf_metadata.estimate_kv_bytes_per_token({"block_count": 0}) is None
