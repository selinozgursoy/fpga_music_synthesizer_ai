"""Train, evaluate, quantize and export the note language model.

    python ml/train.py

Writes mem/lm_*.mem, sim/vectors/*.txt (through vectors.py) and
ml/results.md. Deterministic: two runs give identical files.
"""
import glob
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

from music import parse_song, NAMES, MIDI_OFFSET
from corpus import make_corpus
import lm as L

ROOT = Path(__file__).resolve().parent.parent
SONG_WEIGHT = 10
EPOCHS = 12
SEED = 0


# ------------------------------------------------------------------ data
def to_samples(seqs):
    X, Y = [], []
    for ev in seqs:
        toks, last = [(L.IV_OTHER, L.W_NONE, L.D_NONE)] * L.N_POS, 0
        for note, w, d in ev:
            if last:
                X.append(toks)
                Y.append((L.interval_class(note, last), w, d))
            iv = L.IV_OTHER if last == 0 else L.interval_class(note, last)
            toks = [(iv, w, d)] + toks[:-1]
            last = note
    return np.array(X, np.int64).reshape(-1, L.N_POS, 3), np.array(Y, np.int64).reshape(-1, 3)


def load_songs():
    return [parse_song(f) for f in sorted(glob.glob(str(ROOT / "songs" / "*.txt")))]


# ----------------------------------------------------------------- model
class NoteLM(nn.Module):
    def __init__(self):
        super().__init__()
        self.e_iv = nn.Parameter(torch.randn(L.N_POS, L.K_IV, L.H) * 0.1)
        self.e_w = nn.Parameter(torch.randn(L.N_POS, L.W_NONE + 1, L.H) * 0.1)
        self.e_d = nn.Parameter(torch.randn(L.N_POS, L.D_NONE + 1, L.H) * 0.1)
        self.b1 = nn.Parameter(torch.zeros(L.H))
        self.fc = nn.Linear(L.H, L.K)

    def forward(self, x):
        p = torch.arange(L.N_POS)
        h = (self.e_iv[p, x[..., 0]] + self.e_w[p, x[..., 1]] + self.e_d[p, x[..., 2]]).sum(1)
        return self.fc(torch.relu(h + self.b1))


def train(X, Y, wts):
    torch.set_num_threads(1)
    torch.use_deterministic_algorithms(True)
    torch.manual_seed(SEED)
    m = NoteLM()
    opt = torch.optim.Adam(m.parameters(), lr=3e-3, weight_decay=1e-5)
    Xt, Yt, Wt = torch.tensor(X), torch.tensor(Y), torch.tensor(wts, dtype=torch.float32)
    ce = nn.CrossEntropyLoss(reduction="none")
    g = torch.Generator().manual_seed(SEED)
    for _ in range(EPOCHS):
        perm = torch.randperm(len(X), generator=g)
        for i in range(0, len(X), 256):
            idx = perm[i:i + 256]
            z = m(Xt[idx])
            y = Yt[idx]
            loss = (ce(z[:, :L.OFF_W], y[:, 0])
                    + 0.5 * ce(z[:, L.OFF_W:L.OFF_D], y[:, 1])
                    + 0.5 * ce(z[:, L.OFF_D:], y[:, 2]))
            loss = (loss * Wt[idx]).sum() / Wt[idx].sum()
            opt.zero_grad()
            loss.backward()
            opt.step()
    return m


# -------------------------------------------------------------- quantize
def int_hidden(q, X):
    p = np.arange(L.N_POS)
    acc1 = q["b1"] + (q["e_iv"][p, X[..., 0]] + q["e_w"][p, X[..., 1]] + q["e_d"][p, X[..., 2]]).sum(1)
    return acc1


def int_argmax_iv(q, X):
    h = np.minimum(np.maximum(int_hidden(q, X), 0) >> q["sh1"], 127)
    z = h @ q["w2"].T + q["b2"]
    return z[:, :L.IV_OTHER].argmax(1)


def quantize(m, X, Y):
    t = lambda p: p.detach().numpy().astype(np.float64)
    E = [t(m.e_iv), t(m.e_w), t(m.e_d)]
    b1, W2, b2 = t(m.b1), t(m.fc.weight), t(m.fc.bias)
    sE = max(np.abs(e).max() for e in E) / 127
    eq = [np.clip(np.round(e / sE), -127, 127).astype(np.int64) for e in E]
    b1q = np.clip(np.round(b1 / sE), -32768, 32767).astype(np.int64)
    base_q = {"e_iv": eq[0], "e_w": eq[1], "e_d": eq[2], "b1": b1q}
    acc = int_hidden(base_q, X)
    pos = acc[acc > 0]
    base = int(np.ceil(np.log2(max(np.percentile(pos, 99.9), 127) / 127))) if pos.size else 0
    sW = np.abs(W2).max() / 127
    w2q = np.clip(np.round(W2 / sW), -127, 127).astype(np.int64)
    lim = (1 << (L.B2_BITS - 1)) - 1
    best = None
    for sh1 in range(max(0, base - 1), base + 2):
        unit = sW * sE * 2 ** sh1                    # one logit LSB, in float logits
        q = dict(base_q, w2=w2q, sh1=sh1,
                 b2=np.clip(np.round(b2 / unit), -lim, lim).astype(np.int64),
                 tmul=[min(65535, round(T / unit)) for T in L.TEMPS])
        a = (int_argmax_iv(q, X) == np.minimum(Y[:, 0], 24)).mean()
        if best is None or a > best[0]:
            best = (a, q, unit)
    return best[1], best[2]


