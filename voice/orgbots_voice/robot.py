"""The bot's voice styles: Kokoro's own voice, or one of four robots made from it.

- **Natural:** Kokoro as it speaks.
- **Droid:** the pitch hops between notes, held a moment on each, as a droid's chirps
  do, in a small room.
- **AI robot:** one steady pitch, with a soft chorus and a little reverb: a polished,
  synthetic assistant.
- **Sci-fi droid:** the hopping notes through a slow phaser.
- **Retro computer:** one steady pitch with a little digital crunch.

Every style, Natural too, ends in the same medium room (`_room`).

The robots are made with the WORLD vocoder (`pyworld`): each chunk of speech is split
into its pitch, its spectral envelope (the voice's colour, which carries the words) and
its breathiness, the pitch is replaced (flat, or stepped between notes), and the voice is
rebuilt. The words stay clear because the envelope is kept. The finishing effects are
Spotify's `pedalboard`, run with their state carried from chunk to chunk.

WORLD needs no state between chunks: Kokoro hands over a phrase at a time, and each is
rebuilt on its own. The pitch the robot holds is taken from the first phrase of the
call and kept, so the voice doesn't shift from one sentence to the next. It costs a few
per cent of real time on a CPU.
"""

from __future__ import annotations

import numpy as np
import pyworld
from pedalboard import Bitcrush, Chorus, HighpassFilter, Pedalboard, Phaser, Reverb

STYLES: list[dict[str, str]] = [
    {"id": "natural", "name": "Natural", "about": "Kokoro’s own voice"},
    {"id": "droid", "name": "Droid", "about": "Its pitch hops between notes"},
    {"id": "ai", "name": "AI robot", "about": "One steady pitch, a soft chorus"},
    {"id": "scifi", "name": "Sci-fi droid", "about": "Hopping notes through a phaser"},
    {"id": "retro", "name": "Retro computer", "about": "One steady pitch, a little crunch"},
]
DEFAULT_STYLE = "natural"

LIFT = 1.12
"""The robots speak a little higher than the voice they come from (about two semitones)."""

FRAME_MS = 5.0
"""WORLD's analysis step: fine enough for speech."""

STEP_MS = 120
"""How long a droid holds each note before it hops."""


def style_id(asked: object) -> str:
    known = {s["id"] for s in STYLES}
    return asked if isinstance(asked, str) and asked in known else DEFAULT_STYLE


class StyledVoice:
    """One call's voice: its style's effect, with what carries between chunks — the held
    pitch and the finishing effects' tails."""

    def __init__(self, style: str, sample_rate: int) -> None:
        self.style = style_id(style)
        self.sample_rate = sample_rate
        self._base: float | None = None
        self._room = Room(sample_rate) if self.style == "droid" else None
        self._board = _finish(self.style)
        # Every voice, Natural too, then speaks in a room (its tail carries across chunks).
        self._space = Pedalboard([_room()])

    def process(self, samples: np.ndarray) -> np.ndarray:
        """A chunk of float samples in [-1, 1], in the style; about the same length."""
        x = np.asarray(samples, dtype=np.float32)
        if x.size == 0:
            return x
        y = x
        if self.style != "natural":
            y = self._rebuild(x, stepped=self.style in ("droid", "scifi"))
            if self._room is not None:
                y = self._room.process(y)
            if self._board is not None:
                y = self._board(y, self.sample_rate, reset=False)
        y = self._space(y, self.sample_rate, reset=False)
        return np.clip(y, -1, 1).astype(np.float32)

    def _rebuild(self, x: np.ndarray, *, stepped: bool) -> np.ndarray:
        rate = self.sample_rate
        d = x.astype(np.float64)
        f0, t = pyworld.dio(d, rate, frame_period=FRAME_MS)
        f0 = pyworld.stonemask(d, f0, t, rate)
        envelope = pyworld.cheaptrick(d, f0, t, rate)
        breath = pyworld.d4c(d, f0, t, rate)
        voiced = f0 > 0
        if self._base is None and voiced.any():
            self._base = float(np.median(f0[voiced])) * LIFT
        base = self._base or 200.0
        if stepped:
            # The pitch held on whole tones near the voice's own, a new note every STEP_MS.
            semis = 12 * np.log2(np.where(voiced, f0 * LIFT, base) / base)
            semis = np.clip(np.round(np.round(semis) / 2) * 2, -4, 6)
            hold = max(1, int(STEP_MS / FRAME_MS))
            for i in range(0, semis.size, hold):
                semis[i : i + hold] = semis[i]
            pitch = np.where(voiced, base * 2 ** (semis / 12), 0.0)
        else:
            pitch = np.where(voiced, base, 0.0)
        y = pyworld.synthesize(pitch, envelope, breath, rate, frame_period=FRAME_MS)
        return (
            y[: x.size].astype(np.float32)
            if y.size >= x.size
            else np.pad(y, (0, x.size - y.size)).astype(np.float32)
        )


