"""Inspect only the pinned Horizon .13 Inno Setup archive, entirely in memory."""

import argparse
from hashlib import sha256
import json
import lzma
from pathlib import Path
import re
import struct
import subprocess
import sys
from zipfile import ZipFile
from zlib import crc32

from probe_aot import windows_features


REVISION = "b1228842fad33c4d7123a8a77cf583f419dd2457"
INSTALLER = "FlClash-0.9.5-horizon.13-windows-amd64-setup.exe"
DIGEST = "90a5edd0513b007a2dd014308a5443ff8e9f59d542d1d2a2f7b31951fbaf5a56"
ENGINE = "4d35714800b9266b6693a58e1225ecd7e9e45ed7"
LOCATION = struct.Struct("<iiqqqq32sQIIb")
ROOT = Path(__file__).resolve().parents[2]


def check(ok, what):
    if not ok:
        raise ValueError(what)


def unpack_lzma(data):
    check(data[0] == 0x5D, "unexpected LZMA properties")
    return lzma.decompress(data[5:], format=lzma.FORMAT_RAW, filters=[
        {"id": lzma.FILTER_LZMA1, "dict_size": int.from_bytes(data[1:5], "little")}
    ])


def read_block(data, pos):
    checksum, size, compressed = struct.unpack_from("<IQB", data, pos)
    check(crc32(data[pos + 4:pos + 13]) == checksum and compressed == 1,
          "invalid metadata header")
    start = pos + 13
    end = start + size
    payload = bytearray()
    for part in range(start, end, 4100):
        chunk = data[part + 4:min(part + 4100, end)]
        check(crc32(chunk) == struct.unpack_from("<I", data, part)[0], "bad chunk CRC")
        payload.extend(chunk)
    return unpack_lzma(payload), end


def restore_calls(data):
    # Inno Setup 6.7's optional compression filter resets every 64 KiB.
    result = bytearray(data)
    for base in range(0, len(data), 65536):
        block = data[base:base + 65536]
        for match in re.finditer(rb"[\xe8\xe9].{4}", block, re.DOTALL):
            if match[0][4] not in (0, 255):
                continue
            end = base + match.end()
            relative = (int.from_bytes(match[0][1:4], "little") - end) & 0xffffff
            result[end - 4:end - 1] = relative.to_bytes(3, "little")
            if relative & 0x800000:
                result[end - 1] ^= 255
    return bytes(result)


