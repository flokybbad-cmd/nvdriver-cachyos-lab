#!/usr/bin/env bash
set -euo pipefail
umask 022

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source_dir="$here/../work/nvdriver-lts-stage"
release=6.18.65-1-cachyos-lts

if (( EUID != 0 )); then
    exec sudo -- /usr/bin/bash "$here/install-nvdriver-lts.sh" "$@"
fi

case "${1:-}" in
    "") repair=0 ;;
    --repair) repair=1 ;;
    *) echo "Использование: $0 [--repair]" >&2; exit 2 ;;
esac
(( $# <= 1 )) || exit 2

boot=/boot
config="$boot/limine.conf"
boot_dir="$boot/nvdriver-lts"
install_dir=/usr/local/lib/nvdriver-lts
check=/usr/local/bin/nvdriver-check
unit=/etc/systemd/system/nvdriver-lts.service
link=/etc/systemd/system/multi-user.target.wants/nvdriver-lts.service
backup=/home/puregothory/nvdriver-rollback-ih2fGyQM
fail() { printf '%s\n' "$*" >&2; exit 1; }

[[ "$(findmnt -n -o TARGET -T "$boot")" == "$boot" ]] || fail '/boot не смонтирован.'
[[ -f "$config" && -d "/usr/lib/modules/$release" ]] || fail 'Не найдены Limine или ожидаемое ядро LTS.'
[[ "$(cat "$backup/snapper-root-snapshot.txt")" == 26 && -s "$backup/boot.tar" && -d /.snapshots/26/snapshot ]] ||
    fail 'Не найдена подтверждённая точка отката №26.'
for flag in /sys/firmware/efi/efivars/SecureBoot-*; do
    [[ -e "$flag" ]] || continue
    [[ "$(od -An -tu1 -j4 -N1 "$flag" | tr -d '[:space:]')" == 0 ]] ||
        fail 'Включён Secure Boot. Сначала нужна проверка подписей модуля и конфигурации Limine.'
done
if (( ! repair )); then
    for path in "$boot_dir" "$install_dir" "$check" "$unit" "$link"; do
        [[ ! -e "$path" && ! -L "$path" ]] || fail "Уже существует $path. Для исправления используйте --repair."
    done
fi

cd -- "$source_dir"
sha256sum -c SHA256SUMS
for firmware in nvidia-rs/580.178.04/gv100.fw nvidia/580.178.04/gsp_ga10x.bin; do
    cmp -- "firmware/$firmware" "/usr/lib/firmware/$firmware"
done
[[ "$(modinfo -F vermagic modules/nvidia_rs.ko)" == "$release "* ]] || fail 'Модуль собран для другого ядра.'
[[ -z "$(modinfo -F alias modules/nvidia_rs.ko)" ]] || fail 'Модуль объявляет автоматическую привязку устройств.'
[[ "$(modinfo -k "$release" -F version nvidia)" == 580.196.07 ]] || fail 'Версия штатного модуля LTS изменилась.'
[[ "$(pacman -Q nvidia-580xx-utils)" == 'nvidia-580xx-utils 580.196.07-'* ]] || fail 'Версия пользовательских библиотек изменилась.'
for library in libcuda.so.1 libnvidia-ml.so.1; do
    [[ "$(readlink -f "/usr/lib/$library")" == "/usr/lib/${library%.1}.580.196.07" ]] ||
        fail "Неожиданная версия $library."
done

temp=$(mktemp -d)
new_config=
pending_publish=
created_boot=0
created_install=0
created_check=0
created_unit=0
created_link=0
committed=0
cleanup() {
    status=$?
    trap - EXIT
    if (( ! committed )); then
        if (( created_link )); then rm -f -- "$link"; fi
        if (( created_unit )); then rm -f -- "$unit"; fi
        if (( created_check )); then rm -f -- "$check"; fi
        if (( created_install )); then rm -rf -- "$install_dir"; fi
        if (( created_boot )); then rm -rf -- "$boot_dir"; fi
    fi
    if [[ -n "$new_config" ]]; then rm -f -- "$new_config"; fi
    if [[ -n "$pending_publish" ]]; then rm -f -- "$pending_publish"; fi
    rm -rf -- "$temp"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

same_file() {
    [[ -s "$1" && -f "$2" && -s "$2" && ! -L "$2" ]] ||
        fail "Отсутствует или пуст файл $2."
    cmp -s -- "$1" "$2" || fail "Содержимое $2 отличается от исходника."
}
publish() {
    test -s "$1" || fail "Пустой исходник $1."
    pending_publish=$(mktemp "$(dirname -- "$2")/.nvdriver-publish.XXXXXXXX")
    cat -- "$1" > "$pending_publish"
    chmod "$3" "$pending_publish"
    same_file "$1" "$pending_publish"
    mv -fT -- "$pending_publish" "$2"
    pending_publish=
    same_file "$1" "$2"
}
verify_runtime() {
    same_file modules/nvidia_rs.ko "$install_dir/nvidia_rs.ko"
    same_file tools/rmapi_namespace_launcher.py "$install_dir/rmapi_namespace_launcher.py"
    same_file tools/cuda_p2p_cyclic_read_stress "$install_dir/cuda_p2p_cyclic_read_stress"
    same_file "$temp/nvdriver-check" "$check"
    same_file "$temp/load" "$install_dir/load"
    same_file "$temp/nvdriver-lts.service" "$unit"
    for executable in "$check" "$install_dir/load" "$install_dir/rmapi_namespace_launcher.py" "$install_dir/cuda_p2p_cyclic_read_stress"; do
        [[ -x "$executable" ]] || fail "Файл не исполняемый: $executable."
    done
    [[ -L "$link" && "$(readlink -- "$link")" == "$unit" ]] || fail 'Некорректная ссылка активации службы.'
    bash -n "$check"
    bash -n "$install_dir/load"
    python3 "$install_dir/rmapi_namespace_launcher.py" --self-check
    systemd-analyze verify "$unit"
}

cat > "$temp/nvdriver-check" <<'RUN'
#!/usr/bin/env bash
set -euo pipefail
if [[ ! -d /sys/module/nvidia_rs ]]; then
    echo 'nvdriver не загружен. Проверьте systemctl status nvdriver-lts.' >&2
    exit 1
fi
base=/usr/local/lib/nvdriver-lts
launcher=(python3 "$base/rmapi_namespace_launcher.py"
    --gpu-node 0=/dev/nvidia-rs-rmapi-gpu0
    --gpu-node 1=/dev/nvidia-rs-rmapi-gpu1
    --bdf 0=0000:04:00.0 --bdf 1=0000:09:00.0)
case "${1:-}" in
    '') exec timeout 30s "${launcher[@]}" -- /usr/bin/nvidia-smi -L ;;
    p2p) exec timeout 45s "${launcher[@]}" -- "$base/cuda_p2p_cyclic_read_stress" ;;
    *) echo 'Использование: sudo nvdriver-check [p2p]' >&2; exit 2 ;;
