# Voice calls

A voice call with a bot runs on the server's GPU. The phone only sends and plays
audio, so calls work the same on any iPhone. Without the voice service, the apps
fall back to the phone's or browser's own speech, as before.

```
iPhone ── WebRTC audio (Opus) ──▶ voice service (GPU)
  mic, speaker, echo cancellation     Silero VAD → Parakeet (speech to text) → Smart Turn
                                      → the bot, through Orgbots' API (a chat message)
  ◀──────────── audio ────────────── Kokoro → the call's voice style
```

| Part | What | Where |
|---|---|---|
| Connection | WebRTC (Pipecat SmallWebRTC): audio both ways in 20 ms Opus packets, RTVI events on a data channel | `voice/orgbots_voice/app.py`, iOS `ServerVoiceLink.swift` |
| Hearing speech | Silero VAD | CPU, in the voice service |
| End of turn | Pipecat Smart Turn v3: decides from the voice whether the person finished, so a pause mid-sentence doesn't end the turn | CPU |
| Speech to text | NVIDIA Parakeet TDT 0.6B v2 (English only), ONNX | GPU |
| The bot | The same chat API: `POST /bots/{id}/messages` with `voice: true`, using the caller's own session. The bot answers with the model chosen for it in the chat, with its memory, tools and rules. | Orgbots |
| Text to speech | Kokoro 82M, ONNX, a sentence at a time while the reply is still being written (`/draft`) | GPU |
| Voice style | Natural (Kokoro as it is), or a robot: Droid, AI robot, Sci-fi droid, Retro computer (`robot.py`). The robots rebuild each phrase with the WORLD vocoder (`pyworld`), the pitch held flat or stepped between notes, then finish with Spotify's `pedalboard` effects. Every style, Natural too, ends in the same medium room reverb. Picked in the call's voice menu | CPU, a few per cent of real time; nothing to download |

Talking while the bot speaks interrupts it, and what it hadn't said yet isn't said
later. Every turn of the call is a message in the conversation, as before.

## How a call is set up

1. The app asks `GET /v1/bots/{id}/voice`. When the voice service is up, the answer
   says so and lists its voices and its ICE servers (STUN, TURN).
2. The app sends its WebRTC offer to `POST /v1/bots/{id}/voice/offer?voice=…&style=…`.
   Orgbots checks the caller may talk to the bot, then passes the offer to the voice
   service with the caller's session cookie (and nothing else of theirs) and an
   *owner* hash. Only the same owner may later renegotiate the call or add ICE
   candidates (`PATCH` on the same URL).
3. Audio flows between the phone and the voice service: directly if they can reach
   each other, otherwise through a TURN relay.

The voice service is never published on the host. It shares the Docker network
`orgbots-voice` with the `orgbots` container and accepts calls only from Orgbots
(`RUNTIME_VOICE_SECRET`).

## Turning it on

In `/etc/orgbots/env`:

```sh
ORGBOTS_VOICE_ENABLED=true
RUNTIME_VOICE_SECRET=<a long random string: openssl rand -hex 32>
# A relay for the audio, one of the two below (see "Getting audio through").
ORGBOTS_VOICE_CF_TURN_KEY_ID=...
ORGBOTS_VOICE_CF_TURN_TOKEN=...
```

Then deploy (push to `main`, or `scripts/ci/deploy.sh all`). The deploy builds
`orgbots-voice`, runs it with `--gpus all` on the `orgbots-voice` network, and
connects `orgbots` to that network with `RUNTIME_VOICE_URL=http://orgbots-voice:3200`.
On first start the service downloads its models (Parakeet about 2.5 GB, Kokoro about
330 MB) into the `orgbots-voice-models` volume. Calls are refused with "Voice is
starting up" until they're loaded; `docker logs orgbots-voice` shows progress.

The GPU needs the NVIDIA container toolkit (`docker run --rm --gpus all ubuntu
nvidia-smi` must work). ONNX Runtime 1.32 is built for CUDA 13, which needs NVIDIA
driver 580 or newer. On an older driver, set `ORGBOTS_VOICE_ORT_GPU=1.22.0` (CUDA 12)
and deploy again. Without a usable GPU the service still starts, on the CPU (slower),
and the deploy prints a warning.

The models take about 3 GB of GPU memory together. The service runs up to
`ORGBOTS_VOICE_MAX_CALLS` (8) calls at once and refuses more.

## Getting audio through

A phone on mobile data is behind its carrier's NAT, and this server is reached through
a tunnel, so the two usually can't send UDP to each other directly. A TURN relay that
both can reach carries the audio. Pick one:

**Cloudflare's TURN service (recommended: nothing to open on the server).** Both ends
connect out to Cloudflare, over UDP or TCP/TLS on 443 when UDP is blocked. In the
Cloudflare dashboard, under Realtime → TURN Server, create a TURN key. Put its id and
API token in `ORGBOTS_VOICE_CF_TURN_KEY_ID` and `ORGBOTS_VOICE_CF_TURN_TOKEN`.
Short-lived credentials are minted per call. Its free allowance comfortably covers
voice: a call is about 60 kbit/s each way.

**A TURN server of our own (coturn).** Only if the server has a public IP or a port
forward. Install coturn with `use-auth-secret` and `static-auth-secret=<secret>`, open
UDP/TCP 3478 and its relay range (for example 49160–49200/udp) in the firewall, then
set:

```sh
ORGBOTS_VOICE_TURN_URLS=turn:<public host>:3478?transport=udp,turn:<public host>:3478?transport=tcp
ORGBOTS_VOICE_TURN_SECRET=<the same secret>
```

STUN (`ORGBOTS_VOICE_STUN_URLS`, Cloudflare's by default) is always offered too, for the
networks that allow a direct path.

## Settings

| Variable | Default | |
|---|---|---|
| `ORGBOTS_VOICE_ENABLED` | | `true` to build and run the voice service on deploy. |
| `RUNTIME_VOICE_SECRET` | | Shared by Orgbots and the voice service. Required. |
| `RUNTIME_VOICE_URL` | `http://orgbots-voice:3200` (set by the deploy) | Where Orgbots reaches the voice service. |
| `ORGBOTS_VOICE_CF_TURN_KEY_ID`, `ORGBOTS_VOICE_CF_TURN_TOKEN` | | Cloudflare TURN. |
| `ORGBOTS_VOICE_TURN_URLS`, `ORGBOTS_VOICE_TURN_SECRET` | | Own coturn. |
| `ORGBOTS_VOICE_STUN_URLS` | `stun:stun.cloudflare.com:3478` | Comma-separated; empty for none. |
| `ORGBOTS_VOICE_MAX_CALLS` | `8` | Calls at once. |
| `ORGBOTS_VOICE_KOKORO_PRECISION` | `fp32` on GPU, `int8` on CPU | `fp32`, `fp16` or `int8`. |
| `ORGBOTS_VOICE_ORT_GPU` | `1.32.0` | ONNX Runtime GPU build: `1.22.0` for CUDA 12 drivers. |

## Running it on a laptop

```sh
cd voice && uv sync
ORGBOTS_VOICE_API_URL=http://127.0.0.1:8000/v1 ORGBOTS_VOICE_SECRET=dev uv run python -m orgbots_voice.app
# and in Orgbots' env:
RUNTIME_VOICE_URL=http://127.0.0.1:3200 RUNTIME_VOICE_SECRET=dev
```

On a Mac it runs on the CPU with the int8 models: a few seconds of speech are
transcribed in about 0.2 s and spoken in under a second. `uv run pytest` runs its tests.
On a laptop, phone and server are usually on the same network, so no TURN is needed.
