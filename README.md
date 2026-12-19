# Strata

A private, OpenAI-compatible LLM server on one Windows + NVIDIA machine. Two Qwen models live in
two Docker containers, share one data folder and one API key, and take turns using the GPU.

| Id | Model | Context | Vision | Container |
|---|---|---|---|---|
| `qwen38` | Qwen3.8-Flash-Next (IQ3_XXS) | 256K | yes | `strata-qwen38` |
| `qwen4` | Qwen4-35B-A3B Compact | up to 1M | yes | `strata-qwen4` |

Only one container runs at a time. Switching is a stop and a start; downloads and saved settings survive.
On this machine both fit on a 16 GB RTX 4080.

## Quick start

You need:

- Windows 10/11 with PowerShell 5.1 (built in)
- An NVIDIA GPU and a current driver
- Docker Desktop with the WSL2 backend
- Model data on a drive other than `C:` — the installer refuses to fill the system drive
- An Administrator PowerShell window for the first run

```powershell
cd E:\strata
.\Install-Strata.ps1          # checks Docker, GPU and storage; creates the API key; starts qwen38
.\Switch-Strata.ps1 status    # qwen38 running, qwen4 exited
```

`Install-Strata.ps1` is safe to rerun: it keeps the API key and data and only creates what is missing.
The first start downloads the model. Follow it from a second window:

```powershell
docker logs -f strata-qwen38
```

## Everyday use

```powershell
.\Switch-Strata.ps1 qwen4             # stop qwen38, start qwen4, wait until the API answers
.\Switch-Strata.ps1 qwen38            # back again
.\Switch-Strata.ps1 status            # which container is running
.\Switch-Strata.ps1 qwen4 -SkipWait   # start without waiting for the model to load
```

The script stops any other model first, because only one container may hold the GPU and the port.
Switching to a model that is already running is a no-op. If the container's image, environment, port or
data mount no longer matches `models.yaml`, the script recreates that container; data and downloads are kept.

The API is `http://127.0.0.1:8899/v1`; the shared key is in `strata-config\api-key.txt`. From another
machine on your LAN use `http://<windows-ip>:8899/v1`. The firewall allows the local subnet and Tailscale only.

## Configure: `models.yaml`

`models.yaml` is the single source of truth. The scripts read it; you edit it.

| Field | Meaning |
|---|---|
| `default_model` | model `Install-Strata.ps1` starts when `-Model` is omitted |
| `host_port` | host port shared by both containers (default `8899`) |
| `label` | human-readable name |
| `container` | Docker container name |
| `preset` | Strata launch preset under `/data/config/strata/launch-presets/`; `docker` is Strata's built-in default |
| `image` | Strata image for this model |
| `env` | launcher variables: `FAMILY`, `MODEL`, `CONTEXT`, `KV`, `VISION`, `DRAFTING`, `STRATA_SET`, … |

Common edits:

- **More context:** raise `CONTEXT` (for example `256k` → `1048576`). Past the trained length the
  launcher adds YaRN scaling automatically and labels it experimental.
- **Less VRAM/RAM:** lower `CONTEXT`, or change `KV` to `q4_0`.
- **New image:** change `image`, then run `.\Switch-Strata.ps1 <id>`.
- **Another model:** copy an entry, give it a unique id, `container` and `preset`, then run
  `.\Install-Strata.ps1 -Model <id>` once.

After an edit, `.\Switch-Strata.ps1 <id>` prints what changed and recreates only the affected container.
`.\Test-Strata.ps1` checks the catalog and drift logic without touching Docker.

## Connect an app

Any OpenAI-compatible client works:

```powershell
$key = (Get-Content .\strata-config\api-key.txt -Raw).Trim()
curl.exe http://127.0.0.1:8899/v1/models -H "Authorization: Bearer $key"
```

## OpenCode config

