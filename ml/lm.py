"""Note language model: definitions and the bit-exact integer reference of
rtl/ml/note_lm.v and the jam loop in rtl/music/sequencer.v.

Each note event (note, wait code, dur code) becomes a token triple
    iv = interval to the previous note, -12..+12 -> 0..24, else 25
         (25 also for the first note, which has no previous note)
    w  = wait code (0..11), d = duration code (0..7)
The model reads the last 8 triples and has three output heads: the next
interval (26 classes), the next wait (12) and the next duration (8).

Inference (all integer, weights from mem/lm_*.mem):
    acc1[j] = b1[j] + sum_t E_iv[t][iv_t][j] + E_w[t][w_t][j] + E_d[t][d_t][j]
    h[j]    = min(max(acc1[j], 0) >> sh1, 127)
    z[k]    = b2[k] + sum_j W2[k][j] * h[j]                k = 0..45
    s[k]    = z[k] + ((G[r_k] * tmul) >> 8)                Gumbel-max sampling
              r_k = low 8 bits of the next xorshift32 state, one per k
    each head picks the first k with the largest s[k] among allowed classes:
      interval: k != 25 and the note stays in 1..63
      wait:     no 4th simultaneous note (wait 0 is banned after two 0s)
With tmul = 0 this is plain argmax (the prediction shown while a song plays).
"""
from collections import deque
from pathlib import Path

import numpy as np

from music import N_WAIT, N_DUR, SEED_NOTE

ROOT = Path(__file__).resolve().parent.parent
MEM = ROOT / "mem"

N_POS = 8
H = 32
K_IV, K_W, K_D = 26, N_WAIT, N_DUR          # 26, 12, 8
IV_OTHER = 25
W_NONE, D_NONE = N_WAIT, N_DUR              # padding codes 12, 8
K = K_IV + K_W + K_D                        # 46 output rows
OFF_W, OFF_D = K_IV, K_IV + K_W             # 26, 38
HIT_WINDOW = 100
ACC2_BITS = 26
B2_BITS = 24
SEED_DUR = 3                                # 4 ticks

# ROM geometry (must match the RTL)
EMB_IV_DEPTH = 8 * 32 * 32                  # {t[2:0], iv[4:0], j[4:0]}
EMB_WD_DEPTH = 8 * 16 * 32                  # {t[2:0], w/d[3:0], j[4:0]}
W2_DEPTH = 64 * 32                          # {k[5:0], j[4:0]}

TEMPS = [0.0, 0.6, 0.9, 1.3]                # temperature levels 0..3
TEMP_LABELS = ["0.0", "0.6", "0.9", "1.3"]


def interval_class(note, last):
    d = note - last
    return d + 12 if -12 <= d <= 12 else IV_OTHER


def xorshift32(x):
    x ^= (x << 13) & 0xFFFFFFFF
    x ^= x >> 17
    x ^= (x << 5) & 0xFFFFFFFF
    return x


def seed_state(seed):
    s = (seed ^ 0x2545F491) & 0xFFFFFFFF
    return s if s else 1


def gumbel_table():
    vals = [int(l, 16) for l in (MEM / "gumbel.mem").read_text().split()]
    return [v - 4096 if v & 0x800 else v for v in vals]


# ------------------------------------------------------------------ mem I/O
def _hex(v, bits):
    return format(int(v) & ((1 << bits) - 1), f"0{(bits + 3) // 4}x")


def _sx(s, bits):
    v = int(s, 16)
    return v - (1 << bits) if v >> (bits - 1) else v


def write_mems(q):
    e_iv = np.zeros(EMB_IV_DEPTH, np.int64)
    e_w = np.zeros(EMB_WD_DEPTH, np.int64)
    e_d = np.zeros(EMB_WD_DEPTH, np.int64)
    for t in range(N_POS):
        for i in range(K_IV):
            e_iv[(t << 10) | (i << 5):][:H] = q["e_iv"][t, i]
        for i in range(W_NONE + 1):
            e_w[(t << 9) | (i << 5):][:H] = q["e_w"][t, i]
        for i in range(D_NONE + 1):
            e_d[(t << 9) | (i << 5):][:H] = q["e_d"][t, i]
    w2 = np.zeros(W2_DEPTH, np.int64)
    for k in range(K):
        w2[k << 5:(k << 5) + H] = q["w2"][k]
    b2 = np.zeros(64, np.int64)
    b2[:K] = q["b2"]
    cfg = [q["sh1"]] + list(q["tmul"]) + [0, 0, 0]
    files = {
        "lm_emb_iv.mem": [_hex(v, 8) for v in e_iv],
        "lm_emb_w.mem": [_hex(v, 8) for v in e_w],
        "lm_emb_d.mem": [_hex(v, 8) for v in e_d],
        "lm_b1.mem": [_hex(v, 16) for v in q["b1"]],
        "lm_w2.mem": [_hex(v, 8) for v in w2],
        "lm_b2.mem": [_hex(v, B2_BITS) for v in b2],
        "lm_cfg.mem": [_hex(v, 16) for v in cfg],
    }
    for name, lines in files.items():
        (MEM / name).write_text("\n".join(lines) + "\n")


