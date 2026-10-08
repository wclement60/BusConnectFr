"""Generate a French female neural voice for the Bus Connect 20-second spot.

Requirements: edge-tts==7.2.8. Only the public advertising script is transmitted
to the Microsoft Edge speech service; no credentials or private app data.
Run this stage with internet access, then build_audio.py locally for the mix.
"""
import asyncio
import json
from pathlib import Path

import edge_tts

OUT = Path(__file__).resolve().parent
VOICE = "fr-FR-DeniseNeural"
SEGMENTS = [
    {"id": "01-intro", "start": 0.42, "deadline": 3.20, "rate": "+12%", "text": "Avec Bus Connect, vos trajets deviennent plus simples."},
    {"id": "02-departs", "start": 3.64, "deadline": 6.20, "rate": "+5%", "text": "Consultez les prochains passages."},
    {"id": "03-carte", "start": 6.95, "deadline": 10.00, "rate": "+5%", "text": "Repérez votre bus sur la carte."},
    {"id": "04-favoris-trafic", "start": 10.50, "deadline": 14.70, "rate": "+7%", "text": "Retrouvez vos arrêts favoris et les infos trafic."},
    {"id": "05-signature", "start": 15.60, "deadline": 19.20, "rate": "+2%", "text": "Bus Connect. Moins chercher. Mieux bouger."},
]


async def main():
    for segment in SEGMENTS:
        job = edge_tts.Communicate(segment["text"], VOICE, rate=segment["rate"])
        await job.save(str(OUT / (segment["id"] + ".mp3")))
        print(segment["id"], "generated", flush=True)
    (OUT / "voice-script.json").write_text(json.dumps({"voice": VOICE, "locale": "fr-FR", "gender": "female", "synthetic": True, "segments": SEGMENTS}, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    asyncio.run(main())
