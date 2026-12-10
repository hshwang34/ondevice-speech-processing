import sys, json
import numpy as np
from scipy.io import wavfile
from scipy.signal import find_peaks, butter, sosfiltfilt

sr, x = wavfile.read(sys.argv[1])
x = x.astype(np.float64)
L, R = x[:, 0], x[:, 1]
print(f"sr={sr} dur={len(L)/sr:.2f}s")
print(f"whole file: max|L-R|={np.max(np.abs(L-R)):.4g}  rmsL={np.sqrt(np.mean(L**2)):.4g} rmsR={np.sqrt(np.mean(R**2)):.4g}  corr0={np.corrcoef(L,R)[0,1]:.4f}")

def gcc_phat(a, b, max_lag):
    n = 1 << int(np.ceil(np.log2(len(a) + len(b))))
    A, B = np.fft.rfft(a, n), np.fft.rfft(b, n)
    G = A * np.conj(B)
    G /= np.abs(G) + 1e-12
    cc = np.fft.irfft(G, n * 16)  # 16x interpolation
    m = max_lag * 16
    cc = np.concatenate((cc[-m:], cc[:m + 1]))
    i = np.argmax(np.abs(cc))
    return (i - m) / 16, cc[i] / (np.mean(np.abs(cc)) + 1e-12)

def xcorr(a, b, max_lag):
    best = None
    for k in range(-max_lag, max_lag + 1):
        v = np.dot(a[max(0,k):len(a)+min(0,k)], b[max(0,-k):len(b)-max(0,k)])
        if best is None or v > best[1]:
            best = (k, v)
    return best[0]

# onset envelope: 5 ms energy, high-passed to emphasise claps
hp = sosfiltfilt(butter(4, 300, 'hp', fs=sr, output='sos'), (L + R) / 2)
win = int(0.005 * sr)
env = np.sqrt(np.convolve(hp**2, np.ones(win) / win, mode='same'))
thr = np.median(env) * 8
peaks, _ = find_peaks(env, height=thr, distance=int(0.3 * sr))
print(f"\n{len(peaks)} transients (threshold {thr:.3g})")
bands = [(300, 1000), (1000, 3000), (3000, 8000), (8000, 16000)]
print("  t(s)   lagGCC  conf  lagXC  ILDdB  | ILD per band 0.3-1k 1-3k 3-8k 8-16k | corr0  max|L-R|/peak")
for p in peaks:
    a = max(0, p - int(0.01 * sr)); b = min(len(L), p + int(0.04 * sr))
    l, r = L[a:b], R[a:b]
    lag, conf = gcc_phat(l, r, 40)
    lx = xcorr(l, r, 40)
    ild = 20 * np.log10(np.sqrt(np.mean(l**2)) / np.sqrt(np.mean(r**2)))
    bild = []
    for lo, hi in bands:
        sos = butter(4, [lo, hi], 'bp', fs=sr, output='sos')
        bl, br = sosfiltfilt(sos, l), sosfiltfilt(sos, r)
        bild.append(20 * np.log10(np.sqrt(np.mean(bl**2)) / (np.sqrt(np.mean(br**2)) + 1e-12)))
    c0 = np.corrcoef(l, r)[0, 1]
    d = np.max(np.abs(l - r)) / max(np.max(np.abs(l)), 1e-12)
    print(f"  {p/sr:5.2f}  {lag:+6.2f}  {conf:5.1f}  {lx:+4d}  {ild:+5.1f}  | " + " ".join(f"{v:+5.1f}" for v in bild) + f" | {c0:.3f}  {d:.3f}")
