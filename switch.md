# switch.md — one RTX 4080, two models: Qwen3.8-Flash-Next ↔ Qwen4-35B-A3B

*Notebook style: markdown cells explain, `### In [n]:` cells are for copying, `### Out[n]:` is what this machine printed. Run PowerShell cells from `E:\strata`.*

**This machine:** RTX 4080 16 GB · i9-13900K · 96 GB RAM · Windows 11 · Docker Desktop (WSL2, 64 GB) · models on `E:` NVMe.

**The design in one paragraph.** Two containers, one per model, sharing `E:\strata\strata-data` and one API key. Only one runs at a time, because either can use the whole GPU. A switch is "stop the other, start this one" — nothing is downloaded or configured twice, and clients keep the same URL and key. `models.yaml` is the single source of truth: image, environment, port and container name live there, and the scripts turn that into Docker calls.

Why two containers instead of one with different settings?

- A container's environment is fixed at creation. One container for two models would mean delete and recreate on every switch.
- Each model keeps its own saved launcher settings under `/data/config/strata/launch-presets/` (`docker`, `qwen4`), so tuning one cannot overwrite the other.
- Qwen3.8 keeps its tested `0.2.33` image; Qwen4 uses `0.2.34`. Containers are independent; their files under `strata-data` are shared.
- Editing `models.yaml` only recreates the container whose image, env, port or mount actually changed.

