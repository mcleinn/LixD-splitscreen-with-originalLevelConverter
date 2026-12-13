"""Which original Amiga sound effect Lix plays for which event, and how the
original game plays it. Standard library only and without imports from the
package, so that other local tools can load this file on its own.

Read in the disassembly of the unpacked game program `Code' of Amiga Lemmings
(Oh No! More Lemmings and the Xmas demos do the same):

* Every effect is one call `move.w #(note << 8 | instrument), $82(a5)' plus
  `bsr <play effect>'. The volume is always 63 of 64.
* Instruments 20..30 are the 11 samples of the bank `BasicFX' in file order,
  1..10 the 10 samples of `FullFX' (the game loads FullFX only when the player
  picks sound effects instead of music). So a sample is identified by its
  position in its bank, not by the name in its 8SVX header.
* The note picks a period from the replay routine's table; Paula plays period
  p at PAULA_CLOCK / p samples per second. The 8SVX header's rate is ignored,
  and only the one-shot part of a sample is played (no effect has a loop).
* Traps play a sound given per trap in the graphics set's object data
  (FullFX 2..7 and 9), or BasicFX 11 with music on. Lix plays SPLAT for its
  traps and has no trap sound of its own, so these are not used here.
"""
import math
import struct
import wave

PAULA_CLOCK = 3546895  # PAL
PERIODS = (1076, 1016, 960, 856, 808, 762, 720, 678, 640, 604, 570, 538, 508,
           480, 453, 428, 404, 381, 360, 339, 320, 302, 285, 269, 254, 240,
           226, 214, 202, 190, 180, 170, 160, 151, 143, 135, 127, 120, 113)


def note_rate(note):
    """Playback rate in Hz of the replay routine's note 1..39, rounded."""
    return int(round(PAULA_CLOCK / PERIODS[note - 1]))


# Lix sound event (Lix's Sound enum name in upper case) <- (bank, 1-based
# position in the bank, note the game plays it at), the file name in the
# theme, and the RMS loudness in dBFS of Lix's own sound for the event
# (data/sound/*.ogg of Lix 0.10.36, ffmpeg volumedetect), so that the
# originals blend in. Events without an original counterpart keep Lix's sound.
SOUNDS = [
    # key            bank       pos note  file             target dBFS
    # The original menus are silent; this reuses the skill-button click.
    ('MENU_CLICK',    'BasicFX',  1, 14, 'menuclick.wav', -17.8),
    # Skill button: note 14 + button index (14 = first skill .. 21 = last);
    # Lix has one PANEL sound, so it takes the first button's pitch.
    ('PANEL',         'BasicFX',  1, 14, 'panel.wav',     -17.8),
    ('ASSIGNBYCLICK', 'BasicFX',  4, 19, 'assign.wav',    -11.7),
    ('LETS_GO',       'BasicFX',  3, 14, 'letsgo.wav',    -18.6),  # LetsGo
    ('HATCH_OPEN',    'BasicFX',  2, 12, 'hatch.wav',     -22.1),  # Door2
    ('NUKE',          'BasicFX',  5, 14, 'ohno.wav',      -15.3),  # OHNO1
    ('SPLAT',         'BasicFX',  6, 19, 'splat.wav',     -11.4),  # Splat
    ('STEEL',         'BasicFX',  7, 12, 'steel.wav',     -19.0),  # chink
    ('BRICK',         'BasicFX',  9,  6, 'brick.wav',     -23.4),  # ting
    ('POP',           'BasicFX', 10, 16, 'pop.wav',       -10.9),
    # Lemming touches the exit and starts its exit animation.
    ('GOAL',          'BasicFX',  8, 12, 'goal.wav',      -15.5),  # oing
    # Lemming falls out of the bottom of the level. The game's general "lemming
    # lost" sound; with music on, also for traps, water and fire.
    ('OBLIVION',      'BasicFX', 11, 26, 'oblivion.wav',  -18.9),
    # Sound-effects mode: lemming touches water (FullFX 1 `water1' at note 18
    # follows when the drowning animation ends), and lemming touches fire.
    ('WATER',         'FullFX',  10, 16, 'water.wav',     -16.8),
    ('FIRE',          'FullFX',   8, 17, 'fire.wav',      -22.1),
]


def write_effect_wav(path, signed8, note, target_db):
    """One-shot part of a sample (signed 8-bit, as bytes) -> mono 16-bit WAV
    at the rate the game plays it at, scaled to target_db RMS with the peak at
    -1 dBFS or below. No resampling: the WAV header carries the Paula rate and
    Lix's mixer resamples. Returns (rate, seconds, gain in dB)."""
    rate = note_rate(note)
    x = [(b - 256 if b > 127 else b) * 256 for b in signed8]
    rms = (sum(v * v for v in x) / len(x)) ** 0.5 / 32768
    peak = max(abs(v) for v in x) / 32768
    gain = min(10 ** ((target_db - 20 * math.log10(rms)) / 20), 10 ** (-1 / 20) / peak)
    pcm = struct.pack('<%dh' % len(x),
                      *(max(-32768, min(32767, int(round(v * gain)))) for v in x))
    with wave.open(str(path), 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm)
    return rate, len(x) / rate, 20 * math.log10(gain)