esac
RUN
cat > "$temp/load" <<'LOAD'
#!/usr/bin/env bash
set -euo pipefail
[[ "$(uname -r)" == 6.18.65-1-cachyos-lts ]]
for module in nvidia nvidia_drm nvidia_modeset nvidia_uvm nouveau nova_core nova_drm; do
    [[ ! -d "/sys/module/$module" ]] || { echo "Конфликт: загружен $module" >&2; exit 1; }
done
for gpu in 0000:04:00.0 0000:09:00.0; do
    [[ -d "/sys/bus/pci/devices/$gpu" && ! -L "/sys/bus/pci/devices/$gpu/driver" ]] ||
        { echo "GPU $gpu отсутствует или занят" >&2; exit 1; }
done
/usr/bin/insmod /usr/local/lib/nvdriver-lts/nvidia_rs.ko \
    pci_target=0000:04:00.0,0000:09:00.0 runtime_engines=1 gsp_abi=580 \
    driver_version=580.196.07 v100_hbm_ndiv=0 v100_p0_gpc_ndiv=0
for gpu in 0000:04:00.0 0000:09:00.0; do
    [[ "$(basename "$(readlink "/sys/bus/pci/devices/$gpu/driver")")" == nvidia_rs ]] ||
        { echo "nvdriver не привязался к $gpu" >&2; exit 1; }
done
LOAD
cat > "$temp/nvdriver-lts.service" <<'UNIT'
[Unit]
Description=Load nvdriver for the dedicated CachyOS LTS entry
ConditionKernelCommandLine=nvdriver_lts_test=1

[Service]
Type=oneshot
ExecStart=/usr/local/lib/nvdriver-lts/load
RemainAfterExit=yes
UNIT

