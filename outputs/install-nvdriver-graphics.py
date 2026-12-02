"""Install a separate test entry in the existing Limine configuration."""
import ctypes
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import fcntl

here = Path(__file__).resolve().parent
work = here.parent / 'work'
config = Path('/boot/limine.conf')
base = Path('/usr/local/lib/nvdriver-lts-graphics')
unit = Path('/etc/systemd/system/nvdriver-graphics.service')
link = unit.parent / 'multi-user.target.wants' / unit.name
title = '/CachyOS — nvdriver graphics'
unit_data = """[Unit]
Description=Test nvdriver with NVIDIA display companions on the RTX 3070
ConditionKernelCommandLine=nvdriver_graphics=1
After=systemd-udev-trigger.service
Before=display-manager.service

[Service]
Type=oneshot
ExecStart=/usr/local/lib/nvdriver-lts-graphics/start
RemainAfterExit=yes
StandardOutput=journal+console
StandardError=journal+console
"""
files = {
    'nvidia_rs.ko': (here/'nvidia_rs-lts-classlist.ko', '25087e5ca5f18bc275d9a38e71ab1507f657474c41fae038ead449fd5011d45e'),
    'nvidia_rs_modeset_bridge.ko': (here/'nvidia_rs_modeset_bridge-lts.ko', '3dd6ea9ab375353e8c4a83a5e8dd07ae80b7882d3eb81666268890e640933b74'),
    'nvidia_rs_uvm_bridge.ko': (work/'nvdriver/kernel-open/uvm_bridge/nvidia_rs_uvm_bridge.ko', '8c7e0a658a372d485f04b6e53a5fef27762aad579d2822e891b3ce554791ebc6'),
    'kms-probe': (work/'nvdriver-offscreen/kms-probe','cb3578dccb479665d1a1651a07fdeb2bea7dcb05c8c86e20675cd9bf770ebf89'),
    'gl-probe': (work/'nvdriver-offscreen/gl-probe','866bd9fd5134e9feb7ecf0b664cb961a3287f644ff9073185c7c0c045f6fd359'),
    'vulkan-probe': (work/'nvdriver-offscreen/probe', '2d933686cf7622381d860ce333c361fbc34f8343419b0b25dd084c9619ab1afc'),
    'vert.spv': (work/'nvdriver-offscreen/vert.spv', 'c4ea361517f7f354d27dc56b0c2c8fbcb5d4f090857c550350a68945f55e500b'),
    'frag.spv': (work/'nvdriver-offscreen/frag.spv', '0864b7239f064010f2c495b174bf1fe49762bc582738ff37349350b3447a30ee'),
    'rmapi-trace.so': (work/'nvdriver-offscreen/rmapi-trace.so', 'c75a0265acdcf9c5d8c87afd5b99b01c8ebe8ddfa87304cfe8a228b482f8017c'),
    'start': (here/'start-nvdriver-graphics.sh','681da754b3ee59d396becc48f9c8e5f39c682f956be69143d5ed047b43ba65ef'),
}

def entry(original):
    text = original.decode()
    blocks = re.findall(r'^/CachyOS — nvdriver[ \t]*\n((?:(?:[ \t]+[^\n]*|)\n?)*)',text,re.M)
    if len(blocks) != 1:
        raise ValueError('Ожидается одна исходная запись CachyOS — nvdriver')
    lines = blocks[0].strip('\n').splitlines()
    cmd = [i for i,line in enumerate(lines) if line.strip().startswith('cmdline:')]
    if len(cmd) != 1: raise ValueError('Неоднозначный cmdline')
    i = cmd[0]
    args = lines[i].split()
    keys = [a for a in args if a.startswith('module_blacklist=')]
    if len(keys) != 1 or args.count('nvdriver_lts_test=1') != 1:
        raise ValueError('Неизвестные параметры тестовой загрузки')
    deny = keys[0].split('=')[1].split(',')
    if not {'nvidia','nvidia_uvm','nvidia_modeset','nvidia_drm'} <= set(deny):
        raise ValueError('Неожиданный список модулей')
    args[args.index(keys[0])] = 'module_blacklist=' + ','.join(x for x in deny if x not in ('nvidia_modeset','nvidia_drm'))
    args[args.index('nvdriver_lts_test=1')] = 'nvdriver_graphics=1'
    lines[i] = '    '+' '.join(args)
    return ('\n'+title+'\n'+'\n'.join(lines)+'\n').encode()

