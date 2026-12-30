import errno
import io
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch

snapshot_kfd = runpy.run_path(sys.argv.pop(1))["snapshot_kfd"]


class KfdSnapshotTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.topology = Path(temporary.name)
        self.generation = self.topology / "generation_id"
        self.generation.write_text("1\n")
        self.first = self.add_gpu(1, 120001)

    def add_gpu(self, number, target):
        node = self.topology / "nodes" / str(number)
        node.mkdir(parents=True)
        identity = node / "gpu_id"
        identity.write_text(f"{number}\n")
        (node / "properties").write_text(f"gfx_target_version {target}\n")
        return identity

    def test_only_read_eperm_excludes_the_node(self):
        denied = self.add_gpu(2, 110000)
        for at_open, code, complete in (
            (False, errno.EPERM, True),
            (True, errno.EPERM, False),
            (False, errno.EACCES, False),
            (False, errno.EIO, False),
        ):
            with self.subTest(at_open=at_open, errno=code):
                original_open = Path.open

                class FailedRead(io.BytesIO):
                    def readline(self, *args):
                        raise OSError(code, "KFD read failed")

                def open_node(path, *args, **kwargs):
                    if path != denied:
                        return original_open(path, *args, **kwargs)
                    if at_open:
                        raise OSError(code, "KFD open failed")
                    return FailedRead()

                with patch.object(Path, "open", open_node):
                    self.assertEqual(snapshot_kfd(self.topology), (["gfx1201"], complete))

    def capture_during(self, change):
        original_open = Path.open

        def open_node(path, *args, **kwargs):
            if path == self.first:
                change()
            return original_open(path, *args, **kwargs)

        with patch.object(Path, "open", open_node):
            return snapshot_kfd(self.topology)

    def test_generation_change_invalidates_the_snapshot(self):
        result = self.capture_during(lambda: self.generation.write_text("2\n"))
        self.assertEqual(result, (["gfx1201"], False))
        self.assertEqual(snapshot_kfd(self.topology), (["gfx1201"], True))

    def test_inventory_change_invalidates_the_snapshot(self):
        result = self.capture_during(lambda: self.add_gpu(2, 110000))
        self.assertEqual(result, (["gfx1201"], False))
        self.assertEqual(snapshot_kfd(self.topology), (["gfx1201", "gfx1100"], True))


if __name__ == "__main__":
    unittest.main()
