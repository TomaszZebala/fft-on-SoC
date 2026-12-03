#!/usr/bin/env bash
# deploy_sd.sh -- kopiuje BOOT.BIN, image.ub i boot.scr na partycje FAT karty SD.
#
#   Linux/deploy_sd.sh [-u] [punkt_montowania]
#     punkt_montowania  domyslnie $ZAMPF_SD albo /media/$USER/BOOT
#     -u                odmontuj karte po skopiowaniu
#
# Rootfs jest w image.ub (INITRD), wiec wystarcza jedna partycja FAT32.
# Inne pliki na karcie nie sa usuwane.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
IMG=${ZAMPF_PLNX:-$HERE/fft_plnx}/images/linux
UMOUNT=0
[ "${1:-}" = "-u" ] && { UMOUNT=1; shift; }
SD=${1:-${ZAMPF_SD:-/media/$USER/BOOT}}
FILES="BOOT.BIN image.ub boot.scr"

mountpoint -q "$SD" || { echo "$SD nie jest zamontowane (udisksctl mount -b /dev/mmcblkXp1)" >&2; exit 1; }
for f in $FILES; do
    [ -f "$IMG/$f" ] || { echo "brak $IMG/$f -- uruchom Linux/build.sh" >&2; exit 1; }
done

echo ">>> $IMG -> $SD"
for f in $FILES; do cp "$IMG/$f" "$SD/"; done
sync

for f in $FILES; do
    a=$(md5sum < "$IMG/$f"); b=$(md5sum < "$SD/$f")
    [ "$a" = "$b" ] && echo "  OK  $f" || { echo "  ROZNE $f" >&2; exit 1; }
done

if [ $UMOUNT = 1 ]; then
    umount "$SD" && echo ">>> odmontowano $SD"
fi
