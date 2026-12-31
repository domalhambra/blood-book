"""Reads each finished phrase again with a larger, slower model.

stdin:  `W <bytes>\n` + UTF-8 terms to listen for, or `A <start ms> <bytes>\n` + 16 kHz mono 16-bit PCM
stdout: `C <start ms> <text>` for each phrase, in order. Empty text means "keep what you have".
"""
import os, sys, zlib

os.environ["HF_HUB_OFFLINE"] = "1"  # the model is already on this Mac; never go online
out = os.fdopen(os.dup(1), "w", encoding="utf-8")
os.dup2(2, 1)  # anything a library prints goes to stderr

import numpy as np
import mlx_whisper
from mlx_whisper.tokenizer import get_tokenizer

# Shows the model that sentences have capitals and full stops, which it otherwise forgets on short sound.
STYLE = "Here is what was said, word for word."
MODEL = os.environ.get("BLOODBOOK_MODEL", "mlx-community/whisper-large-v3-turbo")
tokens = get_tokenizer(True, num_languages=100, language="en", task="transcribe")


def fit(terms):
    """The model reads about 220 tokens of hint and drops the start of a longer one, so keep the first."""
    kept, used = [], 0
    for t in (t.strip() for t in terms.split(",")):
        n = len(tokens.encode(" " + t + ","))
        if used + n > 200:
            break
        if t:
            kept.append(t)
            used += n
    return ", ".join(kept) + ". " + STYLE if kept else STYLE


def read(pcm, hint):
    r = mlx_whisper.transcribe(
        np.frombuffer(pcm, np.int16).astype(np.float32) / 32768,
        path_or_hf_repo=MODEL, language="en", initial_prompt=hint, verbose=None,
        temperature=0.0, condition_on_previous_text=False,
    )
    return " ".join(r["text"].split())


def sound(text, seconds, hint):
    """False for the loops and hint echoes the model can fall into on short or quiet audio."""
    if not text:
        return False
    raw = text.encode()
    if len(text.split()) > seconds * 6 + 4 or len(raw) / len(zlib.compress(raw)) > 2.4:
        return False
    return not (hint and len(text) > 12 and text.strip(" .").lower() in hint.lower())


def main():
    hint = STYLE
    read(bytes(32000), None)  # loads the model before the first phrase needs it
    src = sys.stdin.buffer
    while line := src.readline():
        part = line.split()
        body = src.read(int(part[-1]))
        if part[0] == b"W":
            hint = fit(body.decode("utf-8", "replace"))
            continue
        try:
            text = read(body, hint)
            if not sound(text, len(body) / 32000, hint):
                text = read(body, None)
                if not sound(text, len(body) / 32000, None):
                    text = ""
        except Exception as e:
            print(e, file=sys.stderr)
            text = ""
        print("C", part[1].decode(), text, file=out, flush=True)


main()