On this machine OpenCode is configured in `%USERPROFILE%\.config\opencode\opencode.jsonc`
(the previous file is next to it as `opencode.jsonc.bak-before-v2`). It uses the v2 shape:
`providers` with per-provider `settings`. Merge this block into another machine's config:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "model": "kira/qwen",
  "compaction": { "auto": true, "background": false, "buffer": "47.68%" },
  "agents": {
    "title": { "model": "kira/qwen#none" }
  },
  "providers": {
    "kira": {
      "name": "Kira (Strata local)",
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {
        "baseURL": "http://127.0.0.1:8899/v1",
        "apiKey": "{file:E:/strata/strata-config/api-key.txt}",
        "headerTimeout": 900000,
        "chunkTimeout": 900000
      },
      "models": {
        "qwen": {
          "name": "Qwen3.8 Flash Next GSQ (IQ3_XXS)",
          "type": "chat",
          "capabilities": {
            "tools": true,
            "input": ["text", "image"],
            "output": ["text"],
            "reasoning": { "supported": true, "effort": ["low", "medium", "high"], "toggle": true }
          },
          "compatibility": { "reasoningField": "reasoning_content" },
          "variants": [
            { "id": "low", "settings": { "reasoningEffort": "low" }, "body": { "reasoning_budget_tokens": 2048 } },
            { "id": "none", "body": { "reasoning_effort": "none" } },
            { "id": "budget", "body": { "reasoning_budget_tokens": 4096 } }
          ],
          "limit": { "context": 262144, "input": 258048, "output": 32768 }
        },
        "qwen4": {
          "name": "Qwen4 35B A3B Compact (1M)",
          "type": "chat",
          "capabilities": {
            "tools": true,
            "input": ["text", "image"],
            "output": ["text"],
            "reasoning": { "supported": true, "effort": ["low", "medium", "high"], "toggle": true }
          },
          "compatibility": { "reasoningField": "reasoning_content" },
          "variants": [
            { "id": "low", "settings": { "reasoningEffort": "low" }, "body": { "reasoning_budget_tokens": 2048 } },
            { "id": "none", "body": { "reasoning_effort": "none" } },
            { "id": "budget", "body": { "reasoning_budget_tokens": 4096 } }
          ],
          "limit": { "context": 1048576, "input": 1044480, "output": 131072 }
        }
      }
    }
  }
}
```

- **Pick the model that matches the running container:** `kira/qwen` while `strata-qwen38` runs, `kira/qwen4`
  while `strata-qwen4` runs; switch with `/models` in the TUI. Strata ignores the requested name, so the
  wrong pick still answers, but the context window and attachment limits come from the entry you pick.
- **`{file:E:/strata/strata-config/api-key.txt}`** reads the key from disk at startup; never paste the key
  into the JSON. `headerTimeout` and `chunkTimeout` (900000 ms) cover cold model loads and long thinking.
- **Reasoning variants:** no suffix is the server default (`high` effort); `#low` sends low effort with a
  2,048-token reasoning budget; `#none` disables thinking (used for chat titles and quick replies);
  `#budget` caps reasoning at 4,096 tokens. Thinking arrives in `reasoning_content`, hence
  `reasoningField`.
- **Compaction:** the 47.68% buffer matches Strata's own reply/thinking reserve (≈123K of 258,048 at 256K,
  ≈498K of 1,044,480 at 1M), so OpenCode compacts before the server runs out of room mid-answer.

Quick check from a terminal (answers `ok`; `kira/qwen4#none` answers fastest):

```powershell
opencode run --model kira/qwen4 "Reply with exactly: ok"
```

Step-by-step walkthrough, real outputs and tuning notes: [switch.md](switch.md).

## Files

| File | Purpose |
|---|---|
| `Install-Strata.ps1` | first-time Windows setup; safe to rerun |
| `Switch-Strata.ps1` | start, stop and switch models; waits for the API |
| `Strata-Common.ps1` | catalog parser, Docker status and drift checks |
| `models.yaml` | model catalog; edit this |
| `Test-Strata.ps1` | self-check for the catalog and drift logic |
| `Move-DockerDataToE.ps1` | one-off move of Docker's WSL disk off `C:` |
| `switch.md` | notebook-style walkthrough, tuning and troubleshooting |
| `strata-data/` | models and state, about 162 GB (ignored by git) |
| `strata-config/` | API key (ignored by git — never commit it) |

## Good to know

- **Hugging Face:** log in once with `hf auth login` and confirm with `hf auth whoami`. The switch script passes
  the token to new containers as `HF_TOKEN` (from `hf`, `$env:HF_TOKEN` or `%USERPROFILE%\.env`); an existing
  container only picks it up when recreated. The token currently stored by `hf` on this machine was rejected as
  invalid when checked, so run `hf auth login --force` before the next download. Without a valid token, public
  downloads still work but may be rate-limited.
- **WSL memory:** Qwen4 at 1M uses roughly 48 GB inside WSL. `%USERPROFILE%\.wslconfig` currently allows
  64 GB. After changing it, run `wsl --shutdown`, then start Docker Desktop again.
- **Docker memory limit:** do not set one for these containers; the engine plans from host RAM and a low
  limit gets it killed.
- **Windows Defender:** exclude `E:\strata` and Docker's disk folder (`E:\docker`) so scanning does not
  slow model loads.
- **Backups:** `strata-data/` is not source. Back it up only if re-downloading is expensive.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `Docker Desktop is not running` | Start Docker Desktop, wait for the engine, rerun. |
| `Port 8899 is still held by …` | Docker's relay can hold it briefly; the script waits 60 s. If another process owns it, stop that process or change `host_port` in `models.yaml`. |
| Container exits before the API answers | `docker logs --tail 100 <container>` shows why. Rerun the switch; finished downloads are reused. |
| First switch seems stuck | Normal: the model is downloading or loading. Follow `docker logs -f <container>`. |
| Config changes ignored | The container is recreated only when `models.yaml` differs. Check `.\Switch-Strata.ps1 status`, then run the switch again. |
| Remove one model | `docker rm -f strata-qwen4`; delete its folder under `strata-data\Strata-data\models` to reclaim disk. |

More in [switch.md](switch.md).
