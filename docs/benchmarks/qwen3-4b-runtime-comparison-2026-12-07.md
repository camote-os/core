# Qwen3-4B Q4_K_M: ik_llama vs llama.cpp on a Pi 5 8GB

**Date:** 2026-12-07
**Question:** with no measured data behind the default runtime choice, which
runtime is actually faster for the model that ships active on the Pi 5?

## Result

**ik_llama is the right default on Pi 5.** It generates ~1.8× faster and
reaches the first token in roughly half the time on a cold start, with the same
model, prompt, context and thread count.

| Runtime | Cold TTFT (s) | Warm TTFT (s) | Decode tok/s |
|---------|---------------|---------------|--------------|
| ik_llama `9a0a4628` | 8.3 – 8.9 | 0.25 – 0.29 | 4.50 – 4.57 |
| llama.cpp `a1cfb6453` | 15.7 – 18.3 | 0.47 – 0.66 | 2.43 – 2.62 |

- **Cold TTFT**: activation request → first streamed token, so it includes
  process start and model load.
- **Warm TTFT**: request → first token with the model already loaded.
- Ranges span two independent runs per runtime (four cold samples for ik_llama
  across the loading-mode runs below).

What this means for the default: `inferno.model_families.recommended_runtime_for_model`
returns no preference for `Qwen_Qwen3-4B-Q4_K_M.gguf`, so the installed family
wins by default. Keeping ik_llama there is measured-correct on Pi 5. Pi 4 must
still use llama.cpp — ik_llama needs ARMv8.2 dot-product instructions the
Cortex-A72 lacks, and that rule stays as it is.

## Hardware

| Board | RAM | Storage | Kernel | Runtime builds |
|-------|-----|---------|--------|----------------|
| Raspberry Pi 5 Model B Rev 1.0 | 8 GB | NVMe SSD, 2 GB zram swap | 6.18.65+rpt-rpi-2712 | ik_llama `9a0a4628` (pi5-opt), llama.cpp `a1cfb6453` / b8639 (pi5-opt) |

Both runtimes were built for this board with `-DGGML_NATIVE=ON`,
`-DGGML_CPU_KLEIDIAI=ON`, OpenBLAS and LTO
(`bin/build_llama_bundle_pi5.sh --profile pi5-opt`).

Model: `Qwen_Qwen3-4B-Q4_K_M.gguf`, 2,497,280,960 bytes (2.33 GiB), Q4_K_M.
llama-server context: 16384 (`resolve_llama_ctx_size`, default). `--parallel 1`,
`--cache-type-k/v q8_0`, flash attention on, `--no-warmup`.

## Methodology

Each sample is one streamed chat completion against `/v1/chat/completions`
(`max_tokens 128`, `temperature 0.7`, `top_p 0.8`, one fixed prompt) through
`camotectl bench`, which streams the response and records the first-token
timestamp, the generation window, and the `/status` snapshot (device, runtime,
loading mode, power, temperature, throttling).

```bash
# cold: activation → first token
camotectl bench "Explain quantum computing in three short sentences." 128 --cold
# warm: model already loaded
camotectl bench "Explain quantum computing in three short sentences." 128
```

Runtime switching and the runs happened back to back on the same boot, with
90–120 s of idle between groups so the board was not thermally climbing.
Temperature at start of each group: 52.7–53.2 °C; peak during a run: 69.2 °C.
`throttling.any_current` was false in every sample, so no run was
frequency-capped.

## Loading modes (RD-04)

Same model, same runtime (ik_llama), same cold measurement, changing only the
memory loading mode:

| Mode | Cold TTFT (s) | Decode tok/s |
|------|---------------|--------------|
| `auto` (profile-based) | 8.37 / 8.65 | 4.50 – 4.55 |
| `mmap` | 8.83 / 7.40 | 4.53 – 4.54 |
| `full_ram` (`--no-mmap`) | 8.65 / 8.86 | 4.53 – 4.57 |

**No loading mode wins here.** The spread between the two samples of a single
mode (up to 1.4 s) is wider than the difference between modes, so this data
does not justify changing the default: it stays `auto`.

Why the modes do not matter at this size: the 2.33 GiB of weights leave ~6 GB
free on an 8 GB board, so `full_ram` buys no plausible page-fault advantage,
and page cache already keeps the mapped file resident after the first run.

Revisit when a model's weights approach available RAM (the `fits_available`
warning path), or on a device where mmap pages get evicted under pressure.

Related finding, not changed by this work: `launch_config.build_llama_server_args`
always passes `--no-warmup`, so the first request after every start pays the
warm-up cost inside its TTFT. That is part of the cold numbers above.

## Caveats

- One device (Pi 5 8GB, NVMe), one model, one quantization. Pi 4 numbers do not
  exist yet; the runtime that works there is llama.cpp only.
- Prompt-processing speed is not isolated: no `llama-bench pp512` was run, so
  the table cannot separate prefill from decode. Cold TTFT bundles load,
  prefill and warm-up.
- Decode tok/s counts streamed content chunks over the generation window; it
  excludes prompt processing.
- Power W in `/status` is an instantaneous estimate at response time, not an
  average over the generation, so it is not used to rank runtimes here.

## Reproducing

```bash
camotectl doctor
camotectl bench "Explain quantum computing in three short sentences." 128 --cold
camotectl bench "Explain quantum computing in three short sentences." 128 --mode full_ram --cold
```

To compare runtimes, install both slots under `/opt/camote/runtimes/` and switch:

```bash
curl -s -X POST http://camote.local/internal/llama-runtime/switch \
  -H 'Content-Type: application/json' -d '{"family":"llama_cpp"}'
```
