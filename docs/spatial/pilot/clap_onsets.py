import sys
import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, sosfiltfilt
sr, x = wavfile.read(sys.argv[1]); x = x.astype(float)
sos = butter(4, 1000, 'hp', fs=sr, output='sos')
L, R = sosfiltfilt(sos, x[:,0]), sosfiltfilt(sos, x[:,1])
for t in [float(v) for v in sys.argv[2:]]:
    p = int(t*sr); a, b = p-int(0.03*sr), p+int(0.03*sr)
    l, r = L[a:b], R[a:b]
    # first crossing of 30% of each channel's own peak
    on = lambda s: np.argmax(np.abs(s) > 0.3*np.max(np.abs(s)))
    ol, orr = on(l), on(r)
    # direct-sound window: 2 ms from earliest onset
    s0 = min(ol, orr) - 24; w = slice(s0, s0 + 96)
    ld, rd = l[w], r[w]
    cc = [np.dot(ld[max(0,k):len(ld)+min(0,k)], rd[max(0,-k):len(rd)-max(0,k)]) for k in range(-30,31)]
    cc = np.array(cc)/np.sqrt(np.dot(ld,ld)*np.dot(rd,rd))
    k = np.argmax(np.abs(cc))
    ild = 20*np.log10(np.max(np.abs(ld))/np.max(np.abs(rd)))
    print(f"t={t:5.2f} onsetL-onsetR={ol-orr:+4d} samp | direct 2ms: best lag {k-30:+3d} (norm cc {cc[k]:+.2f}, cc@0 {cc[30]:+.2f}) peak-ILD {ild:+.1f} dB")
