"""Minimal GGUF metadata reader for KV cache planning.

Only the header (magic, version, counts and metadata key/value pairs) is read;
tensor data is never touched. The file is opened read-only and closed
immediately, so this is safe to call while a model is being served elsewhere.

What Camote needs from the metadata is the attention shape: how many layers,
how many KV heads per layer and the key/value head dimension. From that the
KV cache cost per token follows directly.
"""

from __future__ import annotations

import struct
from pathlib import Path
from typing import Any

GGUF_MAGIC = b"GGUF"

# GGUF metadata value types (gguf spec, version 2 and later).
_TYPE_UINT8 = 0
_TYPE_INT8 = 1
_TYPE_UINT16 = 2
_TYPE_INT16 = 3
_TYPE_UINT32 = 4
_TYPE_INT32 = 5
_TYPE_FLOAT32 = 6
_TYPE_BOOL = 7
_TYPE_STRING = 8
_TYPE_ARRAY = 9
_TYPE_UINT64 = 10
_TYPE_INT64 = 11
_TYPE_FLOAT64 = 12

_SCALAR_FORMATS: dict[int, str] = {
    _TYPE_UINT8: "<B",
    _TYPE_INT8: "<b",
    _TYPE_UINT16: "<H",
    _TYPE_INT16: "<h",
    _TYPE_UINT32: "<I",
    _TYPE_INT32: "<i",
    _TYPE_FLOAT32: "<f",
    _TYPE_BOOL: "<?",
    _TYPE_UINT64: "<Q",
    _TYPE_INT64: "<q",
    _TYPE_FLOAT64: "<d",
}

# Default KV cache element cost: q8_0 stores 32 values as 32 int8 plus one
# fp16 scale, i.e. 34 bytes per 32 elements.
DEFAULT_KV_BYTES_PER_ELEMENT = 34 / 32


class GGUFError(ValueError):
    """Raised when a file is not a readable GGUF header."""


def _read(fh: Any, count: int) -> bytes:
    data = fh.read(count)
    if len(data) != count:
        raise GGUFError("truncated GGUF header")
    return data


def _read_scalar(fh: Any, value_type: int) -> Any:
    fmt = _SCALAR_FORMATS[value_type]
    return struct.unpack(fmt, _read(fh, struct.calcsize(fmt)))[0]


def _read_string(fh: Any) -> str:
    (length,) = struct.unpack("<Q", _read(fh, 8))
    return _read(fh, length).decode("utf-8", "replace") if length else ""


def _read_value(fh: Any, value_type: int) -> Any:
    if value_type == _TYPE_STRING:
        return _read_string(fh)
    if value_type == _TYPE_ARRAY:
        (item_type,) = struct.unpack("<I", _read(fh, 4))
        (count,) = struct.unpack("<Q", _read(fh, 8))
        return [_read_value(fh, item_type) for _ in range(count)]
    if value_type in _SCALAR_FORMATS:
        return _read_scalar(fh, value_type)
    raise GGUFError(f"unknown GGUF value type {value_type}")


def read_gguf_metadata(path: str | Path) -> dict[str, Any]:
    """Return the metadata key/value pairs of a GGUF file.

    Raises :class:`GGUFError` (a ``ValueError``) when the file is not GGUF or
    the header is truncated, so callers can fall back to a default.
    """
    with Path(path).open("rb") as fh:
        if _read(fh, 4) != GGUF_MAGIC:
            raise GGUFError(f"not a GGUF file: {path}")
        (version,) = struct.unpack("<I", _read(fh, 4))
        if version < 2:
            raise GGUFError(f"unsupported GGUF version {version}")
        # tensor count is irrelevant here; the KV count is what bounds the loop
        _read(fh, 8)
        (kv_count,) = struct.unpack("<Q", _read(fh, 8))
        metadata: dict[str, Any] = {}
        for _ in range(kv_count):
            key = _read_string(fh)
            (value_type,) = struct.unpack("<I", _read(fh, 4))
            metadata[key] = _read_value(fh, value_type)
        return metadata


def read_gguf_architecture(path: str | Path) -> dict[str, Any] | None:
    """Extract the attention shape needed to size the KV cache.

    Returns ``None`` when the file is not GGUF or the required keys are
    missing. Extra keys are ignored; this is not a general metadata view.
    """
    try:
        metadata = read_gguf_metadata(path)
    except (OSError, GGUFError):
        return None

    arch = str(metadata.get("general.architecture") or "").strip()
    if not arch:
        return None
    block_count = metadata.get(f"{arch}.block_count")
    head_count = metadata.get(f"{arch}.attention.head_count")
    head_count_kv = metadata.get(f"{arch}.attention.head_count_kv")
    key_length = metadata.get(f"{arch}.attention.key_length")
    value_length = metadata.get(f"{arch}.attention.value_length")
    embedding_length = metadata.get(f"{arch}.embedding_length")

    if not isinstance(block_count, int) or block_count <= 0:
        return None
    if not isinstance(head_count_kv, (int, list)):
        head_count_kv = head_count
    if not isinstance(head_count_kv, (int, list)):
        return None

    default_head_dim = None
    if isinstance(embedding_length, int) and isinstance(head_count, int) and head_count > 0:
        default_head_dim = embedding_length // head_count
    if not isinstance(key_length, int) or key_length <= 0:
        key_length = default_head_dim
    if not isinstance(value_length, int) or value_length <= 0:
        value_length = default_head_dim

    return {
        "architecture": arch,
        "block_count": block_count,
        "head_count": head_count,
        "head_count_kv": head_count_kv,
        "key_length": key_length,
        "value_length": value_length,
        "context_length": metadata.get(f"{arch}.context_length"),
    }


def estimate_kv_bytes_per_token(
    architecture: dict[str, Any] | None,
    *,
    bytes_per_element: float = DEFAULT_KV_BYTES_PER_ELEMENT,
) -> int | None:
    """KV cache bytes a single context token costs for this architecture.

    Both K and V are counted. ``head_count_kv`` may be a per-layer list (some
    architectures vary it), in which case the layers are summed.
    """
    if not isinstance(architecture, dict):
        return None
    block_count = architecture.get("block_count")
    head_count_kv = architecture.get("head_count_kv")
    key_length = architecture.get("key_length")
    value_length = architecture.get("value_length")
    if not isinstance(block_count, int) or block_count <= 0:
        return None
    if not isinstance(key_length, int) or not isinstance(value_length, int):
        return None
    if key_length <= 0 or value_length <= 0:
        return None

    if isinstance(head_count_kv, list):
        kv_heads_total = sum(int(value) for value in head_count_kv if isinstance(value, int))
        if kv_heads_total <= 0:
            return None
    elif isinstance(head_count_kv, int) and head_count_kv > 0:
        kv_heads_total = block_count * head_count_kv
    else:
        return None

    return int(round((key_length + value_length) * kv_heads_total * bytes_per_element))
