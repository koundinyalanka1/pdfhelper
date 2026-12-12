#!/usr/bin/env python3
"""Build and verify DocHelper on the current desktop OS. Requires Python 3.9+."""
import argparse
import ctypes
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tarfile
import zipfile

from check_android_native import ENGINES, ROOT, dart_symbols, sha256


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


def build(target, arch):
    flutter = shutil.which('flutter')
    if not flutter:
        raise SystemExit('Put the Flutter SDK on PATH first.')
    run(flutter, 'pub', 'get')
    if target == 'macos':
        run('bash', 'scripts/build_libs.sh', 'macos', '--with-pdf')
    run(flutter, 'build', target, '--release', '--no-pub')
    base = ROOT / 'build' / target
    if target == 'macos':
        return base / 'Build/Products/Release/DocHelper.app'
    if target == 'windows':
        return base / arch / 'runner/Release'
    return base / arch / 'release/bundle'


def verify(bundle, target):
    exe, pattern = {
        'macos': ('Contents/MacOS/DocHelper', 'Contents/Frameworks/lib{}_ffi.dylib'),
        'windows': ('pdfhelper.exe', '{}_ffi.dll'),
        'linux': ('pdfhelper', 'lib/lib{}_ffi.so'),
    }[target]
    if not (bundle / exe).is_file():
        raise SystemExit(f'Missing executable {bundle / exe}')
    if target == 'macos':
        run('codesign', '--verify', '--deep', '--strict', bundle)
    total = 0
    for engine in ENGINES:
        path = bundle / pattern.format(engine)
        if not path.is_file() or not path.resolve().is_relative_to(bundle):
            raise SystemExit(f'Missing bundled engine {path}')
        if target == 'macos':
            run('lipo', path, '-verify_arch', 'arm64', 'x86_64')
        bindings = ROOT / f'packages/flutter_{engine}_core/lib/src/bindings.dart'
        names = dart_symbols(bindings, engine)
        if not names:
            raise SystemExit(f'No Dart symbols found in {bindings}')
        try:
            lib = ctypes.CDLL(str(path))
        except OSError as error:
            raise SystemExit(f'Cannot load {path}: {error}') from error
        missing = sorted(name for name in names if not hasattr(lib, name))
        if missing:
            raise SystemExit(f'{path} lacks {missing}')
        total += len(names)
        print(f'{path.name}   {len(names)} symbols')
    print(f'Checked {total} Dart bindings in {len(ENGINES)} engines in {bundle}')


def package(bundle, target, arch, directory):
    if directory.is_relative_to(bundle):
        raise SystemExit('Choose a package directory outside the app bundle.')
    directory.mkdir(parents=True, exist_ok=True)
    if target == 'macos':
        archive = directory / 'DocHelper-macos.zip'
        run('ditto', '-c', '-k', '--keepParent', bundle, archive)
    elif target == 'windows':
        archive = directory / f'DocHelper-windows-{arch}.zip'
        with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as output:
            for file in sorted(bundle.rglob('*')):
                if file.is_file() and file.suffix.lower() != '.pdb':
                    output.write(file, Path('DocHelper') / file.relative_to(bundle))
    else:
        archive = directory / f'DocHelper-linux-{arch}.tar.gz'
        with tarfile.open(archive, 'w:gz', compresslevel=6) as output:
            output.add(bundle, arcname='DocHelper')
    print(f'{sha256(archive)}  {archive}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check-only', type=Path, metavar='BUNDLE',
                        help='Verify an existing native release instead of building it')
    parser.add_argument('--package-dir', type=Path, metavar='DIR',
                        help='Archive the verified bundle and print its SHA-256')
    args = parser.parse_args()
    target = {'darwin': 'macos', 'win32': 'windows', 'linux': 'linux'}.get(sys.platform)
    arch = {'x86_64': 'x64', 'amd64': 'x64', 'arm64': 'arm64',
            'aarch64': 'arm64'}.get(platform.machine().lower())
    if not target or not arch:
        parser.error('Use a native 64-bit macOS, Windows or Linux build host.')
    bundle = (args.check_only or build(target, arch)).resolve()
    verify(bundle, target)
    if args.package_dir:
        package(bundle, target, arch, args.package_dir.resolve())


if __name__ == '__main__':
    main()
