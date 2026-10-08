"""Original Bus Connect promotional music, deterministic procedural synthesis.

No sampled music, reference audio, voices, or external assets are used.
Requires numpy and ffmpeg. Outputs music-original.wav, 30 s, stereo, 48 kHz.
Tempo: 120 BPM. Key: D major. Final resolution starts at 27 s.
"""

from pathlib import Path
import json
import math
import re
import subprocess
import tempfile
import wave

import numpy as np

SR = 48_000
DURATION = 30.0
N = int(SR * DURATION)
RNG = np.random.default_rng(82026)
OUT = Path(__file__).resolve().parent / "music-original.wav"
mix = np.zeros((N, 2), dtype=np.float64)
space = np.zeros_like(mix)


def hz(midi):
    return 440 * 2 ** ((midi - 69) / 12)


def add(signal, start, gain=1.0, pan=0.0, send=0.0):
    idx = round(start * SR)
    if idx >= N:
        return
    signal = signal[: N - idx]
    angle = (pan + 1) * math.pi / 4
    stereo = np.column_stack((signal * math.cos(angle), signal * math.sin(angle)))
    mix[idx : idx + len(signal)] += stereo * gain
    space[idx : idx + len(signal)] += stereo * gain * send


def timeline(duration):
    return np.arange(round(duration * SR)) / SR


def pad(notes, start, duration, gain=0.10, ending=False):
    t = timeline(duration)
    # Smooth attack and release, gently beating partials, no sawtooth harshness.
    attack = 1 - np.exp(-t / (0.32 if not ending else 0.06))
    release = np.minimum(1, np.maximum(0, duration - t) / 1.2) ** 1.5
    env = attack * release * (0.93 + 0.07 * np.sin(2 * np.pi * 0.24 * t))
    for i, note in enumerate(notes):
        f = hz(note)
        sig = (np.sin(2 * np.pi * f * t + i * 0.7)
               + 0.29 * np.sin(2 * np.pi * f * 2.0012 * t + 1.3)
               + 0.08 * np.sin(2 * np.pi * f * 3 * t))
        sig += 0.24 * np.sin(2 * np.pi * f * 1.0021 * t + 0.8)
        add(sig * env, start, gain / len(notes), (i / (len(notes)-1) - 0.5) * 1.4, 0.42)


def pluck(note, start, velocity=1.0, pan=0.0):
    t = timeline(1.35)
    f = hz(note)
    env = (1 - np.exp(-t / 0.005)) * np.exp(-t / 0.28)
    sig = np.sin(2 * np.pi * f * t)
    sig += 0.22 * np.sin(2 * np.pi * f * 2 * t) * np.exp(-t / 0.12)
    sig += 0.07 * np.sin(2 * np.pi * f * 3 * t) * np.exp(-t / 0.08)
    add(sig * env, start, 0.115 * velocity, pan, 0.55)


def bass(note, start, duration=0.44, velocity=1.0):
    t = timeline(duration)
    env = (1 - np.exp(-t / 0.012)) * np.exp(-t / 0.4)
    env *= np.minimum(1, np.maximum(0, duration - t) / 0.09)
    f = hz(note)
    sig = np.sin(2 * np.pi * f * t) + 0.13 * np.sin(2 * np.pi * f * 2 * t)
    add(sig * env, start, 0.19 * velocity)


def kick(start, velocity=1.0):
    t = timeline(0.45)
    phase = 2 * np.pi * (46 * t + 57 * 0.031 * (1 - np.exp(-t / 0.031)))
    sig = np.sin(phase) * np.exp(-t / 0.105)
    sig *= 1 - np.exp(-t / 0.001)
    add(sig, start, 0.35 * velocity)


def clap(start, velocity=1.0):
    t = timeline(0.21)
    noise = RNG.standard_normal(len(t))
    # Subtractive filtering removes rumble and excessive high-frequency energy.
    smooth = np.convolve(noise, np.ones(6) / 6, mode="same")
    smooth -= np.convolve(smooth, np.ones(100) / 100, mode="same")
    env = np.exp(-t / 0.030)
    env += np.where(t >= 0.012, np.exp(-np.maximum(t-0.012, 0) / 0.028), 0)
    env += np.where(t >= 0.024, 0.8*np.exp(-np.maximum(t-0.024, 0) / 0.042), 0)
    env *= 1 - np.exp(-t / 0.0007)
    add(smooth * env, start, 0.15 * velocity, 0.08, 0.18)


def hat(start, velocity=1.0, pan=0.0):
    t = timeline(0.09)
    noise = RNG.standard_normal(len(t))
    noise -= np.convolve(noise, np.ones(10) / 10, mode="same")
    noise = np.convolve(noise, np.ones(3) / 3, mode="same")
    env = (1 - np.exp(-t / 0.0008)) * np.exp(-t / 0.020)
    add(noise * env, start, 0.038 * velocity, pan, 0.1)


def transition(hit, intensity=1.0):
    # Short reverse air before selected visual cuts, followed by a soft chime.
    duration = min(0.55, hit)
    if duration:
        t = timeline(duration)
        noise = RNG.standard_normal(len(t))
        noise = np.convolve(noise, np.hanning(71) / np.hanning(71).sum(), mode="same")
        env = (t / duration) ** 2 * np.minimum(1, (duration-t) / 0.025)
        add(noise * env, hit - duration, 0.12 * intensity, -0.2, 0.15)
    if hit < 27:
        pluck(86 if hit in (3, 12.5, 20) else 81, hit, 0.32 * intensity, 0.3)


