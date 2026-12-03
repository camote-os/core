# Repository Guidelines

## Project Structure & Module Organization

Core application code lives in `core/`:
- `core/main.py`: FastAPI entrypoint, API routes, orchestrator loop, lifespan.
- `core/model_state.py`: Model registry, settings persistence, projector helpers.
- `core/runtime_state.py`: Runtime config, dual-runtime slot discovery, system metrics, power calibration.
- `inferno` (external package, [`camote-os/inferno`](https://github.com/camote-os/inferno)): Inference layer — backend proxy, model family classification, LiteRT adapter, launch config builder, model registry, runtime management, orchestration. Installed via `requirements.txt`.
- `core/assets/`: Frontend — `index.html`, `shell.css`, `shell.js` (platform shell), vendor libs.
- `core/rig_envelope.py`: RIG step envelope validation (MS/TS contract checks).

Process-isolated apps live in `apps/`:
- `apps/<id>/app.json`: App manifest (identity, process config, lifecycle).
- `apps/<id>/rig.md`: RIG workflow contract (steps, flow graph, schemas).
- `apps/<id>/main.py`: App entry point (runs as subprocess).
- `apps/chat/`: Chat interface — the built-in Camote app (stays in core).
- Non-core apps (Permitato, Skeleton template) live in [`potato-os/apps`](https://github.com/potato-os/apps). Deploy via `CAMOTE_APPS_REPO`. This stays the upstream Potato OS repo: Camote OS has no apps fork, so point `CAMOTE_APPS_REPO` at a clone of it.

Operational scripts are in `bin/`:
- `run.sh`: Main entrypoint (systemd calls this).
- `start_llama.sh`: Thin wrapper — sets LD_LIBRARY_PATH, execs Python-computed llama-server args.
- `install_dev.sh`: Deploys to Pi (idempotent). Uses `CAMOTE_LLAMA_RUNTIME_FAMILY` for slot selection.
- `build_llama_runtime.sh`: Builds ik_llama or upstream llama.cpp on Pi from source.
- `prepare_imager_bundle.sh`: Packages SD card image payload.
- `ensure_model.sh`: Bootstrap model download helper.
- `publish_runtime.sh`: Packages, tags, and publishes a runtime slot to GitHub Releases.
- `publish_ota_release.sh`: Packages core/ and bin/ into an OTA tarball and publishes to GitHub Releases. See [`docs/ota-releases.md`](docs/ota-releases.md).
- `lib/runtime_release.sh`: Shared helpers for downloading runtimes from GitHub Releases.

Service definitions in `systemd/`. Nginx config in `nginx/`. Image build in `image/`.

Tests are organized under `tests/`:
- `tests/api/`: HTTP/API behavior tests (pytest).
- `tests/unit/`: Python and shell-script logic tests (pytest).
- `tests/ui/`: Playwright E2E tests — split into 9 feature-scoped spec files:
  - `settings.spec.js`, `chat.spec.js`, `image.spec.js`, `download.spec.js`
  - `runtime.spec.js`, `model-switcher.spec.js`, `sessions.spec.js`, `bootstrap.spec.js`
  - `update.spec.js`
- `tests/ui/helpers.js`: Shared test utilities (`waitUntilReady`, `makeStatusPayload`, etc.).
- `tests/e2e/`: Pi smoke/uninstall/OTA flows over SSH. `ota_update_pi.sh` tests the full OTA cycle (happy path + `--test-failure` for rollback).

## Build, Test, and Development Commands

### Local development
- `make setup`: Create `.venv`, install Python + Node deps, and the Playwright browser.
- `CAMOTE_ENABLE_ORCHESTRATOR=0 .venv/bin/python -m uvicorn core.main:app --host 0.0.0.0 --port 1983`: Run API locally.

### Running tests (required before every push)
- Python (unit + API): `.venv/bin/python -m pytest tests/unit tests/api -q -n auto`
- Playwright (UI): `npx playwright test --reporter=dot --timeout=15000 --workers=75%`
- Both together: `.venv/bin/python -m pytest tests/unit tests/api -q -n auto && npx playwright test --reporter=dot --timeout=15000 --workers=75%`
- First-time Playwright setup: `npx playwright install chromium`
- If `CI` is exported in your shell, run the UI tests with `env -u CI npx playwright test …` — Playwright's webServer otherwise calls a bare `python`.

### Pi deployment

The Pi answers at `camote.local`. This workstation reaches it as `manuti` with key auth and passwordless sudo, so no password goes on a command line:

```
PI=manuti@camote.local
```

A freshly flashed image instead has whatever user Raspberry Pi Imager created (the guides use `pi`/`raspberry`) and its sudo asks for a password: run `ssh-copy-id $PI` once, or prefix the one-off commands with `echo <password> | sudo -S`.

`/opt/camote/` is owned by `camote:camote`, and deploys write there as root, so rsync runs through `sudo` on the remote side. That needs passwordless sudo; where it is not configured, point `--rsync-path` at the askpass helper instead: `--rsync-path="SUDO_ASKPASS=/opt/camote/bin/askpass.sh sudo -A rsync"`.

On **macOS**, prefix rsync with `COPYFILE_DISABLE=1` so `._` resource-fork files stay out of the transfer; a following `chown -R` is then unnecessary, since root-owned copies only appear when rsync ran as root through sudo.

- Fast core deploy. `requirements.txt` lives outside `core/` but is installed into `/opt/camote/core/`, so it is excluded from `--delete` and copied on its own; without that the next `pip install` fails:
  ```
  rsync -az --delete --exclude requirements.txt --rsync-path="sudo rsync" -e ssh core/ $PI:/opt/camote/core/
  rsync -az --rsync-path="sudo rsync" -e ssh requirements.txt $PI:/opt/camote/core/requirements.txt
  ssh $PI 'sudo /opt/camote/venv/bin/pip install -r /opt/camote/core/requirements.txt'
  ```
- Fast apps deploy:
  ```
  rsync -az --rsync-path="sudo rsync" -e ssh apps/ $PI:/opt/camote/apps/
  ```
- Fix ownership after a deploy:
  ```
  ssh $PI 'sudo chown -R camote:camote /opt/camote/core /opt/camote/apps'
  ```
- Full install: copy the checkout, then run the installer (it is idempotent):
  ```
  rsync -az --exclude .git -e ssh ./ $PI:/tmp/camote-os/
  ssh $PI 'cd /tmp/camote-os && sudo ./bin/install_dev.sh'
  ```
  Reuse an already-installed llama runtime instead of downloading one:
  `sudo env CAMOTE_LLAMA_BUNDLE_SRC=/opt/camote/llama ./bin/install_dev.sh`
- Restart service: `ssh $PI 'sudo systemctl restart camote'`

### Image building
- `./bin/build_local_image.sh --setup-docker`: Build Camote OS image from macOS (recommended entry point).
- `./bin/prepare_imager_bundle.sh`: Package SD card image payload (patch existing card).
- See [`docs/building-images.md`](docs/building-images.md) for the full build guide.

## Runtime Architecture

### Dual-runtime system
Camote OS supports two curated llama runtimes:
- **ik_llama** (default): IQK-optimized fork, faster on Pi 5.
- **llama_cpp**: Upstream llama.cpp, standard build.

Runtime slots live at `/opt/camote/runtimes/{ik_llama,llama_cpp}/` with `runtime.json` metadata. The active runtime is rsynced to `/opt/camote/llama/`. Switch via `POST /internal/llama-runtime/switch` with `{"family": "ik_llama"}`.

### Bootstrap auto-download
On fresh installs with no model, a 5-minute countdown triggers automatic download of `Qwen3.5-2B-Q4_K_M.gguf` (~1.8GB) + its F16 vision projector from Unsloth/HuggingFace. One-off: never runs again after completion or cancellation.

### Multi-chat sessions
Chat history persisted in browser IndexedDB (`camote_sessions` database). Sessions survive page reload. Image data URLs stripped before persistence; sanitized on restore so backend never receives `[stripped]` references.

## Real Pi QA

Use Chrome MCP for browser-based QA on `http://camote.local`. Test on real hardware before merging Pi-impacting changes.

Health check: `curl -s http://camote.local/status | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['state'])"`

## Coding Style & Naming Conventions

- Python 3.11+, 4-space indentation, type hints for new/changed code.
- Small testable functions, explicit error paths.
- `snake_case` for functions/files, `PascalCase` for classes.
- Env vars prefixed with `CAMOTE_` (e.g. `CAMOTE_LLAMA_RUNTIME_FAMILY`).
- Shell scripts: `set -euo pipefail`, POSIX/Bash-safe, explicit side effects.
- Frontend: Vanilla JS (no frameworks, no build step). Single `chat.js` loaded via `<script>` tag.

## Testing Guidelines

- TDD-first for all feature tickets.
- Playwright tests split by feature (8 spec files in `tests/ui/`).
- Python tests: `pytest` with `tests/unit/` and `tests/api/`.
- Name test files `test_*.py` (Python) or `*.spec.js` (Playwright).
- For Qwen3.5 models: only F16 projectors. Vision detection matches `*qwen*3.5*`.

## Commit & Pull Request Guidelines

Concise imperative commits:
- `feat(api): add backend mode fallback`
- `fix(chat): preserve multi-turn history`
- `chore(runtime): standardize bundle layout`
- `test(ui): add model switcher specs`

PRs must include:
- What changed and why.
- `Closes #<id>` or `Refs #<id>` for issue linkage.
- Test evidence (pytest + Playwright output).
- Pi QA results for Pi-impacting changes.
- No AI attribution lines.
- Never merge PRs in any repo (core, inferno, or other org repos) without explicit user approval.

## Branching & Workflow

- `main` is merge-only. No direct commits for feature/bug/chore work.
- Branch from `main`: `feat/issue-<id>-<slug>`, `fix/issue-<id>-<slug>`, `chore/issue-<id>-<slug>`.
- Use the org-owned `Camote OS` board at `https://github.com/orgs/camote-os/projects/1` for all active work.
- Board flow: Todo → In Progress → In Review → QA → Done.
- Squash merge preferred. Delete branch after merge.
- See `WORKFLOW.md` for full lifecycle details.

## Security & Configuration

Never commit secrets, SSH keys, or device-specific credentials. Keep credentials in environment variables. Confirm `.gitignore` excludes local-only artifacts (`references/`, `output/`, `.venv/`, `node_modules/`).
