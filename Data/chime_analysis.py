#!/usr/bin/env python3
"""Measure the envelope and pitch peaks of the Mac startup chime from a 16-bit PCM WAV."""

import argparse
from array import array
import cmath
import math
import sys
import wave


NOTE_NAMES = "C C# D D# E F F# G G# A A# B".split()
WINDOWS = [(0.025, 0.3), (0.15, 0.75), (0.75, 1.35), (1.35, 2.1)]


def fft(samples, size):
    """Zero-pad the samples and apply a radix-2 FFT."""
    values = [complex(value) for value in samples] + [0j] * (size - len(samples))
    j = 0
    for i in range(1, size):
        bit = size >> 1
        while j & bit:
            j ^= bit
            bit >>= 1
        j ^= bit
        if i < j:
            values[i], values[j] = values[j], values[i]

    width = 2
    while width <= size:
        twiddle = [cmath.exp(-2j * math.pi * k / width) for k in range(width // 2)]
        for base in range(0, size, width):
            for k, factor in enumerate(twiddle):
                left = base + k
                right = left + width // 2
                a = values[left]
                b = values[right] * factor
                values[left] = a + b
                values[right] = a - b
        width *= 2
    return values


def note_label(hz):
    pitch = 69 + 12 * math.log2(hz / 440)
    note = round(pitch)
    cents = (pitch - note) * 100
    return f"{NOTE_NAMES[note % 12]}{note // 12 - 1}{cents:+.0f}c"


def spectral_peaks(samples, rate):
    if len(samples) < 3:
        return []

    windowed = [
        sample * (0.5 - 0.5 * math.cos(2 * math.pi * i / (len(samples) - 1)))
        for i, sample in enumerate(samples)
    ]
    size = 1 << max(16, (len(samples) - 1).bit_length())
    magnitudes = [abs(value) for value in fft(windowed, size)[:size // 2]]
    first = max(1, round(30 * size / rate))
    last = min(len(magnitudes) - 1, round(2600 * size / rate))
    peaks = [
        i for i in range(first, last)
        if magnitudes[i - 1] < magnitudes[i] > magnitudes[i + 1]
    ]
    peaks = sorted(peaks, key=magnitudes.__getitem__, reverse=True)[:18]
    if not peaks:
        return []

    strongest = magnitudes[peaks[0]]
    results = []
    for i in sorted(peaks):
        # Interpolate the peak between FFT bins in log magnitude.
        left, center, right = [
            math.log(max(magnitudes[k], 1e-20)) for k in (i - 1, i, i + 1)
        ]
        offset = (left - right) / (2 * (left - 2 * center + right))
        hz = (i + offset) * rate / size
        db = 20 * math.log10(magnitudes[i] / strongest)
        results.append(f"{hz:7.1f} {note_label(hz):>9s} {db:5.1f} dB")
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wav", help="path to a 16-bit PCM WAV")
    args = parser.parse_args()

    try:
        with wave.open(args.wav) as source:
            if source.getsampwidth() != 2:
                parser.error("input must be a 16-bit PCM WAV")
            rate = source.getframerate()
            channel_count = source.getnchannels()
            raw = array("h", source.readframes(source.getnframes()))
    except (OSError, EOFError, wave.Error) as error:
        parser.error(str(error))

    if sys.byteorder == "big":
        raw.byteswap()
    channels = [raw[i::channel_count] for i in range(channel_count)]
    block_size = max(1, rate // 10)
    print("RMS per 100 ms")
    for i, channel in enumerate(channels, 1):
        rms = []
        for start in range(0, len(channel), block_size):
            block = channel[start:start + block_size]
            rms.append(round(math.sqrt(sum(v * v for v in block) / len(block)) / 32768, 3))
        print(f"Channel {i}: {rms}")

    for start, end in WINDOWS:
        print(f"Peaks from {start:g} to {end:g} s")
        first, last = round(rate * start), round(rate * end)
        for i, channel in enumerate(channels, 1):
            peaks = spectral_peaks(channel[first:last], rate)
            print(f"Channel {i}: " + (" | ".join(peaks) or "No peaks"))


if __name__ == "__main__":
    main()