# Dmaj9, Bm7, Gmaj9, Aadd9. Bass is intentionally gentle under the midrange.
chords = [
    ([62, 66, 69, 73, 76], 38, [74, 78, 81, 85, 81, 78, 76, 81]),
    ([59, 62, 66, 69, 73], 35, [74, 78, 81, 78, 73, 78, 81, 85]),
    ([55, 59, 62, 66, 69], 43, [74, 78, 81, 78, 74, 71, 74, 78]),
    ([57, 61, 64, 69, 71], 33, [73, 76, 81, 83, 81, 76, 73, 76]),
]

for section, start in enumerate(range(0, 28, 4)):
    notes, root, motif = chords[section % 4]
    if start >= 27:
        break
    duration = min(5.2, 28.0-start)
    pad(notes, start, duration, 0.16 if start >= 4 else 0.13)
    for eighth, note in enumerate(motif):
        at = start + eighth * 0.5 + (0.25 if eighth % 2 else 0)
        if at < 26.8 and (start >= 4 or eighth % 2 == 0):
            pluck(note, at, 0.60 if start >= 4 else 0.47, (-0.4, 0.25, 0.1, -0.2)[eighth % 4])
    for beat in range(8):
        at = start + beat * 0.5
        if at < 26.7:
            bass(root if beat % 4 != 3 else root+12, at, velocity=0.75 if start else 0.5)

for tick in range(108):
    at = tick * 0.25
    if at >= 27:
        break
    if tick % 2 == 0:
        kick(at, 0.57 if at < 3 else 0.9)
    if tick % 8 in (2, 6) and at >= 3:
        clap(at, 0.74)
    if at >= 3:
        hat(at, 0.68 if tick % 2 == 0 else 0.38, -0.35 if tick % 2 == 0 else 0.35)

for cut in (3, 5, 10.5, 12.5, 18, 20, 25, 27):
    transition(cut, 0.75 if cut in (5, 10.5, 18, 25) else 1.0)

# Final branding card: leave space and let D major resolve cleanly.
pad([50, 62, 66, 69, 73, 76], 27, 3.0, 0.26, ending=True)
pluck(86, 27, 0.78, 0.25)
pluck(81, 27.075, 0.42, -0.2)
bass(38, 27, duration=1.5, velocity=0.9)
kick(27, 0.53)

# Stereo tempo delay and a light diffuse tail from the instrument sends.
for seconds, amount, swap in [(0.375, 0.31, True), (0.75, 0.17, False),
                             (1.125, 0.085, True), (0.071, 0.09, True),
                             (0.117, 0.075, False), (0.183, 0.055, True)]:
    delay = round(seconds * SR)
    wet = space[:-delay, ::-1] if swap else space[:-delay]
    mix[delay:] += wet * amount

# Gentle mastering and fades, with lots of headroom before loudness matching.
mix -= mix.mean(axis=0)
mix = np.tanh(mix * 1.12) / 1.12
mix[:int(.055*SR)] *= np.linspace(0, 1, int(.055*SR))[:, None]
fade = int(1.7 * SR)
mix[-fade:] *= (np.linspace(1, 0, fade) ** 1.8)[:, None]
mix *= 0.72 / max(np.abs(mix).max(), 1e-8)

with tempfile.TemporaryDirectory(prefix="busconnect-music-") as tmp:
    raw = Path(tmp) / "mix.wav"
    with wave.open(str(raw), "wb") as wav:
        wav.setnchannels(2)
        wav.setsampwidth(2)
        wav.setframerate(SR)
        wav.writeframes((np.clip(mix, -1, 1) * 32767).astype("<i2").tobytes())

    analysis = subprocess.run([
        "ffmpeg", "-hide_banner", "-i", str(raw), "-af",
        "loudnorm=I=-16:TP=-1.5:LRA=11:print_format=json", "-f", "null", "-"
    ], text=True, capture_output=True, check=True).stderr
    stats = json.loads(re.search(r'\{\s*"input_i".*?\}', analysis, re.S).group())
    mastering = (
        "loudnorm=I=-16:TP=-1.5:LRA=11:linear=true:"
        f"measured_I={stats['input_i']}:measured_TP={stats['input_tp']}:"
        f"measured_LRA={stats['input_lra']}:measured_thresh={stats['input_thresh']}:"
        f"offset={stats['target_offset']}"
    )
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(raw),
        "-af", mastering, "-ar", str(SR), "-c:a", "pcm_s16le", str(OUT)
    ], check=True)

with wave.open(str(OUT), "rb") as wav:
    data = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2") / 32768
    peak = float(np.abs(data).max())
    print(f"Output: {OUT}")
    print(f"Duration: {wav.getnframes()/wav.getframerate():.3f} s")
    print(f"Format: {wav.getframerate()} Hz, {wav.getnchannels()} channels, 16-bit PCM")
    print(f"Sample peak: {20*math.log10(peak):.2f} dBFS; clipped samples: {(np.abs(data)>=1).sum()}")
