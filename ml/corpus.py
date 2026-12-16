"""Synthetic training music, generated as tracks and merged with the same
code that compiles the real songs (music.merge), so every sequence is in the
exact event format the hardware plays.

Each piece: a random key (major or minor), a chord progression, a melody
with bar-level rhythm patterns that lands on chord tones on strong beats,
and one of several accompaniment styles (sustained two-note chords, a bass
line, a broken-chord eighth-note pattern, block triads, or none).
"""
import random

from music import merge, max_polyphony

MAJOR = [0, 2, 4, 5, 7, 9, 11]
MINOR = [0, 2, 3, 5, 7, 8, 10]
PROGRESSIONS = [
    [0, 4, 5, 3], [0, 3, 4, 0], [5, 3, 0, 4], [1, 4, 0, 0], [0, 5, 3, 4],
    [0, 4, 5, 2, 3, 0, 3, 4], [0, 3, 0, 4], [0, 0, 3, 4], [0, 5, 1, 4],
]
RHYTHMS = [
    [4, 4, 4, 4], [4, 4, 8], [8, 8], [2, 2, 4, 4, 4], [6, 2, 4, 4],
    [4, 2, 2, 4, 4], [16], [4, 4, 2, 2, 4], [8, 4, 4], [2, 2, 2, 2, 4, 4],
    [12, 4], [6, 2, 8], [4, 4, 4, 2, 2], [2, 2, 4, 8],
]


def deg_note(tonic, scale, deg):
    o, i = divmod(deg, 7)
    return tonic + 12 * o + scale[i]


def chord_degs(root):
    return [root, root + 2, root + 4]


def melody_track(rng, tonic, scale, prog, bars):
    out, t, deg = [], 0, rng.randint(0, 4)
    for b in range(bars):
        chord = chord_degs(prog[b % len(prog)])
        for i, dur in enumerate(rng.choice(RHYTHMS)):
            if i == 0 or (dur >= 8 and rng.random() < 0.7):
                # strong beat: nearest chord tone
                cands = [c + 7 * o for c in chord for o in (-1, 0, 1)]
                deg = min(cands, key=lambda c: (abs(c - deg), rng.random()))
            else:
                r = rng.random()
                if r < 0.55:
                    deg += rng.choice([-1, 1])
                elif r < 0.72:
                    deg += rng.choice([-2, 2])
                elif r < 0.84:
                    pass
                else:
                    deg += rng.choice([-4, -3, 3, 4])
            deg = max(-2, min(9, deg))
            out.append((t, deg_note(tonic, scale, deg), dur))
            t += dur
    return out


def accomp_track(rng, tonic, scale, prog, bars, style):
    out, t = [], 0
    base = tonic - 12
    half = rng.random() < 0.4
    for b in range(bars):
        root = prog[b % len(prog)]
        spans = [(0, 8), (8, 8)] if half else [(0, 16)]
        for off, dur in spans:
            r = deg_note(base, scale, root)
            if r > base + 7:
                r -= 12
            third, fifth = deg_note(base, scale, root + 2), deg_note(base, scale, root + 4)
            if third < r:
                third += 12
            while fifth < r:
                fifth += 12
            if style == "dyad":
                out += [(t + off, r, dur), (t + off, rng.choice([third, fifth]), dur)]
            elif style == "bass":
                out.append((t + off, r - 12 if r - 12 >= 1 else r, dur))
            elif style == "broken":
                pat = [r, fifth, third, fifth]
                for i in range(dur // 2):
                    out.append((t + off + 2 * i, pat[i % 4], 2))
            elif style == "block":
                out += [(t + off, r, dur), (t + off, third, dur), (t + off, fifth, dur)]
        t += 16
    return out


def make_piece(rng):
    tonic = 37 + rng.randint(-5, 6)                 # around C4
    scale = MAJOR if rng.random() < 0.65 else MINOR
    prog = rng.choice(PROGRESSIONS)
    bars = rng.randint(6, 16)
    style = rng.choice(["dyad", "dyad", "bass", "broken", "block", "none"])
    tracks = []
    if style != "block" or rng.random() < 0.3:
        tracks.append(melody_track(rng, tonic, scale, prog, bars))
    if style != "none":
        tracks.append(accomp_track(rng, tonic, scale, prog, bars, style))
    if not tracks or max_polyphony(tracks) > 3:
        return None
    if any(not 1 <= n <= 63 for tr in tracks for _, n, _ in tr):
        return None
    try:
        return merge(tracks)
    except ValueError:
        return None


def make_corpus(n=3000, seed=1):
    rng = random.Random(seed)
    out = []
    while len(out) < n:
        p = make_piece(rng)
        if p:
            out.append(p)
    return out
