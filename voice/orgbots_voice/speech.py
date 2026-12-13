"""The two speech services in a call's pipeline: Parakeet listens, Kokoro speaks.

Both are Pipecat services over the shared models (`models`), so a call costs a
pipeline, not a copy of the weights.
"""

from __future__ import annotations

import asyncio
import re
from collections.abc import AsyncGenerator

import numpy as np
from loguru import logger
from pipecat.frames.frames import ErrorFrame, Frame, TranscriptionFrame, TTSAudioRawFrame
from pipecat.services.settings import TTSSettings
from pipecat.services.stt_service import SegmentedSTTService
from pipecat.services.tts_service import TTSService
from pipecat.transcriptions.language import Language
from pipecat.utils.time import time_now_iso8601

from orgbots_voice.robot import StyledVoice

STT_RATE = 16_000

# Kokoro's English voices, by the names people pick from: women's and men's, American
# and British. The first is the default.
VOICES: list[dict[str, str]] = [
    {"id": "af_heart", "name": "Heart", "accent": "American", "gender": "female"},
    {"id": "af_bella", "name": "Bella", "accent": "American", "gender": "female"},
    {"id": "af_nicole", "name": "Nicole", "accent": "American", "gender": "female"},
    {"id": "af_sky", "name": "Sky", "accent": "American", "gender": "female"},
    {"id": "af_nova", "name": "Nova", "accent": "American", "gender": "female"},
    {"id": "af_aoede", "name": "Aoede", "accent": "American", "gender": "female"},
    {"id": "af_kore", "name": "Kore", "accent": "American", "gender": "female"},
    {"id": "af_sarah", "name": "Sarah", "accent": "American", "gender": "female"},
    {"id": "bf_emma", "name": "Emma", "accent": "British", "gender": "female"},
    {"id": "bf_isabella", "name": "Isabella", "accent": "British", "gender": "female"},
    {"id": "bf_alice", "name": "Alice", "accent": "British", "gender": "female"},
    {"id": "am_michael", "name": "Michael", "accent": "American", "gender": "male"},
    {"id": "am_adam", "name": "Adam", "accent": "American", "gender": "male"},
    {"id": "am_puck", "name": "Puck", "accent": "American", "gender": "male"},
    {"id": "am_eric", "name": "Eric", "accent": "American", "gender": "male"},
    {"id": "am_liam", "name": "Liam", "accent": "American", "gender": "male"},
    {"id": "am_onyx", "name": "Onyx", "accent": "American", "gender": "male"},
    {"id": "am_fenrir", "name": "Fenrir", "accent": "American", "gender": "male"},
    {"id": "bm_george", "name": "George", "accent": "British", "gender": "male"},
    {"id": "bm_fable", "name": "Fable", "accent": "British", "gender": "male"},
    {"id": "bm_lewis", "name": "Lewis", "accent": "British", "gender": "male"},
    {"id": "bm_daniel", "name": "Daniel", "accent": "British", "gender": "male"},
]
DEFAULT_VOICE = "af_heart"


def voice_id(asked: object) -> str:
    known = {v["id"] for v in VOICES}
    return asked if isinstance(asked, str) and asked in known else DEFAULT_VOICE


class ParakeetSTT(SegmentedSTTService):
    """English speech to text: each stretch of speech the VAD found, transcribed whole.

    Parakeet on the GPU transcribes a few seconds of speech in tens of milliseconds,
    so the segment is done before the turn detector has decided the person finished.
    """

    def __init__(self, asr: object, **kwargs: object) -> None:
        super().__init__(**kwargs)  # type: ignore[arg-type]
        self._asr = asr

    @property
    def wants_wav_segments(self) -> bool:
        return False

    @property
    def segment_sample_rate(self) -> int:
        return STT_RATE

    def can_generate_metrics(self) -> bool:
        return True

    async def run_stt(self, audio: bytes) -> AsyncGenerator[Frame | None, None]:
        await self.start_processing_metrics()
        samples = np.frombuffer(audio, dtype=np.int16).astype(np.float32) / 32768.0
        try:
            text = await asyncio.to_thread(self._asr.recognize, samples, sample_rate=STT_RATE)  # type: ignore[attr-defined]
        except Exception as exc:  # noqa: BLE001 - one failed segment or sentence, not the call
            logger.exception("Parakeet failed")
            yield ErrorFrame(error=f"speech recognition failed: {exc}")
            return
        finally:
            await self.stop_processing_metrics()
        text = (text or "").strip()
        if text:
            yield TranscriptionFrame(text, self._user_id, time_now_iso8601(), Language.EN, finalized=True)


class StyledKokoroTTS(TTSService):
    """Kokoro in the call's voice style (`robot.STYLES`), a sentence at a time."""

    def __init__(
        self, kokoro: object, *, voice: str, style: str, speed: float = 1.0, **kwargs: object
    ) -> None:
        super().__init__(
            push_start_frame=True,
            push_stop_frames=True,
            settings=TTSSettings(model=None, voice=voice, language=Language.EN),
            **kwargs,  # type: ignore[arg-type]
        )
        self._kokoro = kokoro
        self._voice = voice
        self._style = style
        self._speed = speed
        # One for the whole call, so the robot holds the same pitch sentence to sentence.
        self._styled = StyledVoice(style, 24_000)

    def can_generate_metrics(self) -> bool:
        return True

    async def run_tts(self, text: str, context_id: str) -> AsyncGenerator[Frame, None]:
        text = spoken(text)
        if not text:
            return
        try:
            await self.start_tts_usage_metrics(text)
            stream = self._kokoro.create_stream(  # type: ignore[attr-defined]
                text, voice=self._voice, lang="en-us", speed=self._speed
            )
            async for samples, rate in stream:
                await self.stop_ttfb_metrics()
                if self._styled.sample_rate != rate:
                    self._styled = StyledVoice(self._style, rate)
                # Off the event loop: a robot rebuilds the phrase (tens of milliseconds).
                out = await asyncio.to_thread(self._styled.process, samples)
                pcm = (np.clip(out, -1, 1) * 32767).astype(np.int16).tobytes()
                yield TTSAudioRawFrame(audio=pcm, sample_rate=rate, num_channels=1, context_id=context_id)
        except Exception as exc:  # noqa: BLE001 - one failed segment or sentence, not the call
            logger.exception("Kokoro failed")
            yield ErrorFrame(error=f"speech synthesis failed: {exc}")
        finally:
            await self.stop_ttfb_metrics()


def spoken(text: str) -> str:
    """Text as it should be read aloud: no markdown, no URLs read letter by letter.
    The same rules as the phone's own reader (`voiceForSpeech`)."""
    s = text
    s = re.sub(r"```[\s\S]*?```", " (code) ", s)
    s = re.sub(r"`([^`]*)`", r"\1", s)
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    s = re.sub(r"https?://\S+", " (a link) ", s)
    s = re.sub(r"[*_#>|]+", " ", s)
    s = re.sub(r"(?m)^\s*[-•]\s+", "", s)
    s = re.sub(r"\s+", " ", s)
    return s.strip()