def read_mems():
    def rd(name, bits):
        return [_sx(s, bits) for s in (MEM / name).read_text().split()]
    e_iv_f, e_w_f, e_d_f = rd("lm_emb_iv.mem", 8), rd("lm_emb_w.mem", 8), rd("lm_emb_d.mem", 8)
    e_iv = np.zeros((N_POS, K_IV, H), np.int64)
    e_w = np.zeros((N_POS, W_NONE + 1, H), np.int64)
    e_d = np.zeros((N_POS, D_NONE + 1, H), np.int64)
    for t in range(N_POS):
        for i in range(K_IV):
            e_iv[t, i] = e_iv_f[(t << 10) | (i << 5):][:H]
        for i in range(W_NONE + 1):
            e_w[t, i] = e_w_f[(t << 9) | (i << 5):][:H]
        for i in range(D_NONE + 1):
            e_d[t, i] = e_d_f[(t << 9) | (i << 5):][:H]
    w2f = rd("lm_w2.mem", 8)
    cfg = [int(s, 16) for s in (MEM / "lm_cfg.mem").read_text().split()]
    return {
        "e_iv": e_iv, "e_w": e_w, "e_d": e_d,
        "b1": np.array(rd("lm_b1.mem", 16), np.int64),
        "w2": np.array([w2f[k << 5:(k << 5) + H] for k in range(K)], np.int64),
        "b2": np.array(rd("lm_b2.mem", B2_BITS)[:K], np.int64),
        "sh1": cfg[0], "tmul": cfg[1:5],
    }


# ------------------------------------------------------------- the model
def logits(q, toks):
    acc1 = q["b1"].copy()
    for t, (iv, w, d) in enumerate(toks):
        acc1 += q["e_iv"][t, iv] + q["e_w"][t, w] + q["e_d"][t, d]
    h = np.minimum(np.maximum(acc1, 0) >> q["sh1"], 127)
    z = q["b2"] + q["w2"] @ h
    assert np.all(np.abs(z) < (1 << (ACC2_BITS - 1))), "logit overflow"
    return z


class RefLM:
    """Event-level model of note_lm.v."""

    def __init__(self, q, gtab=None):
        self.q = q
        self.g = gtab if gtab is not None else gumbel_table()
        self.reset()

    def reset(self):
        self.toks = [(IV_OTHER, W_NONE, D_NONE)] * N_POS    # newest first
        self.last = 0
        self.pred = (0, 0, 0)
        self.pred_valid = False
        self.win = deque([0] * HIT_WINDOW, maxlen=HIT_WINDOW)
        self.hits = 0
        self.rng = seed_state(0)

    def reseed(self, seed):
        self.rng = seed_state(seed)

    def event(self, note, w, d, grade=True, temp=0):
        if grade and self.pred_valid:
            hit = int(note == self.pred[0])
            self.hits += hit - self.win[0]
            self.win.append(hit)
        iv = IV_OTHER if self.last == 0 else interval_class(note, self.last)
        self.toks = [(iv, w, d)] + self.toks[:-1]
        self.last = note
        z = logits(self.q, self.toks)
        tmul = self.q["tmul"][temp]
        s = []
        for k in range(K):
            self.rng = xorshift32(self.rng)
            s.append(int(z[k]) + ((self.g[self.rng & 0xFF] * tmul) >> 8))
        chord_full = self.toks[0][1] == 0 and self.toks[1][1] == 0

        def best(lo, n, ok):
            bk = None
            for k in range(n):
                if ok(k) and (bk is None or s[lo + k] > s[lo + bk]):
                    bk = k
            return bk
        kiv = best(0, K_IV, lambda k: k != IV_OTHER and 13 <= self.last + k <= 75)
        kw = best(OFF_W, K_W, lambda k: not (k == 0 and chord_full))
        kd = best(OFF_D, K_D, lambda k: True)
        self.pred = (self.last + kiv - 12, kw, kd)
        self.pred_valid = True


def jam(lm, n, temp):
    """The sequencer's JAM loop: play the current prediction, feed it back."""
    out = []
    if not lm.pred_valid:
        ev = (SEED_NOTE, 0, SEED_DUR)
        out.append(ev)
        lm.event(*ev, grade=False, temp=temp)
    while len(out) < n:
        ev = lm.pred
        out.append(ev)
        lm.event(*ev, grade=False, temp=temp)
    return out