for script in "$temp/nvdriver-check" "$temp/load"; do
    test -s "$script"
    bash -n "$script"
done
test -s "$temp/nvdriver-lts.service"

if (( repair )); then
    [[ -d "$boot_dir" && -d "$install_dir" && ! -L "$install_dir" ]] || fail 'Установка для исправления не найдена.'
    same_file modules/nvidia_rs.ko "$install_dir/nvidia_rs.ko"
    same_file tools/rmapi_namespace_launcher.py "$install_dir/rmapi_namespace_launcher.py"
    same_file tools/cuda_p2p_cyclic_read_stress "$install_dir/cuda_p2p_cyclic_read_stress"
    [[ -L "$link" && "$(readlink -- "$link")" == "$unit" ]] || fail 'Ссылка активации службы отличается от ожидаемой.'
    python3 - "$config" "$boot_dir" <<'REPAIR_BOOT'
import hashlib
import re
import sys
from pathlib import Path

config, directory = map(Path, sys.argv[1:])
lines = config.read_text().splitlines()
starts = [i for i, line in enumerate(lines) if line.strip() == "/CachyOS — nvdriver"]
if len(starts) != 1:
    sys.exit("Ожидался ровно один пункт Limine для nvdriver.")
entry = []
for line in lines[starts[0]+1:]:
    if re.match(r"^\s*/", line):
        break
    entry.append(line.strip())
cmdlines = [line for line in entry if line.startswith("cmdline: ")]
if len(cmdlines) != 1 or "nvdriver_lts_test=1" not in cmdlines[0].split():
    sys.exit("В пункте Limine отсутствует параметр запуска службы.")
for key, name in (("path", "vmlinuz"), ("module_path", "initramfs")):
    prefix = f"{key}: boot():/nvdriver-lts/{name}#"
    digests = [line[len(prefix):] for line in entry if line.startswith(prefix)]
    with (directory / name).open("rb") as image:
        if len(digests) != 1 or hashlib.file_digest(image, "blake2b").hexdigest() != digests[0]:
            sys.exit(f"Образ {name} не совпадает с записью Limine.")
