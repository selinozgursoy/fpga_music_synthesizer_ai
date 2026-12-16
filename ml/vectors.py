"""Test vectors for the RTL, produced by the bit-exact reference (lm.py).

    python ml/vectors.py          (train.py also calls this)

sim/vectors/lm_vectors.txt   for tb_note_lm.v, one command per line (hex):
    cmd note wait dur grade temp seed  exp_valid exp_note exp_wait exp_dur exp_hits
    cmd 0 = send event, wait for idle, check outputs
        1 = send event, don't wait (the next one follows 3 cycles later)
        2 = reset          3 = reseed with `seed` (when idle)
sim/vectors/jam_<name>.txt   for tb_sequencer.v: every note the sequencer
    should play, in order: first line "song temp seed n_song n_jam cold",
    then "note dur_code" per note (song notes, then jam notes).
"""
import random
from pathlib import Path

import lm as L
from music import WAIT_TICKS
from train import load_songs

ROOT = Path(__file__).resolve().parent.parent
VEC = ROOT / "sim" / "vectors"

JAM_CASES = [
    # name, song index (None = cold start), temperature level, seed, jam notes
    ("twinkle_t2", 1, 2, 0xC0FFEE, 48),
    ("ode_t3", 0, 3, 0x1234, 48),
    ("cold_t1", None, 1, 7, 32),
]


def lm_vectors(q, songs, path):
    rng = random.Random(42)
    lm = L.RefLM(q)
    lines = []

    def ev(note, w, d, grade, temp, check):
        lm.event(note, w, d, grade, temp)
        n, pw, pd = lm.pred
        lines.append(f"{0 if check else 1:x} {note:x} {w:x} {d:x} {int(grade):x} {temp:x} 0 "
                     f"{int(lm.pred_valid):x} {n:x} {pw:x} {pd:x} {lm.hits:x}")

    def reset():
        lm.reset()
        lines.append("2 0 0 0 0 0 0 0 0 0 0 0")

    def reseed(seed):
        lm.reseed(seed)
        lines.append(f"3 0 0 0 0 0 {seed:x} 0 0 0 0 0")

    # 1) the real songs, greedy, graded; chords arrive as bursts
    for s in songs:
        reset()
        e = s["events"]
        for i, (n, w, d) in enumerate(e):
            last_of_chord = i + 1 == len(e) or e[i + 1][1] != 0
            ev(n, w, d, True, 0, last_of_chord)

    # 2) a song played twice without reset fills the 100-entry hit window
    for _ in range(2):
        for n, w, d in songs[3]["events"]:
            ev(n, w, d, True, 0, True)

    # 3) random events: all temperatures, reseeds, big leaps, range edges,
    #    grading on and off, bursts of up to 4 unchecked events
    for blk in range(8):
        if blk % 2 == 0:
            reset()
        reseed(rng.getrandbits(32))
        note, run = rng.randint(1, 63), 0
        for i in range(100):
            r = rng.random()
            if r < 0.6:
                note = max(1, min(63, note + rng.randint(-7, 7)))
            elif r < 0.75:
                note = rng.randint(1, 63)
            elif r < 0.85:
                note = rng.choice([1, 2, 62, 63])
            check = rng.random() > 0.3 or run >= 3 or i == 99
            run = 0 if check else run + 1
            ev(note, rng.randrange(L.K_W), rng.randrange(L.K_D),
               rng.random() < 0.7, rng.randrange(4), check)

    # 4) the jam loop itself at every temperature (feeding predictions back)
    for temp in range(4):
        reset()
        reseed(1000 + temp)
        for n, w, d in songs[temp]["events"][:20]:
            ev(n, w, d, True, 0, True)
        for _ in range(40):
            n, w, d = lm.pred
            ev(n, w, d, False, temp, True)

    path.write_text("\n".join(lines) + "\n")
    return sum(1 for l in lines if l[0] in "01"), sum(1 for l in lines if l[0] == "0")


def jam_vectors(q, songs):
    for name, sidx, temp, seed, n in JAM_CASES:
        lm = L.RefLM(q)
        played = []
        if sidx is not None:
            for e in songs[sidx]["events"]:
                lm.event(*e)
                played.append(e)
        lm.reseed(seed)
        jam = L.jam(lm, n, temp)
        lines = [f"{-1 if sidx is None else sidx} {temp} {seed} {len(played)} {len(jam)} {int(sidx is None)}"]
        lines += [f"{nt} {d}" for nt, _, d in played + jam]
        (VEC / f"jam_{name}.txt").write_text("\n".join(lines) + "\n")
        # sanity: total ticks in the jam must be playable
        assert all(0 <= w < len(WAIT_TICKS) for _, w, _ in jam)


def main(q=None):
    q = q or L.read_mems()
    songs = load_songs()
    VEC.mkdir(parents=True, exist_ok=True)
    n_ev, n_chk = lm_vectors(q, songs, VEC / "lm_vectors.txt")
    jam_vectors(q, songs)
    return (f"{n_ev} LM events ({n_chk} checked) in lm_vectors.txt; "
            f"{len(JAM_CASES)} jam cases in jam_*.txt")


if __name__ == "__main__":
    print(main())