def _room() -> Reverb:
    """The room every voice speaks in: a medium room, heard but close (picked by ear
    over no room and a larger hall)."""
    return Reverb(room_size=0.45, damping=0.5, wet_level=0.22, dry_level=0.85, width=1.0)


def _finish(style: str) -> Pedalboard | None:
    """Each robot's finishing effects, as they were heard and chosen."""
    if style == "ai":
        return Pedalboard(
            [
                Chorus(rate_hz=0.8, depth=0.18, centre_delay_ms=9, mix=0.45),
                Reverb(room_size=0.25, wet_level=0.12, dry_level=0.9),
            ]
        )
    if style == "scifi":
        return Pedalboard(
            [Phaser(rate_hz=0.6, depth=0.5, mix=0.35), Reverb(room_size=0.2, wet_level=0.1, dry_level=0.9)]
        )
    if style == "retro":
        return Pedalboard(
            [
                Bitcrush(bit_depth=8),
                HighpassFilter(cutoff_frequency_hz=120),
                Reverb(room_size=0.15, wet_level=0.08, dry_level=0.92),
            ]
        )
    return None


REVERB_WET = 0.14
"""How much of the room is heard: enough to give the voice air, not an echo."""

COMB_DELAYS_MS = (29.7, 37.1, 41.1, 43.7)
ALLPASS_DELAYS_MS = (5.0, 1.7)
ROOM_FEEDBACK = 0.62
"""The room's size: a tail of about half a second, a small, soft room."""


class Room:
    """A subtle reverb (Schroeder's: four combs in parallel, two all-passes in series),
    its tails carried from chunk to chunk.

    A feedback filter `y[n] = x[n-D] + g·y[n-D]` only looks back `D` samples, so a block
    of at most `D` samples depends on history alone and is computed in one vector
    operation: the loop runs per block, not per sample.
    """

    def __init__(self, sample_rate: int, wet: float = REVERB_WET) -> None:
        self.wet = wet
        self._combs = [_Feedback(int(sample_rate * ms / 1000)) for ms in COMB_DELAYS_MS]
        self._allpasses = [_Feedback(int(sample_rate * ms / 1000)) for ms in ALLPASS_DELAYS_MS]
        self._last = np.float32(0)

    def process(self, samples: np.ndarray) -> np.ndarray:
        x = np.asarray(samples, dtype=np.float32)
        if self.wet <= 0 or x.size == 0:
            return x
        tail = sum(c.comb(x, ROOM_FEEDBACK) for c in self._combs) / len(self._combs)
        for a in self._allpasses:
            tail = a.allpass(tail, 0.5)
        # A gentle low-pass on the tail: a real room's walls swallow the highs.
        soft = np.empty_like(tail)
        soft[0] = 0.5 * (tail[0] + self._last)
        soft[1:] = 0.5 * (tail[1:] + tail[:-1])
        self._last = tail[-1]
        return (x + self.wet * soft).astype(np.float32)


class _Feedback:
    def __init__(self, delay: int) -> None:
        self.d = max(1, delay)
        self.y = np.zeros(self.d, dtype=np.float32)  # the last `d` outputs
        self.x = np.zeros(self.d, dtype=np.float32)  # the last `d` inputs (all-pass)

    def comb(self, x: np.ndarray, g: float) -> np.ndarray:
        """`y[n] = x[n-d] + g·y[n-d]`: the room's echo, starting `d` samples late."""
        out = np.empty_like(x)
        yh, xh = self.y, self.x
        for i in range(0, x.size, self.d):
            block = x[i : i + self.d]
            n = block.size
            y = xh[:n] + g * yh[:n]
            out[i : i + n] = y
            yh = np.concatenate([yh[n:], y])
            xh = np.concatenate([xh[n:], block])
        self.y, self.x = yh, xh
        return out

    def allpass(self, x: np.ndarray, g: float) -> np.ndarray:
        out = np.empty_like(x)
        yh, xh = self.y, self.x
        for i in range(0, x.size, self.d):
            block = x[i : i + self.d]
            n = block.size
            y = -g * block + xh[:n] + g * yh[:n]
            out[i : i + n] = y
            yh = np.concatenate([yh[n:], y])
            xh = np.concatenate([xh[n:], block])
        self.y, self.x = yh, xh
        return out