REPAIR_BOOT
    lsinitcpio -l "$boot_dir/initramfs" > "$temp/initramfs-files"
    if grep -Eq '/(nvidia[^/]*|nouveau|nova_core|nova_drm)\.ko(\.[^/]*)?$' "$temp/initramfs-files"; then
        fail 'В тестовом initramfs обнаружен конфликтующий GPU-модуль.'
    fi
    for item in "$temp/nvdriver-check:$check" "$temp/load:$install_dir/load" "$temp/nvdriver-lts.service:$unit"; do
        src=${item%%:*}
        dest=${item#*:}
        if [[ -e "$dest" || -L "$dest" ]]; then
            [[ -f "$dest" && ! -L "$dest" ]] || fail "Неожиданный тип файла: $dest."
            if [[ -s "$dest" ]]; then same_file "$src" "$dest"; fi
        fi
    done
    publish "$temp/nvdriver-check" "$check" 0755
    publish "$temp/load" "$install_dir/load" 0755
    publish "$temp/nvdriver-lts.service" "$unit" 0644
    verify_runtime
    systemctl daemon-reload
    committed=1
    printf '%s\n' 'Исправлено. Скрипты, служба, образы и ссылка активации проверены. Перезагрузка не запущена.'
    exit 0
fi

cp -- "$config" "$temp/original"

python3 - "$temp/original" "$boot" "$release" > "$temp/entry" <<'PY'
import hashlib
import re
import sys
from pathlib import Path

config, boot, release = sys.argv[1:]
lines = Path(config).read_text().splitlines()
title = "CachyOS — nvdriver"
if any(re.match(r"^\s*/+\+?" + re.escape(title) + r"\s*$", line) for line in lines):
    sys.exit("Пункт nvdriver уже есть в Limine.")
entries = []
for index, line in enumerate(lines):
    if line.strip() == "//linux-cachyos-lts":
        body = []
        for item in lines[index + 1:]:
            if re.match(r"^\s*/", item):
                break
            body.append(item.strip())
        if f"comment: Kernel version: {release}" in body:
            entries.append(body)
if len(entries) != 1:
    sys.exit("Не удалось однозначно найти штатный пункт LTS.")
body = entries[0]
for key in ("protocol", "path", "module_path", "cmdline"):
    values = [line.split(": ", 1)[1] for line in body if line.startswith(key + ": ")]
    if len(values) != 1:
        sys.exit(f"В штатном пункте LTS ожидается одна строка {key}.")
    if key == "protocol" and values[0] != "linux":
        sys.exit("Неожиданный протокол LTS.")
    if key == "cmdline":
        cmdline = values[0]
        continue
    if key == "protocol":
        continue
    match = re.fullmatch(r"boot\(\):/([^#]+)#([a-fA-F0-9]{128})", values[0])
    if not match:
        sys.exit("Неподдерживаемый формат пути ядра или initramfs.")
    path, digest = match.groups()
    src = (Path(boot) / path).resolve()
    if not src.is_relative_to(Path(boot)) or not src.is_file():
        sys.exit("Образ LTS отсутствует на /boot.")
    with src.open("rb") as handle:
        if hashlib.file_digest(handle, "blake2b").hexdigest() != digest.lower():
            sys.exit(f"Неверная контрольная сумма {src}.")
    print(src)
    print(digest)
if re.search(r"(?:^|\s)(?:module_blacklist|systemd\.unit|nvdriver_lts_test)=", cmdline):
    sys.exit("В строке LTS уже есть параметры, конфликтующие с тестом.")
print(cmdline)
PY
mapfile -t entry < "$temp/entry"
(( ${#entry[@]} == 5 )) || fail 'Не удалось разобрать пункт LTS.'
lsinitcpio -l "${entry[2]}" > "$temp/initramfs-files"
if grep -Eq '/(nvidia[^/]*|nouveau|nova_core|nova_drm)\.ko(\.[^/]*)?$' "$temp/initramfs-files"; then
    fail 'Штатный LTS initramfs содержит GPU-модуль. Нужен отдельный образ без него.'
fi

mkdir -- "$boot_dir"
created_boot=1
cp -- "${entry[0]}" "$boot_dir/vmlinuz"
cp -- "${entry[2]}" "$boot_dir/initramfs"
printf '%s  %s\n' "${entry[1]}" "$boot_dir/vmlinuz" "${entry[3]}" "$boot_dir/initramfs" | b2sum -c
mkdir -- "$install_dir"
created_install=1
install -m 0644 -- modules/nvidia_rs.ko "$install_dir/"
install -m 0755 -- tools/{rmapi_namespace_launcher.py,cuda_p2p_cyclic_read_stress} "$install_dir/"
python3 "$install_dir/rmapi_namespace_launcher.py" --self-check

mkdir -p -- "$(dirname -- "$check")"
publish "$temp/nvdriver-check" "$check" 0755
created_check=1

publish "$temp/load" "$install_dir/load" 0755
publish "$temp/nvdriver-lts.service" "$unit" 0644
created_unit=1
mkdir -p -- "$(dirname -- "$link")"
ln -s -- "$unit" "$link"
created_link=1
verify_runtime

cp -- "$temp/original" "$boot_dir/limine.conf.before"
new_config=$(mktemp "$boot/.limine-nvdriver.XXXXXXXX")
cat -- "$temp/original" > "$new_config"
printf '\n/CachyOS — nvdriver\n    protocol: linux\n    path: boot():/nvdriver-lts/vmlinuz#%s\n    module_path: boot():/nvdriver-lts/initramfs#%s\n    cmdline: %s %s\n' \
    "${entry[1]}" "${entry[3]}" "${entry[4]}" \
    'systemd.unit=multi-user.target nvdriver_lts_test=1 module_blacklist=nvidia,nvidia_drm,nvidia_modeset,nvidia_uvm,nvidia_peermem,nouveau,nova_core,nova_drm' >> "$new_config"
test -s "$new_config"
same_file "$temp/original" "$boot_dir/limine.conf.before"
cmp -- "$temp/original" "$config" || fail 'Конфигурация Limine изменилась во время установки.'
sync -f "$boot"
mv -T -- "$new_config" "$config"
committed=1
sync -f "$boot"
printf '\n%s\n' 'Готово. При следующей загрузке выберите «CachyOS — nvdriver».' \
    'В текстовой консоли: sudo nvdriver-check' \
    'Проверка P2P: sudo nvdriver-check p2p' \
    'Для возврата выберите обычный linux-cachyos. Перезагрузка не запущена.'
