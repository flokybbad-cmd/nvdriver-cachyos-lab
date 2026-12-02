import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path.cwd()
with tempfile.TemporaryDirectory(dir=root/'work') as temp:
    fixture = Path(temp)
    boot = fixture/'boot'
    boot.mkdir()
    archived = root/'work/limine-install-check'
    shutil.copytree(archived, boot, dirs_exist_ok=True)
    original = (boot/'limine.conf').read_bytes()
    (fixture/'bin').mkdir()
    (fixture/'system/multi-user.target.wants').mkdir(parents=True)
    source = (root/'outputs/install-nvdriver-lts.sh').read_text()
    start = source.index('if (( EUID != 0 )); then')
    end = source.index('\nfi', start)+3
    source = source[:start]+source[end:]
    source = source.replace('source_dir="$here/../work/nvdriver-lts-stage"', f'source_dir="{root}/work/nvdriver-lts-stage"')
    source = source.replace('&& -d /.snapshots/26/snapshot', '')
    source = source.replace('/usr/local/lib/nvdriver-lts', str(fixture/'installed'))
    source = source.replace('/usr/local/bin/nvdriver-check', str(fixture/'bin/nvdriver-check'))
    source = source.replace('/etc/systemd/system', str(fixture/'system'))
    source = source.replace('boot=/boot', f'boot="{boot}"')
    source = source.replace('[[ "$(findmnt -n -o TARGET -T "$boot")" == "$boot" ]] || fail \'/boot не смонтирован.\'', 'true')
    source = source.replace('systemd-analyze verify "$unit"', 'true').replace('systemctl daemon-reload', 'true')
    script = fixture/'installer.sh'
    script.write_text(source)
    def run(*options, good=True, env=None):
        result = subprocess.run(['bash',script,*options],capture_output=True,text=True,env=env)
        if good != (result.returncode == 0):
            raise AssertionError(result.stdout + result.stderr)
        return result
    run()
    config = (boot/'limine.conf').read_bytes()
    assert config.startswith(original)
    targets = [fixture/'bin/nvdriver-check',fixture/'installed/load',fixture/'system/nvdriver-lts.service']
    saved = [file.read_bytes() for file in targets]
    assert all(saved)
    for file in targets:
        file.write_bytes(b'')
    run('--repair')
    assert [file.read_bytes() for file in targets] == saved
    assert (boot/'limine.conf').read_bytes() == config
    run('--repair')
    targets[0].write_text('foreign content\n')
    result = run('--repair',good=False)
    assert 'отличается от исходника' in result.stderr
    assert targets[0].read_text() == 'foreign content\n'
    print('Fresh install, three empty files repaired, idempotent repair and foreign file refusal: OK')
