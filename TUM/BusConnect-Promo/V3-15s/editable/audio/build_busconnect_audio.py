"""Original, deterministic 15-second / 128 BPM Bus Connect promo score.

Run with Python + NumPy. No samples or external assets are used.
Creates busconnect-15s.wav: 48 kHz, stereo, signed 16-bit PCM.
Friendly F-major harmony, clean syncopation, and soft route-change swishes.
"""
from pathlib import Path
import json
import wave
import numpy as np

SR = 48000
DURATION = 15.0
BPM = 128.0
BEAT = 60.0 / BPM
N = int(SR * DURATION)
RNG = np.random.default_rng(1282027)
drums = np.zeros((N, 2), dtype=np.float64)
music = np.zeros_like(drums)
fx = np.zeros_like(drums)
send = np.zeros_like(drums)


def timeline(duration):
    return np.arange(int(round(duration * SR))) / SR


def bandnoise(duration, low, high):
    size = int(round(duration * SR))
    data = RNG.standard_normal(size)
    spectrum = np.fft.rfft(data)
    frequencies = np.fft.rfftfreq(size, 1 / SR)
    # Rounded spectral edges remove the brittle edge of a rectangular filter.
    fade_low = np.clip((frequencies - low * .65) / max(low * .5, 1), 0, 1)
    fade_high = np.clip((high * 1.15 - frequencies) / (high * .25), 0, 1)
    result = np.fft.irfft(spectrum * fade_low * fade_high, n=size)
    return result / max(np.std(result), 1e-8)


def add(bus, at, mono, level=1.0, pan=0.0, wet=0.0):
    start = int(round(at * SR))
    signal = np.asarray(mono)
    if start < 0:
        signal = signal[-start:]
        start = 0
    if start >= N or not len(signal):
        return
    length = min(len(signal), N-start)
    stereo = np.column_stack((
        signal[:length] * np.cos((pan + 1) * np.pi / 4),
        signal[:length] * np.sin((pan + 1) * np.pi / 4),
    )) * level
    bus[start:start+length] += stereo
    if wet:
        send[start:start+length] += stereo * wet


def midi(note):
    return 440.0 * 2.0 ** ((note-69)/12.0)


def kick():
    t = timeline(.46)
    frequency = 53 + 94 * np.exp(-t*34)
    phase = np.cumsum(frequency) * 2*np.pi/SR
    body = np.sin(phase) * np.exp(-t*11.0)
    body *= np.clip(t/.002, 0, 1)
    click = bandnoise(.46, 2400, 7200) * np.exp(-t*240) * .065
    return np.tanh(body*1.35)/1.35 + click


def snare():
    t = timeline(.28)
    n = bandnoise(.28, 1600, 7000)
    envelope = np.exp(-t*25) * .6
    for onset in (.009, .019, .027):
        envelope += np.where(t>=onset, np.exp(-np.maximum(t-onset,0)*75), 0) * .25
    tone = np.sin(2*np.pi*185*t) * np.exp(-t*37) * .2
    return (n*envelope*.22 + tone) * np.clip(t/.001,0,1)


def hat(opened=False):
    duration = .24 if opened else .065
    t = timeline(duration)
    noise = bandnoise(duration, 6300, 13800)
    metallic = (np.sin(2*np.pi*7313*t) + np.sin(2*np.pi*10847*t))*.04
    return (noise*.24+metallic) * np.exp(-t*(22 if opened else 85)) * np.clip(t/.0005,0,1)


def bass(note, duration):
    t = timeline(duration+.10)
    f = midi(note)
    # A rounded resonant bass: fundamental remains strong, upper partials close rapidly.
    phase = 2*np.pi*f*t
    body = np.sin(phase)*.9
    for h in range(2, 7):
        body += np.sin(phase*h+.06*h) * (.34/h) * np.exp(-t*(11+4*h))
    body = np.tanh(body*1.25)/1.25
    envelope = np.clip(t/.006,0,1) * np.exp(-t*1.8)
    envelope *= np.clip((duration+.10-t)/.10,0,1)
    return body*envelope


