"""Re-transcribes each finished speech stretch with a larger, more accurate Whisper model.
Leaves audio capture, phrase boundary timing, and note updates to the BloodBook app.

stdin:  `W <bytes>\n` + UTF-8 comma-separated terms, or `A <tag> <bytes>\n` + 16 kHz mono 16-bit PCM
stdout: `C <tag> <text>` for each stretch, in order. Empty text means "keep the quick transcript".
"""
import os
import sys
import zlib

os.environ["HF_HUB_OFFLINE"] = "1"  # the model is already on this Mac; never go online
protocol_out = os.fdopen(os.dup(1), "w", encoding="utf-8")
os.dup2(2, 1)  # redirect any library stdout noise to stderr

import numpy as np
import mlx_whisper
from mlx_whisper.tokenizer import get_tokenizer

# Shows the model that sentences have capitals and full stops, which it otherwise drops on short clips.
STYLE_PROMPT = "Here is what was said, word for word."
MODEL_REPO = os.environ.get("BLOODBOOK_MODEL", "mlx-community/whisper-large-v3-turbo")

PCM_SCALE = 32768.0
BYTES_PER_SECOND = 32000  # 16 kHz * 2 bytes per sample
MAX_HINT_TOKENS = 200     # Whisper keeps ~220 prompt tokens and drops the start of longer ones
MAX_WORDS_PER_SECOND = 6
WORD_COUNT_SLACK = 4
MAX_COMPRESSION_RATIO = 2.4
MIN_ECHO_LENGTH = 12

tokenizer = get_tokenizer(True, num_languages=100, language="en", task="transcribe")


def fit_hint(terms: str) -> str:
    """Packs as many leading comma-separated terms as fit within the prompt token budget."""
    kept, used = [], 0
    for term in (part.strip() for part in terms.split(",")):
        if not term:
            continue
        token_count = len(tokenizer.encode(" " + term + ","))
        if used + token_count > MAX_HINT_TOKENS:
            break
        kept.append(term)
        used += token_count
    return ", ".join(kept) + ". " + STYLE_PROMPT if kept else STYLE_PROMPT


def transcribe_pcm(pcm: bytes, hint: str | None) -> str:
    """Transcribes 16 kHz mono 16-bit signed PCM bytes into single-spaced text."""
    samples = np.frombuffer(pcm, np.int16).astype(np.float32) / PCM_SCALE
    result = mlx_whisper.transcribe(
        samples,
        path_or_hf_repo=MODEL_REPO,
        language="en",
        initial_prompt=hint,
        verbose=None,
        temperature=0.0,
        condition_on_previous_text=False,
    )
    return " ".join(result["text"].split())


def looks_plausible(text: str, seconds: float, hint: str | None) -> bool:
    """Returns False for repetition loops and prompt echoes on short or quiet audio."""
    if not text:
        return False
    raw = text.encode()
    too_many_words = len(text.split()) > seconds * MAX_WORDS_PER_SECOND + WORD_COUNT_SLACK
    too_repetitive = len(raw) / len(zlib.compress(raw)) > MAX_COMPRESSION_RATIO
    if too_many_words or too_repetitive:
        return False
    return not (hint and len(text) > MIN_ECHO_LENGTH and text.strip(" .").lower() in hint.lower())


def main() -> None:
    """Warms the model, then reads word-list hints and audio stretches until stdin closes."""
    hint = STYLE_PROMPT
    transcribe_pcm(bytes(BYTES_PER_SECOND), None)  # load model before the first phrase arrives
    stdin = sys.stdin.buffer
    while line := stdin.readline():
        parts = line.split()
        if not parts:
            continue
        body = stdin.read(int(parts[-1]))
        if parts[0] == b"W":
            hint = fit_hint(body.decode("utf-8", "replace"))
            continue
        duration = len(body) / BYTES_PER_SECOND
        try:
            text = transcribe_pcm(body, hint)
            if not looks_plausible(text, duration, hint):
                text = transcribe_pcm(body, None)
                if not looks_plausible(text, duration, None):
                    text = ""
        except Exception as exc:
            print(exc, file=sys.stderr)
            text = ""
        print("C", parts[1].decode(), text, file=protocol_out, flush=True)


if __name__ == "__main__":
    main()
