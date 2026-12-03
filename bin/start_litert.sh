#!/usr/bin/env bash
set -euo pipefail

# ── LiteRT adapter launcher ──────────────────────────────────────────
# Starts the LiteRT inference adapter on the configured port.
# Reads the same env vars as start_llama.sh:
#   CAMOTE_BASE_DIR     — base Camote directory (/opt/camote)
#   CAMOTE_MODEL_PATH   — path to the active .litertlm model
#   CAMOTE_LLAMA_PORT   — port to serve on (default 8080)

CAMOTE_BASE_DIR="${CAMOTE_BASE_DIR:-/opt/camote}"
CAMOTE_MODEL_PATH="${CAMOTE_MODEL_PATH:-}"
CAMOTE_LLAMA_PORT="${CAMOTE_LLAMA_PORT:-8080}"
CAMOTE_VENV_DIR="${CAMOTE_VENV_DIR:-${CAMOTE_BASE_DIR}/venv}"

if [ -z "${CAMOTE_MODEL_PATH}" ]; then
  echo "ERROR: CAMOTE_MODEL_PATH not set" >&2
  exit 1
fi

if [ ! -f "${CAMOTE_MODEL_PATH}" ]; then
  echo "ERROR: Model file not found: ${CAMOTE_MODEL_PATH}" >&2
  exit 1
fi

export CAMOTE_MODEL_PATH
export CAMOTE_BASE_DIR

cd "${CAMOTE_BASE_DIR}"

exec "${CAMOTE_VENV_DIR}/bin/uvicorn" \
  inferno.litert_adapter:app \
  --host 0.0.0.0 \
  --port "${CAMOTE_LLAMA_PORT}" \
  --workers 1