def pluck(note, duration=.55):
    t = timeline(duration)
    f = midi(note)
    sig = np.sin(2*np.pi*f*t) * np.exp(-t*10)
    sig += .28*np.sin(2*np.pi*f*2*t+.1) * np.exp(-t*17)
    sig += .08*np.sin(2*np.pi*f*3*t) * np.exp(-t*26)
    sig += .035*bandnoise(duration, 2400, 10000)*np.exp(-t*130)
    return sig * np.clip(t/.002,0,1)


def chord(notes, duration, rise=.04):
    t = timeline(duration)
    signal = np.zeros_like(t)
    for note in notes:
        f = midi(note)
        for detune in (-.004, .0025):
            p = 2*np.pi*f*(1+detune)*t
            signal += (np.sin(p)+.17*np.sin(p*2)+.07*np.sin(p*3)) / (len(notes)*2)
    envelope = np.clip(t/rise,0,1) * np.exp(-t*.7)
    envelope *= np.clip((duration-t)/.4,0,1)
    return signal*envelope


def sweep(duration, up=True):
    t = timeline(duration)
    fraction = t/duration
    low = bandnoise(duration, 500, 2600)
    high = bandnoise(duration, 3000, 11500)
    mix = fraction if up else 1-fraction
    signal = low*(1-mix) + high*mix
    amplitude = fraction**1.7 if up else (1-fraction)**2
    return signal * amplitude * np.sin(np.pi*np.clip(fraction*1.02,0,1))**.35


# 28 driving beats followed by a two-second musical resolution.
kick_signal = kick()
for beat in range(28):
    add(drums, beat*BEAT, kick_signal, .82 if beat%6==0 else .75)
    if beat % 2 == 1:
        add(drums, beat*BEAT, snare(), .47, .03, .11)
    for subdivision in (0.0, .5):
        # Offbeats are wider and brighter, downbeats light and tight.
        pan = -.36 if subdivision==0 else .38
        add(drums, (beat+subdivision)*BEAT, hat(subdivision==.5 and beat%4==3),
            .10 if subdivision==0 else .23, pan, .03)
    if beat >= 12 and beat % 3 == 2:
        for sub, pan in ((.25,-.65),(.75,.65)):
            add(drums, (beat+sub)*BEAT, hat(), .095, pan)

# Detailed fills are deliberately short, leaving room for each visual cut.
for cut in (6,12,18,24,28):
    for offset, note, pan in ((-.5,84,-.6),(-.25,88,.65),(-.125,89,-.2)):
        add(fx, (cut+offset)*BEAT, pluck(note,.20), .13,pan,.30)

roots = [(0,29),(6,33),(12,34),(18,36),(24,29)]
def root_at(beat):
    return next(root for boundary,root in reversed(roots) if beat>=boundary)

for start in np.arange(0,28,2):
    root = root_at(start)
    for offset, duration, interval, amp in ((.0,.25,0,.32),(.75,.13,12,.25),(1.25,.22,0,.30),(1.75,.09,7,.22)):
        if start+offset < 28:
            add(music,(start+offset)*BEAT,bass(root+interval,duration),amp)

# A memorable four-note motif evolves in register across the cuts.
motif = [77,81,84,79,81,79,76,72]
for i, beat in enumerate(np.arange(.5,27.8,.5)):
    if 4.5 <= beat < 6 or 10.5 <= beat < 12:
        continue
    note = motif[i%len(motif)]
    if 12 <= beat < 18:
        note = [77,82,86,81,82,79,77,74][i%8]
    if 18 <= beat < 24:
        note = [79,84,88,86,84,79,76,74][i%8]
    if beat >= 24:
        note -= 12
    add(music,beat*BEAT,pluck(note),.13 if beat<12 else .15,
        np.sin(i*1.7)*.55,.42)
    add(music,beat*BEAT+BEAT*.75,pluck(note,.32),.032,-np.sin(i*1.7)*.55,.30)