# ------------------------------------------------------------ evaluation
def eval_song(q, ev):
    """Greedy prediction, graded like the hardware: note / wait / dur hits."""
    lm = L.RefLM(q)
    hn = hw = hd = n = 0
    for note, w, d in ev:
        if lm.pred_valid:
            n += 1
            hn += note == lm.pred[0]
            hw += w == lm.pred[1]
            hd += d == lm.pred[2]
        lm.event(note, w, d)
    return np.array([hn, hw, hd, n])


def baselines(ev, common_iv):
    r = np.zeros(4, int)                       # most-common, repeat-interval
    for i in range(1, len(ev)):
        r[3] += 1
        r[0] += ev[i][0] == ev[i - 1][0] + common_iv - 12
        if i >= 2:
            r[1] += ev[i][0] == 2 * ev[i - 1][0] - ev[i - 2][0]
    return r


def key_pcs(key):
    tonic, mode = key.split()
    steps = L_MAJOR if mode == "major" else L_MINOR
    t = NAMES.index(tonic)
    return {(t + s) % 12 for s in steps}


L_MAJOR, L_MINOR = [0, 2, 4, 5, 7, 9, 11], [0, 2, 3, 5, 7, 8, 10]


def jam_stats(q, song, temp, n=64, seed=1234):
    lm = L.RefLM(q)
    for e in song["events"]:
        lm.event(*e)
    lm.reseed(seed)
    out = L.jam(lm, n, temp)
    pcs = key_pcs(song["key"])
    notes = [e[0] for e in out]
    in_key = np.mean([(x + MIDI_OFFSET) % 12 in pcs for x in notes])
    grams = [tuple(notes[i:i + 8]) for i in range(len(notes) - 7)]
    repeats = np.mean([g in grams[:i] for i, g in enumerate(grams)]) if grams else 0
    return in_key, len(set(notes)), repeats


def pct(a, b):
    return f"{100 * a / b:5.1f}%" if b else "  n/a"


def main():
    songs = load_songs()
    synth = make_corpus()
    Xs, Ys = to_samples(synth)
    print(f"synthetic corpus: {len(synth)} pieces, {len(Xs)} samples")

    def dataset(ids):
        Xr, Yr = to_samples([songs[i]["events"] for i in ids])
        return (np.concatenate([Xs, Xr]), np.concatenate([Ys, Yr]),
                np.concatenate([np.ones(len(Xs)), np.full(len(Xr), SONG_WEIGHT)]))

    rows, tot, tot_b = [], np.zeros(4, int), np.zeros(4, int)
    for held in range(len(songs)):
        X, Y, w = dataset([i for i in range(len(songs)) if i != held])
        m = train(X, Y, w)
        q, _ = quantize(m, X, Y)
        r = eval_song(q, songs[held]["events"])
        common = int(np.bincount(Y[:, 0], minlength=L.K_IV)[:L.IV_OTHER].argmax())
        b = baselines(songs[held]["events"], common)
        tot += r
        tot_b += b
        rows.append(f"| {songs[held]['title'].title()} | {pct(b[0], b[3])} | {pct(b[1], b[3])} "
                    f"| **{pct(r[0], r[3]).strip()}** | {pct(r[1], r[3])} | {pct(r[2], r[3])} |")
        print(rows[-1])
    rows.append(f"| **all** | {pct(tot_b[0], tot_b[3])} | {pct(tot_b[1], tot_b[3])} "
                f"| **{pct(tot[0], tot[3]).strip()}** | {pct(tot[1], tot[3])} | {pct(tot[2], tot[3])} |")

    X, Y, w = dataset(range(len(songs)))
    m = train(X, Y, w)
    q, unit = quantize(m, X, Y)
    L.write_mems(q)
    q = L.read_mems()
    final = [eval_song(q, s["events"]) for s in songs]

    jam_rows = []
    for ti, T in enumerate(L.TEMPS):
        st = np.array([jam_stats(q, s, ti) for s in songs])
        jam_rows.append(f"| {T:.1f} | {100 * st[:, 0].mean():.0f}% | {st[:, 1].mean():.1f} "
                        f"| {100 * st[:, 2].mean():.0f}% |")

    import vectors
    nv = vectors.main(q)

    lines = [
        "# Note language model: results",
        "",
        "Generated by `python ml/train.py` (deterministic).",
        "",
        "## Next-note prediction on a song the model never saw",
        "",
        "Leave-one-song-out: trained on the synthetic corpus + the other 3 songs.",
        "Greedy int8 model, graded like the on-screen hit counter.",
        "",
        "| held-out song | baseline: most common interval | baseline: repeat last interval "
        "| **note** | wait | duration |",
        "|---|---|---|---|---|---|",
        *rows,
        "",
        "## Final model (all songs in training)",
        "",
        "| song | note | wait | duration |",
        "|---|---|---|---|",
        *[f"| {s['title'].title()} | {pct(r[0], r[3])} | {pct(r[1], r[3])} | {pct(r[2], r[3])} |"
          for s, r in zip(songs, final)],
        "",
        "## Jam mode (64 generated notes after each song, averaged over 4 songs)",
        "",
        "| temperature | notes in the song's key | distinct notes | 8-note phrases repeated |",
        "|---|---|---|---|",
        *jam_rows,
        "",
        "## Exported model",
        "",
        f"- embeddings: 8 positions x (26 interval + 13 wait + 9 duration) x 32, int8",
        f"- hidden: 32 units, h = min(relu(acc1) >> {q['sh1']}, 127)",
        f"- output: 46 x 32 int8 weights, int{L.B2_BITS} bias; heads 26 + 12 + 8",
        f"- one logit LSB = {unit:.3g} nats; temperature multipliers {q['tmul']}",
        f"- test vectors: {nv}",
    ]
    (ROOT / "ml" / "results.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
