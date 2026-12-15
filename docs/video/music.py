"""python3 music.py out.wav   composes the video's soundtrack from scratch (no samples). Needs numpy."""
import sys, wave, numpy as np
R, T, B = 48000, 46, 0.5                       # sample rate, seconds, seconds per beat (120 bpm)
n = R * T; t = np.arange(n) / R; L = np.zeros(n); Rr = np.zeros(n); rng = np.random.default_rng(7)
hz = lambda m: 440 * 2 ** ((m - 69) / 12)
def add(at, s, pan=0.0):
    i = int(at * R); s = s[:max(0, n - i)]
    L[i:i + len(s)] += s * np.sqrt((1 - pan) / 2); Rr[i:i + len(s)] += s * np.sqrt((1 + pan) / 2)
def tone(m, d, a=.01, r=.2, harmonics=(1, .3, .12)):
    x = np.arange(int(d * R)) / R
    return sum(h * np.sin(2 * np.pi * hz(m) * (k + 1) * x) for k, h in enumerate(harmonics)) * np.minimum(1, x / a) * np.minimum(1, (d - x) / r)
chords = [(57, 60, 64, 71), (53, 57, 60, 67), (48, 55, 64, 67), (55, 59, 62, 69)]          # two seconds each
kick_x = np.arange(int(.28 * R)) / R
kick = np.sin(2 * np.pi * (48 * kick_x + 5.5 * (1 - np.exp(-kick_x * 28)))) * np.exp(-kick_x * 13)
for b in range(T // 2):
    c, at = chords[b % 4], b * 2.0
    for i, m in enumerate(c):
        for det in (-.06, .06): add(at, .035 * tone(m + det, 2.5, .5, .7), (i - 1.5) / 3 + det)
    beat = 8 <= at < 37 or at >= 42
    if at >= 4: add(at, .16 * tone(c[0] - 24, 1.9, .02, .3, (1, .5, .2)))
    if beat:
        for k in range(4): add(at + k * B, .42 * kick)
        for k in range(4):
            x = np.arange(int(.05 * R)) / R; add(at + (k + .5) * B, .05 * np.diff(rng.standard_normal(len(x)), prepend=0) * np.exp(-x * 80), .3)
        if at >= 14:
            for k in range(8): add(at + k * B / 2, .05 * tone(c[(k * 3) % 4] + 12 + 12 * (k % 4 == 3), .3, .004, .25), .5 * (-1) ** k)
def ping(at, m=88, v=.12, pan=0.0):                                                          # sonar ping with echoes
    x = np.arange(int(.9 * R)) / R; s = np.sin(2 * np.pi * hz(m) * x) * np.exp(-x * 7) * np.minimum(1, x / .003)
    for k in range(4): add(at + k * .22, v * .5 ** k * s, pan * (-1) ** k)
for at, m in [(.3, 81), (1.7, 88), (4.7, 81), (5.4, 84), (6.1, 88), (15.3, 84), (17, 88), (21.4, 88), (23, 81), (27.6, 91), (30.5, 88), (32, 91), (39, 88), (41.5, 93)]: ping(at, m, pan=.5)
x = np.arange(int(.12 * R)) / R; add(35.98, .5 * rng.standard_normal(len(x)) * np.exp(-x * 60) * .5 + .4 * np.sin(2 * np.pi * 190 * x) * np.exp(-x * 45))   # the desk tap
mix = np.stack([L, Rr]) * np.minimum(1, t / .05) * np.minimum(1, (T - t) / 1.8)
mix = np.tanh(mix * 1.3); mix *= .7 / np.abs(mix).max()
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(R); w.writeframes((mix.T * 32767).astype("<i2").tobytes())
