# syntax=docker/dockerfile:1.7
#
# The voice service (voice/, orgbots_voice): realtime voice calls on the server's GPU.
# WebRTC audio in, Parakeet (speech to text) and Smart Turn, the bot through Orgbots'
# API, Kokoro and the robot voice back out. Run with the GPU and on the orgbots-voice
# network (scripts/ci/deploy.sh does both):
#
#   docker build -f docker/voice/Dockerfile -t orgbots-voice .
#   docker run --gpus all --network orgbots-voice -v orgbots-voice-models:/models orgbots-voice
#
# The models download into /models on first start (a volume, so only once).
#
# ONNX Runtime's CUDA build replaces the CPU one; its CUDA and cuDNN libraries come from
# pip (the `cuda`/`cudnn` extras), so the image needs no CUDA base, only the host's
# NVIDIA driver through the NVIDIA container toolkit. 1.32 is built for CUDA 13, which
# needs driver 580 or newer (`nvidia-smi`); on an older driver build with
# --build-arg ORT_GPU=1.22.0 (CUDA 12). Without a usable GPU it still runs, on the CPU.
FROM python:3.12-slim-bookworm

ARG ORT_GPU=1.32.0

ENV PYTHONUNBUFFERED=1 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    ORGBOTS_VOICE_HOST=0.0.0.0 \
    ORGBOTS_VOICE_PORT=3200 \
    ORGBOTS_VOICE_MODELS=/models \
    HF_HOME=/models/hf

COPY --from=ghcr.io/astral-sh/uv:0.12 /uv /usr/local/bin/uv

# A C++ compiler: pyworld (the robot voice styles) has no Linux wheels and builds here.
RUN apt-get update \
 && apt-get install -y --no-install-recommends g++ \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /voice
COPY voice/pyproject.toml voice/uv.lock ./
# The downloads are kept in a cache on the build host (BuildKit's cache mount): when the
# lock changes, only what's new is fetched, not the ~1.5 GB of CUDA libraries again.
RUN --mount=type=cache,target=/root/.cache/uv,id=orgbots-voice-uv \
    uv sync --frozen --no-dev --no-install-project \
 && uv pip uninstall --python .venv/bin/python onnxruntime \
 && uv pip install --python .venv/bin/python "onnxruntime-gpu[cuda,cudnn]==${ORT_GPU}"

COPY voice/orgbots_voice ./orgbots_voice

# Not "voice": Debian already has a system group by that name (audio devices).
RUN useradd --create-home --uid 1000 orgbots \
 && mkdir -p /models \
 && chown orgbots:orgbots /models
USER orgbots

EXPOSE 3200
HEALTHCHECK --interval=30s --timeout=5s --start-period=600s \
  CMD .venv/bin/python -c "import urllib.request,json,sys; sys.exit(0 if json.load(urllib.request.urlopen('http://127.0.0.1:3200/health'))['ready'] else 1)"
CMD [".venv/bin/python", "-m", "orgbots_voice.app"]
