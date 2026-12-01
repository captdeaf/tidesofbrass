# Audio generator (sound effects)

All Tides of Brass sound effects are synthesised in code by `make_sfx.py`: noise,
filters, oscillators and envelopes, using only the Python standard library. No
samples, no outside files, no licences. The sound is a little retro on purpose.
There is no music yet.

## Regenerate

```bash
python3 tools/audio_gen/make_sfx.py                  # all cues, then the check table
python3 tools/audio_gen/make_sfx.py --only ui_click,sink
python3 tools/audio_gen/check_sfx.py                 # check only
godot --headless --path godot --import               # (re)import into Godot
```

The output is reproducible. Each cue variant seeds its own `random.Random` with
`crc32("<cue>:<variant>")`, so a rerun is byte-identical and adding a cue leaves
the other cues unchanged. A full run takes a few seconds.

## Output

`godot/assets/audio/sfx/` (generated; do not hand-edit):

- `<cue>.wav`, or `<cue>_1.wav`, `<cue>_2.wav` and so on for variants. All files
  are 16-bit PCM mono at 44.1 kHz.
- `manifest.json` lists each cue as
  `{"files": [res paths], "duration": s, "peak_db": dB, "description": ...}`.
  When a cue has more than one file, pick one at random. That choice is cosmetic,
  so use plain `randi()` in UI code, never `Match.rng`.

## Levels

Every file goes through these steps:

1. A 20 Hz DC-blocking filter, then mean removal.
2. A 2 ms fade-in and a fade-out of about 10% of the length (5-120 ms), so there
   are no clicks.
3. Peak normalisation to the cue's `peak_db`.

`peak_db` is -3 dBFS by default. It is lower for cues that play often or should
stay in the background:

| Cue | `peak_db` |
|---|---|
| `move_sail` | -12 |
| `ui_hover` | -20 |
| `ui_click`, `card_pick`, `card_drop`, `choice_open`, `notify` | -6 |

Set the overall balance with audio buses and volume settings in the game, not by
changing these files.

## Checks (`check_sfx.py`)

For each WAV the checker confirms:

- a valid 16-bit mono 44.1 kHz header;
- the duration, peak and RMS levels;
- that the DC offset is no more than 0.002;
- that the file is not silent (RMS of at least -45 dBFS);
- that the file is not too hot (peak of at most -0.5 dBFS);
- that the first and last samples are near zero.

It also checks that the manifest lists exactly the files on disk. It exits with 1
if any check fails.

## Adding or changing a cue

1. Write a `cue_<name>(rng)` builder in `make_sfx.py`. For variants, write
   `cue_<name>(rng, variant)`.
2. Add it to `CUES` with its variant count, `peak_db` and description.
3. Run the generator and then the Godot import. Commit the WAVs, their `.import`
   files and the manifest together.

Godot imports the WAVs with the default settings. The loop mode is "detect from
WAV", and these files have no loop chunk, so none of them loop. Compression is
the Godot default.