| | Qwen3.8-Flash-Next | Qwen4-35B-A3B |
|---|---|---|
| Id / container | `qwen38` / `strata-qwen38` | `qwen4` / `strata-qwen4` |
| Saved preset | `docker` (Strata's built-in default name) | `qwen4` |
| Image | `ghcr.io/niko1221/strata:0.2.33-cuda13` | `ghcr.io/niko1221/strata:0.2.34-cuda13` |
| Model | `FAMILY=qwen`, `MODEL=IQ3_XXS` | `FAMILY=qwen4-35b-a3b`, `MODEL=Compact` |
| Context | 256K, `KV=k8v4` | 1M, `KV=int8` |
| Pictures | `VISION=cpu` (vision shard) | `VISION=cpu` (`Qwen4-35B-A3B-Vision.strata`, 0.83 GB) |
| Drafting | `DRAFTING=dflash2` | `DRAFTING=dflash2` |
| Disk in `strata-data` | ~70.6 GB (`IQ3_XXS`) | ~41.6 GB (`qwen4-35b-a3b`: Compact 14.2, PLE-Q8_0 20.3, Vision 0.83, MTP 0.35, unpacked main ~6) |
| API | `http://127.0.0.1:8899/v1`, key in `strata-config\api-key.txt` | same |

---

## 1. Check where you are

```powershell
### In [1]:
& E:\strata\Switch-Strata.ps1 status
```

```text
### Out[1]:
qwen38   strata-qwen38   exited
qwen4    strata-qwen4    running
```

`status` only reads Docker. `not created` means that model's container has not been made yet; the first switch creates it.

---

## 2. The catalog: `models.yaml`

You normally never type image names or environment variables by hand. Edit `models.yaml`, then switch; the script compares it with the real container and acts.

```yaml
### In [2]: E:\strata\models.yaml
default_model: qwen38
host_port: 8899

models:
  qwen38:
    label: "Qwen3.8-Flash-Next (IQ3_XXS, 256K, vision)"
    container: strata-qwen38
    preset: docker
    image: ghcr.io/niko1221/strata:0.2.33-cuda13
    env:
      FAMILY: qwen
      MODEL: IQ3_XXS
      CONTEXT: 256k
      KV: k8v4
      VISION: cpu
      DRAFTING: dflash2
      STRATA_SET: "mmap-experts=off resident-experts=on vram-reserve-mib=1856"

  qwen4:
    label: "Qwen4-35B-A3B Compact (1M, vision)"
    container: strata-qwen4
    preset: qwen4
    image: ghcr.io/niko1221/strata:0.2.34-cuda13
    env:
      FAMILY: qwen4-35b-a3b
      MODEL: Compact
      CONTEXT: 1048576
      KV: int8
      VISION: cpu
      DRAFTING: dflash2
      STRATA_SET: "vram-reserve-mib=1856"
```

- `default_model` is what `Install-Strata.ps1` starts when `-Model` is omitted.
- `host_port` is shared by both containers. Change it, then also update OpenCode's `baseURL` and rerun `Install-Strata.ps1` (as Administrator) so the firewall rule follows.
- `container`, `preset`, `label`, `image`, `env`: the field comments at the top of the file explain each one. `env` values are Strata launcher variables: `CONTEXT`, `KV`, `VISION`, `DRAFTING`, `PARALLEL`, `TUNE`, `STRATA_SET`, …
- YAML rules: indent with spaces, not tabs; quote values that contain `: ` or start with `[`/`{`; `#` starts a comment after whitespace. Env keys must be `UPPER_SNAKE_CASE`.

Check the file and the drift logic without touching Docker:

```powershell
### In [3]:
& E:\strata\Test-Strata.ps1
```

```text
### Out[3]:
All 13 checks passed.
```

After an edit, run `.\Switch-Strata.ps1 <id>`. If the container already matches, it is kept as is. If not, the script prints why and recreates only that container; data, downloads and presets are kept. Drift reasons look like this:

```text
strata-qwen4 differs from models.yaml (image ghcr.io/...:0.2.33-cuda13 -> ghcr.io/...:0.2.34-cuda13); recreating ...
```

Possible reasons: `image old -> new`, `CONTEXT=old -> new` (or any env key, including `missing KEY`), `API_KEY differs` (keys are never printed), `port -> 0.0.0.0:8899`, `data old -> new`, `missing /data mount`.

To add a third model: copy an entry, give it a new id, a new `container` and a new `preset`. If its image or files are new to Windows, run `.\Install-Strata.ps1 -Model <id>` once; otherwise `.\Switch-Strata.ps1 <id>` creates it.

---

## 3. Switch to Qwen4-35B-A3B

```powershell
### In [4]:
& E:\strata\Switch-Strata.ps1 qwen4
```

```text
### Out[4]:
Stopping strata-qwen38 (qwen38) ...
Starting strata-qwen4 ...
Waiting for http://127.0.0.1:8899/v1/models ...
[14:37:43] container running - waiting for model API ...
[14:37:58] container running - waiting for model API ...
...
[14:40:13] container running - waiting for model API ...
Serving: qwen4-35b-a3b-compact on http://127.0.0.1:8899/v1 (strata-qwen4, qwen4)
```

That switch took about two and a half minutes here (stop, start, model load; files already on disk). The script does, in order:

1. Checks that Docker is reachable.
2. Stops whichever other container is running (`docker stop -t 120`).
3. Checks the target against `models.yaml`; recreates it if it drifted, creates it if it does not exist (passing `HF_TOKEN` from the `hf` CLI when available), or starts it if it exists.
4. Waits up to 60 s for the port to be released, then polls `http://127.0.0.1:8899/v1/models` every 15 s for up to 12 hours and exits when the API answers. If the container exits instead, it stops early and tells you which log command to run.

The first line is different on a fresh container:

```text
Creating strata-qwen4 for qwen4 (Qwen4-35B-A3B Compact (1M, vision)) ...
First start may download the model. Watch it: docker logs -f strata-qwen4
```

A fresh download is about 42 GB on disk (`qwen4-35b-a3b` folder); the launcher's progress line covers the 16.2 GB Compact files, and the rest comes as extras. From a second terminal:

```powershell
### In [5]:
docker logs -f strata-qwen4
```

```text
### Out[5]:
Starting Strata: qwen4-35b-a3b/Compact (preset 'qwen4').
[!] 1M is more than the model was trained on (256K). Setup adds rope scaling for it (experimental); answers may get less reliable.
    The model files are already on this computer (16.2 GB); checking them
    ...
    Loading the model… 45 s
```

On the very first start it also downloads the files, and the log includes `DFlash2 answers one request at a time, so Strata set this model to one request at a time.` That is the drafter working as designed; see the tuning notes.

Want the prompt back immediately? `.\Switch-Strata.ps1 qwen4 -SkipWait` returns after `docker start` and leaves the loading to the container.

---

## 4. Switch back to Qwen3.8-Flash-Next

```powershell
### In [6]:
& E:\strata\Switch-Strata.ps1 qwen38
```

```text
### Out[6]:
Stopping strata-qwen4 (qwen4) ...
Starting strata-qwen38 ...
Waiting for http://127.0.0.1:8899/v1/models ...
[14:29:44] container running - waiting for model API ...
[14:29:59] container running - waiting for model API ...
...
[14:34:30] container running - waiting for model API ...
Serving: qwen3.8-flash-next-iq3_xxs on http://127.0.0.1:8899/v1 (strata-qwen38, qwen38)
```

Qwen3.8 took about six and a half minutes on that measured switch: its experts are resident in RAM (`mmap-experts=off resident-experts=on`), so loading is slower than Qwen4's. The server id in the `Serving:` line comes from Strata's `/v1/models`, not from the catalog id.

Switching to a model that is already running is a no-op — nothing is stopped or restarted, the script only confirms the API answers:

```powershell
### In [7]:
& E:\strata\Switch-Strata.ps1 qwen4      # while qwen4 is already running
```

```text
### Out[7]:
strata-qwen4 is already running.
Waiting for http://127.0.0.1:8899/v1/models ...
Serving: qwen4-35b-a3b-compact on http://127.0.0.1:8899/v1 (strata-qwen4, qwen4)
```

Case does not matter: `qwen4`, `Qwen4`, `QWEN4` all resolve. An unknown id prints the valid ids and the hint to look at `models.yaml`.

---

## 5. Talk to the API

Strata ignores the model name in a request (any name is served by whatever is loaded), so `/v1/models` is the truth about what is running.

```powershell
### In [8]:
$key = (Get-Content E:\strata\strata-config\api-key.txt -Raw).Trim()
(Invoke-RestMethod http://127.0.0.1:8899/v1/models -Headers @{ Authorization = "Bearer $key" }).data.id
```

```text
### Out[8]:
qwen4-35b-a3b-compact
```

A real chat call in PowerShell, no SDK needed:

```powershell
### In [9]:
$body = @{
    model    = "local"
    messages = @(@{ role = "user"; content = "What is an MoE model? Answer in one short sentence." })
} | ConvertTo-Json -Depth 5

$reply = Invoke-RestMethod http://127.0.0.1:8899/v1/chat/completions `
    -Method Post `
    -Headers @{ Authorization = "Bearer $key" } `
    -ContentType "application/json" `
    -Body $body

$reply.choices[0].message.content
```

```text
### Out[9]:
A Mixture-of-Experts (MoE) model is a neural network that contains many "expert" subnetworks plus a router that activates only a few of them for each input, giving huge total capacity while keeping computation per token low.
```

That answer took 4.5 s and reported 146 completion tokens, 96 of them thinking (`reasoning_tokens`). Thinking is returned separately in `reasoning_content`; `content` is the final answer. Any OpenAI-compatible client works the same way with base URL `http://127.0.0.1:8899/v1` and the key above.

---

## 6. Pictures (text + image)

Both models read images. On a 16 GB card the picture reader runs on the processor (`VISION=cpu`), which is what both catalog entries set. In OpenCode, attach or paste an image; from the CLI:

```powershell
### In [10]:
opencode run --model kira/qwen4#none -f .\picture.png "What color is this image? One word."
```

```text
### Out[10]:
red
```

That was a solid red PNG, answered in 3.7 s. JPEG, PNG, BMP, GIF, WebP, TIFF and AVIF work. Through the API, send an `image_url` content part with a `data:image/...;base64,...` URL.

---

## 7. OpenCode

`C:\Users\kibotu\.config\opencode\opencode.jsonc` uses the v2 config shape (`providers`, not `provider`). The previous file is next to it as `opencode.jsonc.bak-before-v2`. The Strata provider:

```jsonc
### In [11]: opencode.jsonc (excerpt)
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
```

What matters in there:

- **`{file:E:/strata/strata-config/api-key.txt}`** — OpenCode reads the shared key from disk at startup; the key never sits in the config. Verified live: `kira/qwen4` answers with no key in the JSON.
- **`headerTimeout` / `chunkTimeout` = 900000 ms** — 15 minutes, enough for a cold model load and long thinking.
- **`reasoningField: reasoning_content`** — Strata puts thinking in `reasoning_content`; this tells OpenCode where to find it. With `reasoning.supported`, OpenCode can show and control thinking.
- **Limits** — `input` is context minus the reply/thinking reserve. `qwen` is 256K, `qwen4` is 1M. Strata ignores the requested name, so picking the wrong entry still answers; what you lose is the right context window, output limit and attachment metadata. Switch the picker after switching the container (`/models`): `Kira (Strata local) → Qwen4 35B A3B Compact (1M)` while `strata-qwen4` runs, `Qwen3.8 Flash Next GSQ (IQ3_XXS)` while `strata-qwen38` runs.
- **Variants** — no suffix is the server default (high effort). `#low` sends `reasoningEffort: low` with a 2,048-token budget; `#none` sends `reasoning_effort: none` (no thinking, fastest); `#budget` caps the default effort at 4,096 tokens. The top-level `"model": "kira/qwen"` stays on Qwen3.8, and `agents.title.model` is `kira/qwen#none` so chat titles do not spend thinking tokens.
- **Compaction** — `"auto": true`, `"background": false`, `"buffer": "47.68%"`. Strata's own reply/thinking reserve is 47.68% of the input limit (~123K of 258,048 at 256K, ~498K of 1,044,480 at 1M); the same buffer makes OpenCode compact at the point where the server would start running out of room, instead of failing mid-request.

Live checks from the CLI:

```powershell
### In [12]:
opencode run --model kira/qwen4 "Reply with exactly: ok"
opencode run --model kira/qwen4#none "Reply with exactly: ok"
```

```text
### Out[12]:
ok
ok
```

With `strata-qwen38` running, `opencode run "Reply with exactly: ok"` (the default `kira/qwen`) also answered `ok`.

---

## 8. Tuning and performance notes

Everything here is optional; the defaults in `models.yaml` are already the settings chosen for a 16 GB card.

1. **RAM (`.wslconfig`).** Qwen4 at 1M is roughly `38.3 GB model + 10 GiB int8 KV ≈ 48.5 GB` inside WSL. `%USERPROFILE%\.wslconfig` currently allows `memory=64GB` and `swap=16GB` (`E:\wsl\swap.vhdx`). Observed: that is enough — the 20.3 GB `Qwen4-35B-A3B-PLE-Q8_0.gguf` is on disk and Qwen4 loads with it at 64 GB. If you ever see memory errors, raising `memory=80GB` gives headroom at the cost of Windows page cache; run `wsl --shutdown`, then start Docker Desktop again. Check with `Get-Content $HOME\.wslconfig`.
2. **1M vs 256K.** Qwen4 was trained at 256K. At `CONTEXT: 1048576` the launcher adds YaRN rope scaling automatically and labels it experimental (`[!] 1M is more than the model was trained on (256K)` in the log). It works for long sessions, but answers can get less reliable past ~256K and prefill is slower. For native 256K, set `CONTEXT: 256k` for `qwen4` in `models.yaml` and switch.
3. **KV cache format.** `KV: int8` is the recommended default (fast prompt processing, ~10 GiB at 1M). `q4_0` halves that but is measurably less exact; use it only if memory is tight.
4. **Drafter and concurrency.** `DRAFTING: dflash2` speeds up a single conversation. The first-start log says `DFlash2 answers one request at a time, so Strata set this model to one request at a time.` Leave `PARALLEL` unset unless you need concurrent chats; then try `PARALLEL: 2` under `env` in `models.yaml`, switch, and watch the log. The Strata docs report `--parallel 2` on a 16 GB card at about 145 tok/s aggregate (~95 per chat).
5. **Thinking effort.** Default is `high`. Per request, Strata takes `reasoning_effort` (`low`, `high`, `xhigh`, `off`); OpenCode exposes `#low`, `#none` and `#budget` as above. Use no/low thinking for boilerplate and high/xhigh for hard problems.
6. **Loop (2 passes)** only applies to the Unsloth `UD-Q4_K_XL` build on NVIDIA per the docs; the `Compact` build does not get it. Leave `LOOP` unset.
7. **Windows Defender:** exclude `E:\strata` and Docker's disk folder (`E:\docker`) from real-time scanning so model loads are not slowed.
8. **Docker memory limit:** do not set one on either container. The engine plans from host RAM and a low container limit gets it killed. `Switch-Strata.ps1` sets none.
9. **Image versions and shared state.** Qwen3.8 is pinned to `0.2.33`, Qwen4 runs `0.2.34`. Because both containers share `/data`, a launcher from another image version may note it is making the saved run settings again (observed when Qwen4 first started on `0.2.34`: `The saved run settings strata-iq3_xxs.json name ... which this image does not have ... making them again. The model files are kept.`). That is settings, not a re-download. To align both on `0.2.34`, change `qwen38`'s `image` in `models.yaml` and run `.\Switch-Strata.ps1 qwen38`; the drift check recreates only that container.
10. **Tuning.** Both saved presets currently have `tune: "skip"`, which is also Strata's default. To let Strata measure and pick the fastest settings once for a model, add `TUNE: quick` (or `thorough`) under its `env` in `models.yaml` and switch; the container is recreated, the run takes longer, and the result is saved in that model's preset. Keep the line in `models.yaml` so the container env keeps matching. If the 16 GB card is treated as too small, add `TUNE_ALLOW_SMALL: "1"` (passes `--tune-allow-small`). To tune again later, add `RETUNE: "1"`.

---

## 9. Housekeeping: Hugging Face token and removal

Strata's downloader signs in to Hugging Face when `HF_TOKEN` is set. `Switch-Strata.ps1` looks for a token in this order — `hf auth token`, then `$env:HF_TOKEN`, then `%USERPROFILE%\.env` (`HF_TOKEN=` or `HUGGING_FACE_HUB_TOKEN=`) — and passes it as `HF_TOKEN` only when it creates a container. It is never stored in `models.yaml` or the repo.

```powershell
### In [13]:
hf auth whoami           # confirm the stored token
hf auth login --force    # replace it if whoami says "Invalid user token"
```

- `hf auth whoami` checks the token with Hugging Face. `hf auth token` prints whatever is stored, even a stale token; the switch script asks `hf auth whoami` and skips a token that Hugging Face explicitly rejects, printing a yellow hint to run `hf auth login --force`.
- When this repo was set up, `hf auth whoami` reported `Error: Invalid user token`. The stored token was therefore not passed to new containers until refreshed. Both models' files are already downloaded, so only future downloads are affected.
- An existing container does not gain `HF_TOKEN` later; it is injected on creation. Forcing a recreate (for example by changing a value in `models.yaml` and switching) adds it. Without a valid token, public downloads still work but may be rate-limited.
- No token found at all prints: `Hint: no Hugging Face token found. Run 'hf auth login' to avoid anonymous download limits.`

To remove a model completely:

```powershell
docker rm -f strata-qwen4
Remove-Item -Recurse -Force E:\strata\strata-data\Strata-data\models\qwen4-35b-a3b
```

That frees ~41.6 GB; its drafter pack is `strata-data\Strata-data\dflash2\qwen4-35b-a3b-dflash2.q4_0-selq4.pack` (0.21 GB) if you want that too. Shared files used by Qwen3.8 stay.

---

## 10. Troubleshooting

| Symptom | What to do |
|---|---|
| `Docker Desktop is not running. Start Docker Desktop, wait for its engine, then rerun.` | Start Docker Desktop, wait for the whale to settle, rerun. |
| `Port 8899 is still held by PID <n> (<name>). Stop that process, or change host_port in models.yaml and rerun.` | The script already waited 60 s for Docker's relay. Stop that process, or change `host_port` in `models.yaml`, update OpenCode's `baseURL`, and rerun `Install-Strata.ps1` (elevated) for the firewall rule. |
| `strata-qwen4 is exited before the API was ready. Check: docker logs --tail 100 strata-qwen4` | The container stopped during load. The log shows why; fix it and rerun. Finished downloads and setup steps are reused. |
| `Timed out waiting for the model API on port 8899. Check: docker logs --tail 200 <container>` | Only after 12 hours. Follow the log; on a fresh machine a download is the usual reason. |
| First switch seems stuck on `waiting for model API` | Normal: the model is loading or downloading. Watch `docker logs -f <container>` from another window. |
| A YAML edit seems ignored | Run `.\Switch-Strata.ps1 <id>`; it prints `differs from models.yaml (...); recreating ...` only when the container really differs. Compare `docker inspect <container>` env with the entry in `models.yaml` if unsure. |
| `hf auth whoami` says `Invalid user token` | `hf auth login --force`; new containers get the refreshed token. |
| LAN / remote access | Firewall rule `Strata API TCP 8899` allows the local subnet and Tailscale (`100.64.0.0/10`) only. Away from home: `tailscale serve --bg 8899` on this PC, then use the printed HTTPS hostname followed by `/v1`. Do not port-forward the API on your router. |