# Harmonic lift, kept behind percussion and type-driven visual accents.
for beat,notes in ((0,[53,60,69]),(6,[57,64,72]),(12,[58,65,74]),(18,[60,67,76]),(24,[53,60,69])):
    add(music,beat*BEAT,chord(notes,BEAT*5.8),.24,-.16,.32)

# Scene impacts: low punch, tonal metal, and a polished stereo air release.
for index,beat in enumerate((0,6,12,18,24,28)):
    at = beat*BEAT
    if beat:
        add(fx,at-.56,sweep(.56),.12,-.60,.16)
        add(fx,at-.48,sweep(.48),.09,.68,.12)
    t = timeline(.62)
    tone = np.sin(2*np.pi*(93*t + 25*(1-np.exp(-t*15))/15))*np.exp(-t*11)
    sparkle = (np.sin(2*np.pi*1711*t)+.4*np.sin(2*np.pi*2711*t))*np.exp(-t*24)
    add(fx,at,tone,.21)
    add(fx,at,sparkle,.026,-.18,.35)
    add(fx,at,sweep(.58,False),.09,-.65,.30)
    add(fx,at+.025,sweep(.57,False),.08,.70,.30)

# Closing F major add9 chord: friendly resolution, air, and a smooth final decay.
finale = 28*BEAT
add(drums,finale,kick_signal,.94)
add(music,finale,bass(29,1.5),.30)
add(music,finale,chord([53,60,65,69,79],1.87,rise=.008),.57,-.14,.55)
add(music,finale+.012,chord([65,72,77,81,91],1.80,rise=.013),.20,.47,.70)
for note,offset,pan in ((77,.0,-.6),(81,.025,.6),(84,.05,-.3),(91,.075,.3)):
    add(fx,finale+offset,pluck(note,1.3),.12,pan,.7)

# Musical sidechain keeps kick transients clear and adds controlled movement.
duck = np.ones(N)
for beat in range(29):
    start = int(beat*BEAT*SR)
    t = timeline(.31)
    size = min(len(t),N-start)
    duck[start:start+size] *= 1-.47*np.exp(-t[:size]*13)
music *= duck[:,None]

# Deterministic stereo diffusion with alternating cross-channel reflections.
reverb = np.zeros_like(send)
for delay,level in ((.073,.27),(.113,.25),(.181,.19),(.239,.15),(.317,.11),(.419,.09),(.557,.055),(.701,.035)):
    samples = int(delay*SR)
    source = send[:-samples,::-1] if int(delay*1000)%2 else send[:-samples]
    reverb[samples:] += source*level

master = drums + music + fx + reverb
# Transparent infrasonic rolloff and a gentle high-frequency shelf.
frequencies = np.fft.rfftfreq(N,1/SR)
highpass = frequencies**2/(frequencies**2+24**2)
treble = 1-.17*np.clip((frequencies-10500)/13000,0,1)
master = np.fft.irfft(np.fft.rfft(master,axis=0)*(highpass*treble)[:,None],n=N,axis=0)
master = np.tanh(master*1.10)
peak = np.max(np.abs(master))
master *= 10**(-1.50/20)/peak
master[:240] *= np.linspace(0,1,240)[:,None]
tail = int(.37*SR)
master[-tail:] *= np.linspace(1,0,tail)[:,None]**1.5

output = Path(__file__).with_name('busconnect-15s.wav')
with wave.open(str(output),'wb') as wav:
    wav.setnchannels(2)
    wav.setsampwidth(2)
    wav.setframerate(SR)
    wav.writeframes((np.clip(master,-1,1)*32767).astype('<i2').tobytes())

stats = {
    'file':str(output),
    'duration_seconds':len(master)/SR,
    'sample_rate':SR,
    'channels':2,
    'bpm':BPM,
    'beats':32,
    'sample_peak_dbfs':float(20*np.log10(np.max(np.abs(master)))),
    'rms_dbfs':float(20*np.log10(np.sqrt(np.mean(master**2)))),
    'scene_hit_seconds':[0,2.8125,5.625,8.4375,11.25,13.125],
}
print(json.dumps(stats,indent=2))
