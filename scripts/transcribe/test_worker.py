"""The worker's batching, without a GPU: uv run --no-project --with numpy --with imageio-ffmpeg python -m unittest test_worker"""

import sys
import unittest
from unittest import mock

import numpy as np

torch = mock.MagicMock()
torch.cuda.OutOfMemoryError = type("OutOfMemoryError", (RuntimeError,), {})
with mock.patch.dict(sys.modules, {"torch": torch, "transformers": mock.MagicMock()}):
    import worker

RATE = worker.SAMPLE_RATE


class Card(worker.Transcriber):
    """Each "word" is a second of audio; fails like a card that holds `capacity` rows."""

    def __init__(self, max_rows, capacity):
        self.max_rows, self.capacity, self.calls = max_rows, capacity, []

    def _generate(self, audios):
        size = sum(map(worker.rows, audios))
        self.calls.append(size)
        if size > self.capacity:
            raise RuntimeError("CUDA out of memory. Tried to allocate 6.48 GiB")
        return [
            (" ".join(str(int(a[i])) for i in range(0, len(a), RATE)),
             [{"text": str(int(a[i])), "start": i / RATE, "end": (i + 1) / RATE} for i in range(0, len(a), RATE)])
            for a in audios
        ]


def recording(seconds):
    return np.repeat(np.arange(seconds, dtype=np.float32), RATE)


class WorkerTest(unittest.TestCase):
    def words(self, card, *seconds):
        return card.batch([(i, recording(s)) for i, s in enumerate(seconds)])

    def test_a_long_file_is_spread_over_calls_that_fit(self):
        card = Card(max_rows=24, capacity=24)
        result, = self.words(card, 7200)
        self.assertLessEqual(max(card.calls), 24)
        self.assertGreater(len(card.calls), 9)
        segments = result["transcription"]["segments"]
        self.assertEqual(result["duration"], 7200)
        self.assertGreater(segments[-1]["end"], 7198)
        starts = [s["start"] for s in segments]
        self.assertEqual(starts, sorted(starts))

    def test_out_of_memory_lowers_the_size_and_loses_nothing(self):
        for capacity in (12, 3, 1):  # below a piece's 10 rows, pieces are halved
            card = Card(max_rows=64, capacity=capacity)
            long, short = self.words(card, 1000, 20)
            for seconds, result in ((1000, long), (20, short)):
                words = [int(w) for w in result["transcription"]["text"].split()]
                self.assertLessEqual(set(range(seconds)) - set(words), set())
                self.assertEqual(words, sorted(words))
            self.assertLessEqual(card.max_rows, max(1, 2 * capacity))

    def test_a_card_too_small_for_one_row_reports_it(self):
        with self.assertRaisesRegex(RuntimeError, "not enough GPU memory"):
            self.words(Card(max_rows=4, capacity=0), 100)

    def test_only_a_fault_of_the_file_itself_is_final(self):
        http = lambda code: worker.urllib.error.HTTPError("https://x", code, "", {}, None)
        failures = {http(404): False, worker.BrokenFile("ffmpeg: Invalid data"): False, http(403): True, http(503): True,
                    MemoryError(): True, TimeoutError(): True, worker.subprocess.TimeoutExpired("ffmpeg", 600): True}
        for error, retry in failures.items():
            with mock.patch.object(worker, "decode", side_effect=error):
                self.assertEqual(worker.fetch({"id": 1, "url": "https://x"})[2]["retry"], retry, repr(error))

    def test_inverted_channels_do_not_cancel_out(self):
        left = (np.sin(np.arange(RATE)) * 20000).astype(np.int16)
        self.assertGreater(worker.rms(worker.mono(np.stack([left, -left], axis=1))), 0.3)
        same = worker.mono(np.stack([left, left], axis=1))
        np.testing.assert_allclose(same, left / 32768, atol=1e-4)


if __name__ == "__main__":
    unittest.main()
