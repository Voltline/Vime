#!/usr/bin/env python3
"""Synthesizes the bundled key-sound packs.

Every sound is generated here; no recorded or downloaded audio is used.
Each hit is a short noise impulse ringing a bank of heavily damped
resonators, the way a struck key or wood block rings, so the sounds are
brief knocks rather than tones. A pack is one sound for every key, in
three barely different variants picked at random per press.

    Scripts/synthesize_key_sounds.py            writes Shared/Resources/KeySounds/*.wav
    Scripts/synthesize_key_sounds.py OUT_DIR    writes somewhere else
    Scripts/synthesize_key_sounds.py --report   also prints length and loudness per sound

All packs are normalized to the same loudness (RMS of the band a phone
speaker plays). The output is deterministic (fixed seeds), 16-bit mono
WAV at 32 kHz.
"""
import sys
import wave
from pathlib import Path

import numpy as np

RATE = 32_000
ROOT = Path(__file__).resolve().parent.parent
ARGS = [a for a in sys.argv[1:] if not a.startswith("--")]
REPORT = "--report" in sys.argv
OUT = Path(ARGS[0]) if ARGS else ROOT / "Shared/Resources/KeySounds"
# Per-press variants of the one sound: tuning and strength differ just enough
# that fast typing does not sound like a loop, not enough to sound like another key.
VARIANTS = ((0.985, 0.97), (1.0, 1.0), (1.015, 0.98))
TARGET_RMS = 0.05
PEAK_CAP = 0.9


def biquad(x, b, a):
    y = np.zeros_like(x)
    x1 = x2 = y1 = y2 = 0.0
    b0, b1, b2 = b
    _, a1, a2 = a
    for i, v in enumerate(x):
        out = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1, y2, y1 = x1, v, y1, out
        y[i] = out
    return y


def filt(x, kind, freq, q=0.707):
    """RBJ cookbook low-pass / high-pass / band-pass."""
    w = 2 * np.pi * min(freq, RATE * 0.45) / RATE
    alpha = np.sin(w) / (2 * q)
    cos = np.cos(w)
    if kind == "low":
        b = [(1 - cos) / 2, 1 - cos, (1 - cos) / 2]
    elif kind == "high":
        b = [(1 + cos) / 2, -(1 + cos), (1 + cos) / 2]
    else:
        b = [alpha, 0, -alpha]
    a = [1 + alpha, -2 * cos, 1 - alpha]
    return biquad(x, [v / a[0] for v in b], [1, a[1] / a[0], a[2] / a[0]])


def resonator(x, freq, decay):
    """Two-pole resonator ringing at `freq`, dying to 1/e after `decay` seconds."""
    r = np.exp(-1 / (decay * RATE))
    w = 2 * np.pi * freq / RATE
    return biquad(x, [(1 - r) * 2, 0, 0], [1, -2 * r * np.cos(w), r * r])


class Hit:
    """A sound built from strikes placed on one timeline."""

    def __init__(self, seconds, rng):
        # Room for the tails to die out; render() trims the silence.
        self.x = np.zeros(int(seconds * 1.5 * RATE))
        self.rng = rng

    def impulse(self, length, tone=None):
        """A noise burst `length` seconds long; `tone` low-passes it (a softer striker)."""
        n = max(2, int(length * RATE))
        burst = self.rng.standard_normal(n) * np.hanning(n * 2)[n:] ** 1.5
        return filt(burst, "low", tone) if tone else burst

    def strike(self, at, gain, modes, length=0.0008, tone=None, noise=0.0, noise_band=None):
        """Rings `modes` [(freq, decay, amp)] from a burst at `at` seconds; `noise` adds the bare burst."""
        start = int(at * RATE)
        excite = np.zeros(len(self.x) - start)
        burst = self.impulse(length, tone)
        excite[: len(burst)] = burst[: len(excite)]
        out = np.zeros_like(excite)
        for freq, decay, amp in modes:
            out += amp * resonator(excite, freq, decay)
        if noise:
            bare = filt(excite, *noise_band) if noise_band else excite
            out += noise * bare / (np.max(np.abs(bare)) + 1e-9) * np.max(np.abs(out))
        self.x[start:] += gain * out
        return self


def tuned(modes, pitch):
    return [(f * pitch, d, a) for f, d, a in modes]


# --- Packs. Each voice(pitch, gain, rng) returns samples. ---------------------
# Every key of a pack plays the same sound; only the tiny per-press variation differs.

