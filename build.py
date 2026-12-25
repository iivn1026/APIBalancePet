"""Build on Windows for an EXE, or on macOS for an app and portable ZIP."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
import os
import plistlib
import platform
import tempfile

TARGETS = {
    'pet': ('APIBalancePet', 'balance_pet.py', ['avatar.png;.']),
    'tray': ('APIBalanceTray', 'tray_bar.py', []),
}
VERSION = '2.0.0'


def mac_icon(source):
    """A padded Dock tile, with an undistorted head-and-shoulders portrait."""
    from PIL import Image, ImageDraw
    canvas = Image.new('RGBA', (512, 512))
    tile = Image.new('RGBA', (416, 416), '#EEEAF8')
    mask = Image.new('L', tile.size)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 415, 415), radius=92, fill=255)
    tile.putalpha(mask)
    canvas.alpha_composite(tile, (48, 48))
    portrait = source.convert('RGBA')
    side = min(portrait.width, portrait.height)
    left = (portrait.width-side)//2
    portrait = portrait.crop((left, 0, left+side, side))
    portrait = portrait.resize((352, 352), Image.Resampling.LANCZOS)
    canvas.alpha_composite(portrait, (80, 80))
    return canvas


def build_windows(name, entry, extra, root, dist, work):
    cmd = [sys.executable, '-m', 'PyInstaller', '--noconfirm', '--clean',
           '--onefile', '--windowed', '--name', name, '--icon', 'pet.ico']
    for item in extra:
        cmd += ['--add-data', item]
    cmd += ['--distpath', str(dist), '--workpath', str(work), '--specpath', '.', entry]
    subprocess.run(cmd, cwd=root, check=True)
    return dist / f'{name}.exe'


def build_macos(root, dist, work, dmg_requested):
    from PIL import Image
    icon = work / 'pet.icns'
    with Image.open(root / 'avatar.png') as source:
        artwork = mac_icon(source)
        artwork.save(work / 'pet-icon-preview.png')
        artwork.save(icon, format='ICNS')
    command = [
        sys.executable, '-m', 'PyInstaller', '--noconfirm', '--clean',
        '--onedir', '--windowed', '--name', 'APIBalancePet',
        '--icon', str(icon), '--add-data', str(root / 'avatar.png') + ':.',
        '--distpath', str(dist), '--workpath', str(work),
        '--specpath', str(work),
    ]
    # The bundled Python runtime loads this trust policy in SSLContext.__new__.
    # Include it beside ssl.py so frozen HTTPS retains the runtime policy.
    import ssl
    trust_policy = Path(ssl.__file__).with_name('codex-rejected-cas.pem')
    if trust_policy.is_file():
        command += ['--add-data', str(trust_policy) + ':.']
    command += ['--osx-bundle-identifier', 'com.iivn.apibalancepet',
                '--hidden-import', 'keyring.backends.macOS',
                'mac_pet.py']
    subprocess.run(command, cwd=root, check=True,
                   env=dict(os.environ, PYINSTALLER_CONFIG_DIR=str(work / 'cache')))
    app = dist / 'APIBalancePet.app'
    plist_path = app / 'Contents' / 'Info.plist'
    plist = plistlib.loads(plist_path.read_bytes())
    plist.update(LSUIElement=True, CFBundleShortVersionString=VERSION,
                 CFBundleVersion=VERSION, NSHighResolutionCapable=True)
    plist_path.write_bytes(plistlib.dumps(plist))
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(app)], check=True)
    zip_path = dist / ('APIBalancePet-macOS-' + platform.machine() + '.zip')
    if zip_path.exists():
        zip_path.unlink()
    subprocess.run(['/usr/bin/ditto', '-c', '-k', '--sequesterRsrc', '--keepParent',
                    str(app), str(zip_path)], check=True)
    artifacts = [zip_path]
    if dmg_requested:
        dmg = dist / ('APIBalancePet-v' + VERSION + '-macOS-' + platform.machine() + '.dmg')
        with tempfile.TemporaryDirectory(prefix='dmg-', dir=work) as folder:
            stage = Path(folder)
            subprocess.run(['/usr/bin/ditto', str(app), str(stage / app.name)], check=True)
            (stage / 'Applications').symlink_to('/Applications')
            (stage / 'LICENSE.txt').write_text((root / 'LICENSE').read_text(), encoding='utf-8')
            (stage / '安装说明.txt').write_text(
                'APIBalancePet ' + VERSION + ' 菜单栏版\n\n将应用拖入 Applications 后启动。'
                '点击屏幕右上角的钱包图标查看余额，在“管理连接”中添加多个 API 地址和密钥。'
                '\n本应用常驻菜单栏，不显示 Dock 图标或桌面角色。'
                '\n适用 macOS 14+，架构：' + platform.machine() +
                '\n未做 Apple Developer ID 签名或公证。\n', encoding='utf-8')
            subprocess.run(['/usr/bin/hdiutil', 'create', '-volname', 'APIBalancePet',
                            '-srcfolder', str(stage), '-ov', '-format', 'UDZO', str(dmg)], check=True)
        artifacts.append(dmg)
    return artifacts


def main():
    if sys.platform not in ('win32', 'darwin'):
        raise SystemExit('Build on Windows or macOS.')
    parser = argparse.ArgumentParser()
    parser.add_argument('--dist-dir', default='dist')
    parser.add_argument('--work-dir', default='build')
    parser.add_argument('--dmg', action='store_true', help='Also create a macOS drag-to-install DMG')
    parser.add_argument('--app', choices=('pet', 'tray', 'all'), default=None,
                        help='Windows only; macOS always builds the menu bar edition')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    dist = Path(args.dist_dir).resolve()
    work = Path(args.work_dir).resolve()
    dist.mkdir(parents=True, exist_ok=True)
    work.mkdir(parents=True, exist_ok=True)
    mac = sys.platform == 'darwin'
    if mac:
        if args.app not in (None, 'pet'):
            raise SystemExit('macOS builds the menu bar edition only; drop --app.')
        artifacts = build_macos(root, dist, work, args.dmg)
    else:
        apps = ['pet', 'tray'] if args.app in (None, 'all') else [args.app]
        artifacts = [build_windows(*TARGETS[app], root, dist, work) for app in apps]
    lines = [f'{hashlib.sha256(item.read_bytes()).hexdigest()}  {item.name}' for item in artifacts]
    (dist / 'SHA256SUMS.txt').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    for item in artifacts:
        print('Built:', item)


if __name__ == '__main__':
    main()
