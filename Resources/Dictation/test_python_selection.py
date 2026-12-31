"""Exercise the build prompts in a disposable checkout without installing Python."""
import os
from pathlib import Path
import pty
import subprocess
import tempfile
import unittest


class PythonSelectionTests(unittest.TestCase):
    def setUp(self):
        checkout = tempfile.TemporaryDirectory()
        self.addCleanup(checkout.cleanup)
        self.root = Path(checkout.name)
        tools = Path(__file__).resolve().parents[2] / "Tools"
        (self.root / "Tools").symlink_to(tools)
        self.saved = self.root / ".build/qwen-asr/python-selection"
        self.python = self.interpreter("python3", "3.14.1")
        self.other = self.interpreter("Other Python", "3.12.2")

    def interpreter(self, name, version, status=0):
        path = self.root / name
        path.write_text(f'#!/bin/sh\necho "{version} $0"\nexit {status}\n')
        path.chmod(0o755)
        return path

    def check_python(self, override="", answers=None):
        env = dict(os.environ, PATH=f"{self.root}:/usr/bin:/bin", PYTHON=str(override))
        stdin = subprocess.DEVNULL
        if answers is not None:
            terminal, stdin = pty.openpty()
            self.addCleanup(os.close, terminal)
            self.addCleanup(os.close, stdin)
            os.write(terminal, answers.encode())
        return subprocess.run(["sh", "Tools/check-qwen-python.sh"], cwd=self.root, env=env,
                              stdin=stdin, text=True, capture_output=True, timeout=5)

    def test_interactive_detection_never_requires_confirmation(self):
        run = self.check_python(answers="")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(run.stdout, f"Qwen build uses Python 3.14.1 at {self.python}\n")
        self.assertIn(str(self.python), self.saved.read_text())

    def test_explicit_override_remember_and_recover(self):
        run = self.check_python(self.other, answers="")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn(str(self.other), self.saved.read_text())
        timestamp = self.saved.stat().st_mtime_ns
        self.assertIn(str(self.other), self.check_python().stdout)
        self.assertEqual(timestamp, self.saved.stat().st_mtime_ns)
        self.other.unlink()
        self.assertIn(str(self.python), self.check_python(answers="").stdout)

    def test_unavailable_interpreter_prompts_and_accepts_path(self):
        run = self.check_python("/missing", answers=f"/also-missing\n{self.other}\n")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("Cannot use /also-missing", run.stderr)
        self.assertIn("Enter the Python executable path", run.stdout)
        self.assertIn(str(self.other), self.saved.read_text())

    def test_cancel_retry_and_noninteractive_failure(self):
        old = self.interpreter("old-python", "3.9.6", status=1)
        self.assertNotEqual(self.check_python(old, answers="q\n").returncode, 0)
        self.assertFalse(self.saved.exists())
        self.assertEqual(self.check_python(old, answers="\n").returncode, 0)
        self.assertIn(str(self.python), self.saved.read_text())
        run = self.check_python(old)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("3.9.6", run.stderr)
        self.assertIn("PYTHON=/path", run.stderr)
        self.assertIn(str(self.python), self.saved.read_text())
