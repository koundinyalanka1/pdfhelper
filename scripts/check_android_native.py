#!/usr/bin/env python3
"""Verify all document engines are bundled and 64-bit ELF files support 16 KB pages.

Usage: python3 scripts/check_android_native.py path/to/app-release.aab
Add --manifest build/native-engines.json to verify the packaged Dart symbols
with the Android NDK and record revisions, tool versions and SHA-256 digests.
Also accepts APKs. APK ZIP alignment is separately checked by zipalign -c -P 16 4.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import zipfile

# Every native engine the app ships: the PDF engine and one library per
# other kind of file (see PLAN.md).
ENGINES = ('pdf', 'text', 'sheet', 'word', 'slide', 'archive')


ABIS = ('arm64-v8a', 'armeabi-v7a', 'x86_64')
ROOT = Path(__file__).resolve().parent.parent


def command(*args):
    return subprocess.check_output(args, text=True, cwd=ROOT).strip()


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def revision(repo, *paths):
    git = ('git', '-C', repo)
    return {
        'commit': command(*git, 'rev-parse', 'HEAD'),
        'modified': bool(command(*git, 'status', '--porcelain', '--', *paths)),
    }


def dart_symbols(bindings, engine):
    names = set(re.findall(rf"""['"]({engine}_[a-z0-9_]+)['"]""", bindings.read_text(encoding='utf-8')))
    names.discard(engine + '_ffi')
    return names


def inspect_engines(archive, path, failures):
    ndk = os.getenv('ANDROID_NDK_HOME') or os.getenv('ANDROID_NDK_ROOT')
    if not ndk:
        raise SystemExit('Set ANDROID_NDK_HOME to the NDK used for this build.')
    tools = Path(ndk) / 'toolchains/llvm/prebuilt'
    nm = next(tools.glob('*/bin/llvm-nm.exe' if os.name == 'nt' else '*/bin/llvm-nm'), None)
    if not nm:
        raise SystemExit(f'Cannot find llvm-nm under {tools}')
    manifest = {
        'artifact_sha256': sha256(path),
        'app': revision(ROOT, '.', ':(exclude)packages/flutter_*_core'),
        'shared_lock_sha256': sha256(ROOT / 'packages/doc_common/Cargo.lock'),
        'rustc': command('rustc', '--version'),
        'cargo': command('cargo', '--version'),
        'flutter': command('flutter', '--version'),
        'ndk': (Path(ndk) / 'source.properties').read_text().strip(),
        'engines': {},
    }
    with tempfile.TemporaryDirectory() as temp:
        library = Path(temp) / 'engine.so'
        for engine in ENGINES:
            plugin = ROOT / f'packages/flutter_{engine}_core'
            bindings = plugin / 'lib/src/bindings.dart'
            names = dart_symbols(bindings, engine)
            if not names:
                failures.append(f'No Dart symbols found for {engine}')
            entry = manifest['engines'][engine] = {
                **revision(plugin, 'rust', 'lib'),
                'lock_sha256': sha256(plugin / 'rust/Cargo.lock'),
                'bindings_sha256': sha256(bindings),
                'required_symbols': sorted(names),
                'packaged_sha256': {},
            }
            for abi in ABIS:
                suffix = f'lib/{abi}/lib{engine}_ffi.so'
                matches = [name for name in archive.namelist() if name.endswith(suffix)]
                if len(matches) != 1:
                    failures.append(f'Expected one packaged {suffix}, found {len(matches)}')
                    continue
                library.write_bytes(archive.read(matches[0]))
                symbols = command(nm, '-D', '--defined-only', library)
                missing = names - {line.split()[-1] for line in symbols.splitlines() if line.strip()}
                if missing:
                    failures.append(f'{suffix} lacks {sorted(missing)}')
                entry['packaged_sha256'][abi] = sha256(library)
    return manifest


def check(path, manifest_path=None):
    failures = []
    with zipfile.ZipFile(path) as archive:
        libraries = [name for name in archive.namelist() if name.endswith('.so')]
        for abi in ABIS:
            for engine in ENGINES:
                if not any(name.endswith(f'lib/{abi}/lib{engine}_ffi.so') for name in libraries):
                    failures.append(f'Missing {engine} engine for {abi}')
        checked = 0
        for name in libraries:
            if '/arm64-v8a/' not in name and '/x86_64/' not in name:
                continue
            data = archive.read(name)
            if data[:6] != b'\x7fELF\x02\x01':
                failures.append(f'{name}: expected a little-endian ELF64 library')
                continue
            offset = struct.unpack_from('<Q', data, 32)[0]
            entry_size, count = struct.unpack_from('<HH', data, 54)
            loads = 0
            writable = []
            relro = []
            for index in range(count):
                kind, flags, file_offset, address, _, _, memory_size, alignment = struct.unpack_from(
                    '<IIQQQQQQ', data, offset + index * entry_size)
                if kind == 1:  # PT_LOAD
                    loads += 1
                    if flags & 2:
                        writable.append((address, address + memory_size))
                    if alignment < 16384 or file_offset % 16384 != address % 16384:
                        failures.append(f'{name}: LOAD segment is not 16 KB aligned')
                if kind == 0x6474E552:
                    relro.append((address, address + memory_size))
            for start, end in relro:
                # Some SDKs end RELRO within padding before the next LOAD.
                # Rounding into unused padding is safe; rounding over mutable
                # data would make that data read-only and crash on a 16 KB OS.
                rounded_start = start // 16384 * 16384
                rounded_end = (end + 16383) // 16384 * 16384
                for load_start, load_end in writable:
                    if (max(rounded_start, load_start) < min(start, load_end) or
                            max(end, load_start) < min(rounded_end, load_end)):
                        failures.append(f'{name}: rounded RELRO overlaps writable data')
            if not loads:
                failures.append(f'{name}: no LOAD segments')
            checked += 1
        if manifest_path:
            manifest = inspect_engines(archive, path, failures)
    if failures:
        raise SystemExit('\n'.join(failures))
    if manifest_path:
        manifest_path.parent.mkdir(parents=True, exist_ok=True)
        manifest_path.write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
        count = sum(len(e['required_symbols']) for e in manifest['engines'].values())
        print(f'PASS: {count} Dart symbols per ABI. Recorded build details in {manifest_path}.')
    print(f'PASS: {len(ENGINES)} engines present for 3 ABIs; {checked} ELF64 libraries support 16 KB alignment.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('artifact')
    parser.add_argument('--manifest', type=Path)
    args = parser.parse_args()
    check(args.artifact, args.manifest)