def stage(directory):
    lines = []
    for name, (src, digest) in files.items():
        dest = directory / name
        shutil.copyfile(src, dest)
        if hashlib.sha256(dest.read_bytes()).hexdigest() != digest:
            raise ValueError(name)
        dest.chmod(0o644 if name.endswith(('.ko', '.so', '.spv')) else 0o755)
        lines.append(f'{digest}  {name}\n')
    (directory/'SHA256SUMS').write_text(''.join(lines))

def upgrade():
    if Path('/sys/module/nvidia_rs').exists():
        raise RuntimeError('Для обновления выбери обычный CachyOS.')
    subprocess.run(['sha256sum','-c','SHA256SUMS'],cwd=base,check=True)
    with tempfile.TemporaryDirectory(dir=base.parent, prefix='.nvdriver-graphics-') as name:
        staged = Path(name)
        stage(staged)
        if (base/'SHA256SUMS').read_bytes() == (staged/'SHA256SUMS').read_bytes():
            print('Актуальная версия уже установлена.')
            return
        shutil.copy2(base/'limine.conf.before', staged/'limine.conf.before')
        staged.chmod(0o755)
        subprocess.run(['sync','-f',name],check=True)
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.renameat2(-100, os.fsencode(staged), -100, os.fsencode(base), 2):
            raise OSError(ctypes.get_errno(), 'renameat2')
        subprocess.run(['sync','-f',str(base)],check=True)
    print('Обновлён существующий пункт CachyOS — nvdriver graphics.')

def install():
    if os.geteuid(): os.execvp('sudo',['sudo','--','python3','-I',str(Path(__file__).resolve())])
    lock = os.open('/boot', os.O_RDONLY)
    fcntl.flock(lock, fcntl.LOCK_EX)
    original = config.read_bytes()
    extra = entry(original)
    if title.encode() in original:
        if extra in original and link.is_symlink() and link.resolve() == unit and unit.read_text()==unit_data:
            upgrade()
            return
        raise ValueError('Конфликт с существующим графическим пунктом')
    if any(os.path.lexists(p) for p in (base,unit,link)): raise ValueError('Конфликт установочных путей')
    published = False
    created = []
    try:
        base.mkdir(); created.append(base)
        stage(base)
        (base/'limine.conf.before').write_bytes(original)
        with unit.open('x') as f:
            created.append(unit)
            f.write(unit_data)
        link.symlink_to(unit); created.append(link)
        subprocess.run(['systemctl','daemon-reload'],check=True)
        subprocess.run(['sync','-f',str(base)],check=True)
        subprocess.run(['sync','-f',str(unit)],check=True)
        with tempfile.NamedTemporaryFile(dir=config.parent,delete=False) as f:
            tmp=Path(f.name); created.append(tmp)
            f.write(original+extra); f.flush(); os.fsync(f.fileno())
        if config.read_bytes()!=original: raise ValueError('Limine был изменён во время установки')
        os.replace(tmp,config); published=True
        subprocess.run(['sync','-f','/boot'],check=True)
        if config.read_bytes()!=original+extra: raise IOError('Ошибка проверки записи Limine')
        print('Готово. При следующей загрузке выбирай CachyOS — nvdriver graphics.')
    finally:
        if not published:
            for path in reversed(created):
                if path == base: shutil.rmtree(base)
                else: path.unlink(missing_ok=True)

if __name__=='__main__': install()
