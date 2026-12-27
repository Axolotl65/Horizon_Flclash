"""Probe Flutter's Windows x64 release AOT stages without building a bundle."""

import argparse
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory


def windows_features(data: bytes) -> str:
    """Inspect the Dart full-AOT header, not application strings mentioning Windows."""
    if not data.startswith(b"\x7fELF\x02\x01") or data[16:20] != b"\x03\x00\x3e\x00":
        raise ValueError("expected a little-endian x86-64 ELF shared object")
    # Dart runtime/vm/snapshot.h: magic, size excluding magic, kind (kFullAOT).
    for match in re.finditer(b"\xf5\xf5\xdc\xdc", data):
        offset = match.start()
        if offset + 52 > len(data):
            continue
        length, kind = struct.unpack_from("<qq", data, offset + 4)
        end = offset + 4 + length
        if kind != 2 or end > len(data):
            continue
        version = data[offset + 20 : offset + 52]
        if not re.fullmatch(rb"[0-9a-f]{32}", version):
            continue
        stop = data.find(b"\0", offset + 52, end)
        if stop == -1:
            continue
        features = data[offset + 52 : stop].decode("ascii")
        if not features.startswith("product ") or " x64 windows " not in features:
            raise ValueError(f"incompatible Dart snapshot: {features}")
        return f"{version.decode('ascii')} {features}"
    raise ValueError("missing or truncated Dart full-AOT header")


def probe(sdk: Path, app: Path | None, generator: Path | None, work: Path,
          kernel_out: Path | None = None, tag: str | None = None):
    cache = sdk / "bin/cache"
    version = json.loads((cache / "flutter.version.json").read_text())
    print(f"Flutter {version['frameworkVersion']}, Dart {version['dartSdkVersion']}, "
          f"engine {version['engineRevision']}", flush=True)
    dart = cache / "dart-sdk/bin"
    patched = cache / "artifacts/engine/common/flutter_patched_sdk_product"
    kernel = work / "app.dill"
    args = [
        dart / "dartaotruntime", dart / "snapshots/frontend_server_aot.dart.snapshot",
        "--sdk-root", f"{patched}/", "--target=flutter", "--no-print-incremental-dependencies",
        "-Ddart.vm.profile=false", "-Ddart.vm.product=true",
        "--delete-tostring-package-uri=dart:ui", "--delete-tostring-package-uri=package:flutter",
        "--aot", "--tfa", "--target-os", "windows", "--output-dill", kernel,
    ]
    if tag:
        args.extend(["-DAPP_ENV=stable", f"-DRELEASE_TAG={tag}"])
    if app:
        entry = app / "lib/main.dart"
        args.extend(["--packages", app / ".dart_tool/package_config.json"])
    else:
        entry = work / "main.dart"
        entry.write_text(
            "import 'dart:io'; import 'dart:ui';\n"
            "void main() { print(Platform.isWindows ? 'probe_win' : 'probe_other');"
            " print(PlatformDispatcher.instance.locale); }\n"
        )
    result = subprocess.run([*args, entry], stdout=subprocess.PIPE, text=True)
    if result.returncode:
        print(result.stdout, file=sys.stderr)
        raise ValueError(f"frontend server failed ({result.returncode})")
    print(f"Windows target kernel: {kernel.stat().st_size} bytes", flush=True)
    if kernel_out:
        import shutil
        shutil.copyfile(kernel, kernel_out)
    if generator is None:
        print("Kernel only. Snapshot generation was not requested.")
        return
    snapshot = work / "app.so"
    result = subprocess.run([
        generator, "--deterministic", "--snapshot_kind=app-aot-elf",
        f"--elf={snapshot}", "--strip", kernel,
    ])
    if result.returncode:
        raise ValueError(f"gen_snapshot failed ({result.returncode})")
    data = snapshot.read_bytes()
    if not app:
        if b"probe_win" not in data or b"probe_other" in data:
            raise ValueError("expected only the Windows branch of the minimal example")
        print("Minimal example retained the Windows branch.", flush=True)
    print("Snapshot target check only:", windows_features(data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter-root", type=Path, required=True)
    parser.add_argument("--app", type=Path, help="Flutter checkout with resolved packages")
    parser.add_argument("--gen-snapshot", type=Path, help="trusted host executable to test")
    parser.add_argument("--kernel-out", type=Path, help="keep experimental Windows kernel")
    parser.add_argument("--tag", help="release tag for Dart defines")
    options = parser.parse_args()
    try:
        with TemporaryDirectory() as temp:
            probe(options.flutter_root.resolve(), options.app and options.app.resolve(),
                  options.gen_snapshot and options.gen_snapshot.resolve(), Path(temp),
                  options.kernel_out, options.tag)
    except (OSError, ValueError) as error:
        sys.exit(f"AOT probe failed: {error}")
