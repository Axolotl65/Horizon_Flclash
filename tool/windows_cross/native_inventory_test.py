import unittest

from native_inventory import INSTALLER, REVISION, restore_calls, verified_files


class NativeInventoryTest(unittest.TestCase):
    def test_unpinned_setup_is_rejected_before_decompression(self):
        manifest = {"artifacts": [{
            "name": INSTALLER, "commit": REVISION, "os": "windows",
            "arch": "amd64", "version": "0.9.5-horizon.13", "form": "setup",
            "size": 4, "sha256": "0" * 64,
        }]}
        with self.assertRaisesRegex(ValueError, "not the pinned"):
            verified_files(b"test", manifest)

    def test_compression_filter_respects_file_and_block_offsets(self):
        prefix = b"\xe8\x08\0\0\0\xe9\x08\0\0\0"
        boundary = b"\xe8\x10\0\0"
        data = prefix.ljust(65532, b"\0") + boundary + b"\xe8\x09\0\x01\0"
        restored = restore_calls(data)
        self.assertEqual(restored[:10], b"\xe8\x03\0\0\0\xe9\xfe\xff\xff\xff")
        self.assertEqual(restored[65532:], boundary + b"\xe8\x04\0\0\0")
