"""Offline PA3 helper. One stream, with independent checks that never mutate it."""
import json
import os
import struct
import sys
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"


class Stream:
    def __init__(self, session, aligner):
        self.session = session
        self.aligner = aligner
        self.state = None

    def update(self, pcm, context, reset, final):
        if reset:
            self.state = self.session.init_streaming(context=context, chunk_size_sec=0.5)
        state = self.state
        if state is None or context != state.context:
            raise ValueError("Missing stream or changed context")
        # The runtime otherwise hard-commits at 30s even without a pause.
        # PA3 alone retires audio after checking both sides of a sentence.
        state.max_context_samples = len(state.audio_accum) + len(pcm) + 1
        if len(pcm):
            # Coalesce queued microphone frames into one incremental decode.
            state.chunk_size_samples = len(pcm) + int(final)
            self.session.feed_audio(pcm, state)
        if final:
            self.session.finish_streaming(state)
            self.state = None
        return dict(text=state.text, language=state.language)

    def times(self):
        from mlx_qwen3_asr.forced_aligner import ForcedAlignTextProcessor
        state = self.state
        # The aligner strips punctuation. Return only times for the original
        # whitespace tokens, leaving the exact spelling and punctuation intact.
        words = self.aligner.align(state.audio_accum, state.text, state.language)
        times = []
        i = 0
        for token in state.text.split():
            units = ForcedAlignTextProcessor.tokenize_text(token, state.language)
            end = i + len(units)
            if not units or [w.text for w in words[i:end]] != units:
                return []
            times.append([words[i].start_time, words[end-1].end_time])
            i = end
        return times if i == len(words) else []


def send(out, value):
    body = json.dumps(value, ensure_ascii=False, allow_nan=False).encode()
    out.write(struct.pack("<I", len(body)) + body)
    out.flush()


def main():
    # Reserve stdout for the framed protocol even if a library prints messages.
    out = sys.stdout.buffer
    sys.stdout = sys.stderr
    import numpy as np
    from mlx_qwen3_asr import Session, ForcedAligner
    root = Path(sys.argv[1])
    stream = Stream(Session(str(root / "recognizer")), ForcedAligner(str(root / "aligner")))
    send(out, {})
    source = sys.stdin.buffer
    while header := source.readline():
        request = json.loads(header)
        body = source.read(request["samples"] * 4)
        if len(body) != request["samples"] * 4:
            return
        pcm = np.frombuffer(body, dtype="<f4")
        op = request["op"]
        if op == "align":
            try:
                times = stream.times()
            except Exception as error:
                print("Alignment unavailable:", type(error).__name__, file=sys.stderr)
                times = []
            send(out, dict(times=times))
        elif op == "check":
            result = stream.session.transcribe((pcm, 16000), context=request["context"])
            send(out, dict(text=result.text, language=result.language))
        elif op == "reset":
            if stream.state is not None:
                stream.session.finish_streaming(stream.state)
                stream.state = None
            send(out, {})
        elif op == "feed":
            send(out, stream.update(pcm, request["context"], request["reset"], request["final"]))
        else:
            raise ValueError("Unknown command")


if __name__ == "__main__":
    main()
