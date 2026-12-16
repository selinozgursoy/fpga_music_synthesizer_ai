"""Music representation shared by the song compiler, the corpus generator,
the trainer and the bit-exact reference model.

Notes
    6-bit note numbers 1..63, note n = MIDI n + 23, so 37 = C4 (middle C)
    and 63 = D6. 0 is never a real note.

Time
    1 tick = one 16th note at the song's tempo.

Events
    A song is a list of note events (note, wait_code, dur_code):
      wait = ticks from the previous note's onset to this one (0 = same
             instant, i.e. part of a chord)
      dur  = how many ticks the note sounds
    Both are stored as small codes into the tables below. This is exactly
    what the song ROM stores, what the sequencer plays, and what the
    language model reads and writes.
"""
import re

MIDI_OFFSET = 23
NOTE_MIN, NOTE_MAX = 1, 63
SEED_NOTE = 37                      # C4, first note if the AI starts cold

WAIT_TICKS = [0, 1, 2, 3, 4, 5, 6, 8, 10, 12, 14, 16]   # 12 wait codes
DUR_TICKS = [1, 2, 3, 4, 6, 8, 12, 16]                   # 8 duration codes
N_WAIT = len(WAIT_TICKS)
N_DUR = len(DUR_TICKS)

SAMPLE_RATE = 48000
NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
FLATS = {"DB": "C#", "EB": "D#", "GB": "F#", "AB": "G#", "BB": "A#"}


def name_to_note(s):
    m = re.fullmatch(r"([A-Ga-g][#bB]?)(-?\d)", s)
    if not m:
        raise ValueError(f"bad note name {s!r}")
    pc = m.group(1).upper()
    pc = FLATS.get(pc, pc)
    midi = NAMES.index(pc) + 12 * (int(m.group(2)) + 1)
    n = midi - MIDI_OFFSET
    if not NOTE_MIN <= n <= NOTE_MAX:
        raise ValueError(f"note {s} out of range")
    return n


def note_to_name(n):
    """3-character display name, e.g. 'C4 ', 'C#4'."""
    midi = n + MIDI_OFFSET
    s = NAMES[midi % 12] + str(midi // 12 - 1)
    return s.ljust(3)


def samples_per_tick(bpm):
    return round(SAMPLE_RATE * 60 / (bpm * 4))


# ---------------------------------------------------------------- tracks
def parse_track(text):
    """'E4/4 [C3 G3]/8 r/4 | ...' -> [(onset, note, dur_ticks)]."""
    out, t = [], 0
    for tok in re.findall(r"\[[^\]]*\]/\d+|[^\s|]+", text):
        m = re.fullmatch(r"(\[[^\]]+\]|[A-Ga-gr][#b]?-?\d?)/(\d+)", tok)
        if not m:
            raise ValueError(f"bad token {tok!r}")
        what, dur = m.group(1), int(m.group(2))
        if what != "r":
            names = what.strip("[]").split() if what.startswith("[") else [what]
            for nm in names:
                out.append((t, name_to_note(nm), dur))
        t += dur
    return out, t


def merge(tracks):
    """Merge tracks of (onset, note, dur) into coded events.
    Raises ValueError if a gap or a duration is not representable."""
    notes = sorted(n for tr in tracks for n in tr)     # by onset, then pitch
    events, prev = [], 0
    for onset, note, dur in notes:
        gap = onset - prev
        if gap not in WAIT_TICKS:
            raise ValueError(f"gap {gap} at tick {onset} not representable")
        if dur not in DUR_TICKS:
            raise ValueError(f"duration {dur} at tick {onset} not representable")
        events.append((note, WAIT_TICKS.index(gap), DUR_TICKS.index(dur)))
        prev = onset
    return events


def max_polyphony(tracks):
    edges = []
    for tr in tracks:
        for onset, _, dur in tr:
            edges += [(onset, 1), (onset + dur, -1)]
    cur = best = 0
    for _, d in sorted(edges, key=lambda e: (e[0], e[1])):
        cur += d
        best = max(best, cur)
    return best


def parse_song(path):
    meta, tracks = {}, {}
    for line in open(path):
        line = re.sub(r"(^|\s)#.*$", "", line).strip()   # comments; keep sharps
        if not line:
            continue
        key, val = [s.strip() for s in line.split(":", 1)]
        if key in ("title", "bpm", "key"):
            meta[key] = val
        else:
            tracks[key] = tracks.get(key, "") + " " + val
    parsed = [parse_track(t)[0] for t in tracks.values()]
    if max_polyphony(parsed) > 3:
        raise ValueError(f"{path}: more than 3 notes at once")
    return {
        "title": meta["title"].upper(),
        "bpm": int(meta["bpm"]),
        "key": meta.get("key", ""),
        "events": merge(parsed),
    }


def encode_entry(note, w, d):
    """16-bit song ROM word: [15:10] note, [9:6] wait code, [5:2] dur code."""
    return (note << 10) | (w << 6) | (d << 2)