def mechanical(p, g, rng):
    """Tactile switch: a bright snap at the bump, then a short low bottom-out."""
    h = Hit(0.05, rng)
    h.strike(0, 0.6 * g, tuned([(3000, 0.0025, 1), (4500, 0.002, 0.7), (6300, 0.0012, 0.4)], p),
             noise=0.5, noise_band=("high", 2500))
    h.strike(0.006, 1.0 * g, tuned([(190, 0.011, 1), (440, 0.007, 0.6), (1150, 0.004, 0.35)], p), length=0.0015, tone=2000)
    return h.x


def typewriter(p, g, rng):
    """A short, dry, certain click: one bright strike, no tail."""
    h = Hit(0.025, rng)
    h.strike(0, g, tuned([(2500, 0.0022, 0.8), (3900, 0.0016, 1), (5600, 0.0011, 0.8), (7700, 0.0007, 0.5)], p),
             length=0.0003, noise=0.7, noise_band=("high", 3000))
    # Just enough body under the click that it is not a bare tick.
    h.strike(0, 0.35 * g, tuned([(950, 0.0025, 1), (1600, 0.0015, 0.5)], p), length=0.0005)
    return h.x


def wooden(p, g, rng):
    """A dull wooden knock: low, short, no ring."""
    h = Hit(0.05, rng)
    h.strike(0, g, tuned([(480, 0.010, 1), (1120, 0.005, 0.45), (1950, 0.003, 0.25)], p), length=0.0012, tone=3500,
             noise=0.25, noise_band=("band", 2200, 0.8))
    h.strike(0, 0.5 * g, tuned([(150, 0.008, 1)], p), length=0.002, tone=800)
    return h.x


def bubble(p, g, rng):
    """A small round pop: a quick upward blip, soft-edged."""
    f0, f1, glide, decay = 420, 820, 0.010, 0.007
    h = Hit(0.05, rng)
    t = np.arange(len(h.x)) / RATE
    freq = f0 * p * (f1 / f0) ** np.clip(t / glide, 0, 1)
    env = (1 - np.exp(-t / 0.0012)) * np.exp(-t / decay)
    tone = np.sin(2 * np.pi * np.cumsum(freq) / RATE) * env
    h.strike(0, 0.3 * g, [(f0 * p * 2, 0.002, 1)], length=0.0015, tone=3000)
    return g * tone + h.x


def soft(p, g, rng):
    """A muted pad: a felt-covered thump, almost no click."""
    h = Hit(0.045, rng)
    h.strike(0, g, tuned([(220, 0.009, 1), (520, 0.004, 0.5), (1100, 0.002, 0.2)], p), length=0.003, tone=900,
             noise=0.3, noise_band=("low", 1200))
    return h.x


PACKS = {"mechanical": mechanical, "typewriter": typewriter, "wooden": wooden, "bubble": bubble, "soft": soft}


def speaker_rms(x):
    """Loudness as a phone speaker plays it: RMS above ~350 Hz over the loudest 30 ms."""
    window = int(0.03 * RATE)
    # A click shorter than the window counts as its energy spread over 30 ms, as the ear hears it.
    padded = np.concatenate([x, np.zeros(max(0, window - len(x)))])
    band = filt(filt(padded, "high", 350), "high", 350)
    power = np.convolve(band ** 2, np.ones(window) / window, mode="valid")
    return float(np.sqrt(np.max(power)))


def render(pack, pitch, gain, seed):
    rng = np.random.default_rng(seed)
    x = PACKS[pack](pitch, gain, rng)
    x = filt(x, "high", 70)  # nothing a phone speaker cannot play
    x *= TARGET_RMS * gain / (speaker_rms(x) + 1e-9)
    # Soft-limit the first spike of a strike instead of turning the whole sound down.
    x = PEAK_CAP * np.tanh(x / PEAK_CAP)
    loud = np.nonzero(np.abs(x) > 10 ** (-60 / 20))[0]
    x = x[: loud[-1] + 1] if len(loud) else x
    fade = min(len(x), int(0.002 * RATE))
    x[-fade:] *= np.linspace(1, 0, fade)
    return x


def write(path, x):
    pcm = np.round(np.clip(x, -1, 1) * 32767).astype("<i2")
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(pcm.tobytes())


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("KeySound-*.wav"):
        old.unlink()
    seed = 7
    for pack in PACKS:
        total = 0
        for index, (pitch, gain) in enumerate(VARIANTS, start=1):
            x = render(pack, pitch, gain, seed)
            seed += 1
            path = OUT / f"KeySound-{pack}-{index}.wav"
            write(path, x)
            total += path.stat().st_size
            if REPORT:
                print(f"  {pack:10} {index}  {len(x) / RATE * 1000:4.0f} ms  peak {np.max(np.abs(x)):.2f}  "
                      f"speaker rms {speaker_rms(x):.3f}")
        print(f"{pack}: {total / 1024:.1f} KB")


if __name__ == "__main__":
    main()
