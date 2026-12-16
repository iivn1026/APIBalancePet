"""Build portable Windows executables without machine-specific path literals."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys

TARGETS = {
    'pet': ('APIBalancePet', 'balance_pet.py', ['avatar.png;.']),
    'tray': ('APIBalanceTray', 'tray_bar.py', []),
}


def build(name, entry, extra, root, dist, work):
    cmd = [sys.executable, '-m', 'PyInstaller', '--noconfirm', '--clean',
           '--onefile', '--windowed', '--name', name, '--icon', 'pet.ico']
    for item in extra:
        cmd += ['--add-data', item]
    cmd += ['--distpath', str(dist), '--workpath', str(work), '--specpath', '.', entry]
    subprocess.run(cmd, cwd=root, check=True)
    return dist / f'{name}.exe'


def main():
    if sys.platform != 'win32':
        raise SystemExit('Build on Windows to produce the Windows executable.')
    parser = argparse.ArgumentParser()
    parser.add_argument('--dist-dir', default='dist')
    parser.add_argument('--work-dir', default='build')
    parser.add_argument('--app', choices=('pet', 'tray', 'all'), default='pet')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    dist = Path(args.dist_dir).resolve()
    work = Path(args.work_dir).resolve()
    dist.mkdir(parents=True, exist_ok=True)
    work.mkdir(parents=True, exist_ok=True)
    apps = ['pet', 'tray'] if args.app == 'all' else [args.app]
    lines = []
    for app in apps:
        name, entry, extra = TARGETS[app]
        exe = build(name, entry, extra, root, dist, work)
        lines.append(f'{hashlib.sha256(exe.read_bytes()).hexdigest()}  {exe.name}')
        print('Built:', exe)
    (dist / 'SHA256SUMS.txt').write_text('\n'.join(lines) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
