#!/usr/bin/env bash
set -eo pipefail
cd "$(dirname "$0")/.."
# Load functions without running the installer or CLI.
source <(sed '/^if ! command -v jq /,$d' backup-restore.sh)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
BACKUP_DIR="$work/backups"
CONFIG_FILE="$work/config"
TRANSLATIONS_DIR="$PWD/translations"
mkdir "$BACKUP_DIR" "$work/sample"
clear() { :; }
print_message() { :; }

for lang in ru en; do
    load_language "$lang"
    [[ "$(t cmp_title)" != cmp_title ]]
done
configure_compression <<< $'2\n20\n19' >/dev/null
grep -qx 'COMPRESSION_ALGORITHM="zstd"' "$CONFIG_FILE"
grep -qx 'COMPRESSION_LEVEL="19"' "$CONFIG_FILE"
configure_compression <<< $'1\n0\n9' >/dev/null
[[ $COMPRESSION_ALGORITHM == gzip && $COMPRESSION_LEVEL == 9 ]]
for bad in 0 10 -1 01 '1 2' x; do
    if _valid_compression gzip "$bad"; then exit 1; fi
done

printf '%s\n' '-- Dumped by pg_dump version 17.2' '-- PostgreSQL database dump complete' > "$work/data.sql"
dd if=/dev/urandom of="$work/sample/keep" bs=1024 count=256 status=none
tar -czf "$work/legacy.tar.gz" -C "$work/sample" keep
COMPRESSION_ALGORITHM=zstd
_extract_tar "$work/legacy.tar.gz" -C "$work" < "$work/legacy.tar.gz"
cmp "$work/keep" "$work/sample/keep"
touch "$work/sample/ignored.log"
if command -v age-keygen >/dev/null && command -v age >/dev/null; then
    age-keygen -o "$work/key" 2>/dev/null
fi
for algo in gzip zstd; do
    COMPRESSION_ALGORITHM=$algo
    ext=gz
    max=9
    if [[ $algo == zstd ]]; then ext=zst; max=19; fi
    for COMPRESSION_LEVEL in 1 "$max"; do
        _valid_compression "$algo" "$COMPRESSION_LEVEL"
        _compress < "$work/data.sql" > "$BACKUP_DIR/dump_test.sql.$ext"
        _pack_directory "$BACKUP_DIR/bot_dir_test.tar.$ext" "$work/sample"
        BACKUP_ITEMS=("dump_test.sql.$ext" "bot_dir_test.tar.$ext")
        _verify_backup_parts
    done
    archive="$BACKUP_DIR/remnawave_backup_test.tar.$ext"
    _pack_tar "$archive" -C "$BACKUP_DIR" "${BACKUP_ITEMS[@]}"
    _check_archive "$archive"
    printf '2026-01-01 12:00:00 123 %s.age\n' "${archive##*/}" | grep -Eq "$BACKUP_NAME_RE$"
    COMPRESSION_ALGORITHM=unused
    dest="$work/$ext"
    mkdir "$dest"
    _extract_tar "$archive" -C "$dest" < "$archive"
    dump=$(_find_part "$dest" 'dump_*.sql')
    [[ $(_dump_pg_version "$dump") == 17.2 ]]
    _decompress "$dump" < "$dump" | cmp - "$work/data.sql"
    tar -xf "$(_find_part "$dest" 'bot_dir_*.tar')" -C "$dest"
    cmp "$work/sample/keep" "$dest/sample/keep"
    [[ ! -f "$dest/sample/ignored.log" ]]
    if [[ -f "$work/key" ]]; then
        age -r "$(age-keygen -y "$work/key")" -o "$archive.age" "$archive"
        age -d -i "$work/key" "$archive.age" | _extract_tar "$archive.age" -C "$dest"
    else
        touch "$archive.age"
    fi
    truncate -s 8 "$BACKUP_DIR/dump_test.sql.$ext"
    if _verify_backup_parts; then exit 1; fi
done
touch "$BACKUP_DIR/remnawave_backup_test.tar.zst.partial"
[[ $(_find_backups -print | wc -l) == 4 ]]
echo 'Compression tests passed'
