"""Genera con el motor de Python los resultados que debe reproducir la app del iPad.

  .venv\\Scripts\\python ios\\golden.py
"""
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from piano import midi

KINDS = {"off": 0, "cc": 1, "on": 2}


def settings(mode):
    return {"method": "velocity", "floor": 1, "bass": 100, "mid": 100, "treble": 100, **midi.MODES[mode]}


for path in sorted((HERE / "Core/Tests/PianoCoreTests/Golden").glob("*.mid")):
    song = midi.load(path.read_bytes())
    events, _ = midi.build(song, {midi.DRUMS}, True, 0.04, 0, 30)
    rows = []
    for t, _, kind, _, number, value in events:
        soft, loud = ((midi.shape(number, value, settings(m), {}) for m in ("nocturno", "ambiente"))
                      if kind == "on" else (value, value))
        rows.append([round(t, 5), KINDS[kind], number, soft, loud])
    path.with_suffix(".json").write_text(json.dumps({"duration": song.duration, "events": rows}))
    print(path.name, len(rows))