def verified_files(setup, manifest):
    records = [a for a in manifest["artifacts"] if a["os"] == "windows"]
    check(len(records) == 1 and records[0]["name"] == INSTALLER and
          records[0]["commit"] == REVISION and records[0]["arch"] == "amd64" and
          records[0]["version"] == "0.9.5-horizon.13" and records[0]["form"] == "setup" and
          records[0]["size"] == len(setup) == 44102386 and
          records[0]["sha256"] == sha256(setup).hexdigest() == DIGEST, "not the pinned .13 setup")

    # Offsets below are specific to the byte-identical .13 release, not a general installer parser.
    header = setup.rindex(b"Inno Setup Setup Data (6.7.0)")
    metadata, pos = read_block(setup, header + 64 + 53)
    locations, _ = read_block(setup, pos)
    payload = unpack_lzma(setup[setup.index(b"zlb\x1a") + 4:header])
    paths = {}
    for m in re.finditer(rb"\{\x00a\x00p\x00p\x00\}\x00\\\x00(?:[\x20-\x7e]\x00)+", metadata):
        path = m[0].decode("utf-16le").removeprefix("{app}\\")
        if path.startswith("\\"):  # Installer actions also mention the executables.
            continue
        index = struct.unpack_from("<i", metadata, m.end() + 109)[0]
        check(index not in paths, "duplicate file index")
        paths[index] = path.replace("\\", "/")
    check(len(paths) == len(locations) // LOCATION.size == 59, "incomplete path table")
    result = {}
    for i, entry in enumerate(LOCATION.iter_unpack(locations)):
        _, _, _, offset, length, _, digest, _, _, _, flags = entry
        name = paths[i]
        data = payload[offset:offset + length]
        check(flags in (0x10, 0x14), "unexpected compression flags")
        if flags & 4:
            data = restore_calls(data)
        check(sha256(data).digest() == digest, f"file digest mismatch: {name}")
        result[name] = data
    return result


def inspect(folder, llvm, candidate=None):
    files = verified_files((folder / "setup.bin").read_bytes(),
                           json.loads((folder / "manifest.json").read_bytes()))
    print(f"Verified {len(files)} archive files from {REVISION}")
    for archive, member, key in [("windows-x64-flutter.zip", "flutter_windows.dll", "flutter_windows.dll"),
                                 ("artifacts.zip", "icudtl.dat", "data/icudtl.dat")]:
        with ZipFile(folder / archive) as sdk:
            check(files[key] == sdk.read(member), f"{member} differs from supplied SDK")
        print(member, sha256(files[key]).hexdigest())
    check(files["EnableLoopback.exe"] == (ROOT / "windows/EnableLoopback.exe").read_bytes(),
          "different EnableLoopback")
    baseline = windows_features(files["data/app.so"])
    print("AOT:", baseline)
    if candidate:
        check(windows_features(candidate.read_bytes()) == baseline,
              "candidate snapshot differs from .13 VM version or features")
        print("Candidate VM version and features match .13 (runtime loading not tested)")
    assets = json.loads(files["data/flutter_assets/NativeAssetsManifest.json"])["native-assets"]["windows_x64"]
    check({entry[1] for entry in assets.values()} == {"rust_api.dll", "sqlite3.dll"} and
          all(entry[0] == "absolute" and entry[1] in files for entry in assets.values()),
          "different native assets")
    core_hash = sha256(files["FlClashCore.exe"]).hexdigest()
    check(core_hash == json.loads(files["manifest.json"])["coreSha256"] and
          core_hash.encode() in files["FlClashHelperService.exe"], "Core/Helper digest mismatch")
    print("Core, manifest and Helper digest:", core_hash)
    print("Native assets:", assets)

    cmake = (ROOT / "windows/flutter/generated_plugins.cmake").read_text()
    plugins = re.search(r"list\(APPEND FLUTTER_PLUGIN_LIST([^)]*)\)", cmake)[1].split()
    registrant = (ROOT / "windows/flutter/generated_plugin_registrant.cc").read_text()
    registrars = set(re.findall(r"(\w+RegisterWithRegistrar)\(", registrant))
    dlls = {plugin + "_plugin.dll" for plugin in plugins}
    check(dlls == {p for p in files if p.endswith("_plugin.dll")}, "plugin DLLs differ from CMake")
    check("dartjni.dll" in files and re.search(r"FLUTTER_FFI_PLUGIN_LIST\s+jni\s*\)", cmake),
          "unexpected FFI plugin configuration")
    exported = set()
    for name, data in files.items():
        if not name.endswith((".dll", ".exe")):
            continue
        info = subprocess.run([llvm, "--coff-imports", "--coff-exports", "-"], input=data,
                              stdout=subprocess.PIPE, check=True).stdout.decode()
        arch = re.search(r"^Arch: (.+)$", info, re.M)[1]
        check(arch == ("i386" if name == "EnableLoopback.exe" else "x86_64"), f"wrong CPU: {name}")
        key = "FileVersion\0".encode("utf-16le")
        version = re.search(key + rb"(?:\x00\x00)?((?:[\x20-\x7e]\x00)+)", data)
        label = version[1].decode("utf-16le") if version else "-"
        print(name, len(data), arch, label, sha256(data).hexdigest())
        if name == "FlClash.exe":
            check(label == "0.9.5+2026122010", "unexpected Runner version")
            imports = set(re.findall(r"^Import \{\n  Name: (.+)$", info, re.M))
            check(dlls | {"flutter_windows.dll"} <= imports, "missing Runner import")
            check(set(re.findall(r"Symbol: (\w+RegisterWithRegistrar)", info)) == registrars,
                  "Runner registrar imports differ from source")
        if name in dlls:
            exported.update(re.findall(r"Name: (\w+RegisterWithRegistrar)", info))
        if name == "EnableLoopback.exe":
            check("Symbol: _CorExeMain" in info, "expected managed assembly")
    check(exported == registrars, "registrar exports differ from source")
    print("Verified plugin registrars:", ", ".join(sorted(registrars)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help=f"setup.bin, manifest.json and two SDK ZIPs for {ENGINE}")
    parser.add_argument("--llvm-readobj", default="llvm-readobj")
    parser.add_argument("--candidate-aot", type=Path, help="compare a cross-built app.so with the .13 runtime")
    args = parser.parse_args()
    try:
        inspect(args.folder, args.llvm_readobj, args.candidate_aot)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Native inventory failed: {exc}")
