import struct
import unittest

from probe_aot import windows_features


def sample(target):
    elf = b"\x7fELF\x02\x01" + bytes(10) + b"\x03\x00\x3e\x00" + bytes(44)
    payload = b"0" * 32 + b"product no-asan " + target + b" compressed-pointers\0"
    return elf + struct.pack("<Iqq", 0xDCDCF5F5, 16 + len(payload), 2) + payload


class SnapshotTargetTest(unittest.TestCase):
    def test_windows_release_header(self):
        self.assertIn("x64 windows", windows_features(sample(b"x64 windows")))

    def test_wrong_target_with_windows_text_in_application(self):
        for target in (b"x64 linux", b"x64 macos", b"x64 android", b"arm64 windows"):
            with self.subTest(target=target), self.assertRaisesRegex(ValueError, "incompatible"):
                windows_features(sample(target) + b" x64 windows ")

    def test_truncated_header(self):
        with self.assertRaisesRegex(ValueError, "truncated"):
            windows_features(sample(b"x64 windows")[:-1])
