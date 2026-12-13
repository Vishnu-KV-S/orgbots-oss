"""The speech models, loaded once per process and shared by every call.

Both run through ONNX Runtime: on the GPU when the CUDA build is installed (the
server's image), on the CPU otherwise (a laptop, the tests). Each call has its own
pipeline but borrows these; an ONNX session's `run` is safe from several threads.

- **Speech to text:** NVIDIA Parakeet TDT 0.6B v2, English only, through `onnx-asr`.
- **Text to speech:** Kokoro 82M through `kokoro-onnx`.

Weights download on first use into `ORGBOTS_VOICE_MODELS` (a volume on the server, so a
new container doesn't fetch them again).
"""

from __future__ import annotations

import threading
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import onnxruntime as ort
from loguru import logger

from orgbots_voice.config import Settings

KOKORO_RELEASE = "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"
KOKORO_FILES = {"fp32": "kokoro-v1.0.onnx", "fp16": "kokoro-v1.0.fp16.onnx", "int8": "kokoro-v1.0.int8.onnx"}
KOKORO_VOICES = "voices-v1.0.bin"

PARAKEET = "nemo-parakeet-tdt-0.6b-v2"
"""English only, which is what makes it this small and this accurate."""


_preloaded = False


def gpu_available() -> bool:
    global _preloaded
    if "CUDAExecutionProvider" not in ort.get_available_providers():
        return False
    # The CUDA and cuDNN libraries come from pip (docker/voice/Dockerfile): loaded from
    # there, not looked for on the system.
    if not _preloaded and hasattr(ort, "preload_dlls"):
        try:
            ort.preload_dlls()
        except Exception as exc:  # noqa: BLE001 - the CPU still works
            logger.warning(f"Preloading CUDA libraries failed: {exc}")
        _preloaded = True
    return True


def providers() -> list[str]:
    if gpu_available():
        return ["CUDAExecutionProvider", "CPUExecutionProvider"]
    return ["CPUExecutionProvider"]


@dataclass
class Models:
    asr: Any
    kokoro: Any
    gpu: bool


_models: Models | None = None
_lock = threading.Lock()


def _fetch(url: str, dest: Path) -> None:
    if dest.exists():
        return
    dest.parent.mkdir(parents=True, exist_ok=True)
    partial = dest.with_suffix(dest.suffix + ".part")
    logger.info(f"Downloading {url}")
    urllib.request.urlretrieve(url, partial)
    partial.rename(dest)


def load(settings: Settings) -> Models:
    """The shared models, loading them the first time."""
    global _models
    with _lock:
        if _models is not None:
            return _models
        import onnx_asr
        from kokoro_onnx import Kokoro

        root = Path(settings.models_dir)
        gpu = gpu_available()
        # On the GPU full precision costs nothing; on a CPU the int8 exports are several
        # times faster for a barely audible difference.
        precision = settings.kokoro_precision or ("fp32" if gpu else "int8")
        model = root / "kokoro" / KOKORO_FILES[precision]
        voices = root / "kokoro" / KOKORO_VOICES
        _fetch(f"{KOKORO_RELEASE}/{model.name}", model)
        _fetch(f"{KOKORO_RELEASE}/{KOKORO_VOICES}", voices)
        session = ort.InferenceSession(str(model), providers=providers())
        kokoro = Kokoro.from_session(session, str(voices))

        asr = onnx_asr.load_model(
            PARAKEET,
            root / "parakeet",
            quantization=None if gpu else "int8",
            providers=providers(),
        )
        logger.info(f"Speech models ready ({'GPU' if gpu else 'CPU'}, Kokoro {precision})")
        _models = Models(asr=asr, kokoro=kokoro, gpu=gpu)
        return _models
