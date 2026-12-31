import unittest
from types import SimpleNamespace

from qwen_asr import Stream


class FakeSession:
    def init_streaming(self, context, chunk_size_sec):
        return SimpleNamespace(context=context, audio_accum=[], buffer=[], text="", language="English",
                               max_context_samples=30*16000, finished=False)

    def feed_audio(self, pcm, state):
        state.buffer.extend(pcm)
        if len(state.buffer) >= state.chunk_size_samples:
            self.decode(state)

    def finish_streaming(self, state):
        if state.buffer:
            self.decode(state)
        state.finished = True

    def decode(self, state):
        state.audio_accum.extend(state.buffer)
        state.buffer.clear()
        if len(state.audio_accum) > state.max_context_samples:
            raise AssertionError("Runtime would force an unverified cut")
        state.text = str(len(state.audio_accum))


class StreamingTests(unittest.TestCase):
    def test_long_thought_and_partial_tail(self):
        stream = Stream(FakeSession(), None)
        for n in range(72):
            result = stream.update([n]*16000, "PA3, Qwen.", n == 0, False)
            self.assertEqual(result["text"], str((n+1)*16000))
        state = stream.state
        result = stream.update([72]*205, "PA3, Qwen.", False, True)
        self.assertEqual(result["text"], str(72*16000 + 205))
        self.assertTrue(state.finished)
        self.assertIsNone(stream.state)
        self.assertEqual(state.context, "PA3, Qwen.")

    def test_changed_dictionary_or_cut(self):
        stream = Stream(FakeSession(), None)
        stream.update([1, 2], "", True, False)
        with self.assertRaises(ValueError):
            stream.update([3], "Qwen.", False, False)
        stream.update([2, 3], "Qwen.", True, False)
        self.assertEqual(stream.state.audio_accum, [2, 3])
        self.assertEqual(stream.state.context, "Qwen.")
