#!/bin/bash
# Run with bash tests/s3-notifications.sh. No Docker, network or root required.
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Stop before dependency installation and command dispatch.
awk '/^if ! command -v jq / { found=1; exit } { print } END { exit !found }' backup-restore.sh > "$tmp/functions"
source "$tmp/functions"
trap 'rm -rf -- "$tmp"' EXIT
trap 'echo "Failed at line $LINENO: $BASH_COMMAND" >&2' ERR

INSTALL_DIR="$tmp"
CONFIG_FILE="$tmp/config.env"
LOG_DIR="$tmp/logs"
BACKUP_DIR="$tmp/backups"
RUN_LOCK_FILE="$tmp/lock"
STORAGE_CACHE="$tmp/usage"
TRANSLATIONS_DIR="$PWD/translations"
REMNALABS_ROOT_DIR="$tmp/panel"
mkdir "$BACKUP_DIR" "$REMNALABS_ROOT_DIR"
RW_PLAIN_UI=1 reject="" tg_status=200
BOT_TOKEN=test CHAT_ID=123 DB_USER=postgres
UPLOAD_METHOD=s3 S3_BUCKET=one S3_ACCESS_KEY=access S3_SECRET_KEY=secret
S3_2_BUCKET=two S3_2_ACCESS_KEY=access S3_2_SECRET_KEY=secret
S3_2_NAME="two_[test]*"
RETAIN_BACKUPS_UNIT=count RETAIN_BACKUPS_VALUE=1

clear() { :; }
sleep() { :; }
docker() { return 1; }
check_update_status() { :; }
get_remnawave_version() { echo 1.0; }
get_rwp_shop_version() { :; }
create_panel_db_dump() { echo 'dump complete' | gzip > "$1"; }
_s3_measure_usage() { echo 1073741824; }
cleanup_s3_old_backups() { echo "${1:-1}" >> "$tmp/rotated"; }
aws() {
    [[ "$2" == cp ]] || return 0
    echo "$4" >> "$tmp/uploads"
    if [[ "$4" == "s3://$reject/"* ]] || [[ "$reject" == all ]]; then
        echo 'AccessDenied: private-diagnostics' >&2
        return 1
    fi
    if [[ "$reject" == once && $(wc -l < "$tmp/uploads") == 1 ]]; then return 1; fi
    return 0
}
_tg_curl() {
    printf '%s\n' "$*" >> "$tmp/messages"
    printf '{}\n%s' "${tg_status:-200}"
}

for LANG_CODE in en ru; do
    load_language "$LANG_CODE"
    save_config > /dev/null
    sed -i '/^S3_BACKUP_NOTIFY_MODE=/d' "$CONFIG_FILE"
    load_or_create_config > /dev/null
    [[ "$S3_BACKUP_NOTIFY_MODE" == all ]]
    for value in '' invalid; do
        sed -i '/^S3_BACKUP_NOTIFY_MODE=/d' "$CONFIG_FILE"
        echo "S3_BACKUP_NOTIFY_MODE=$value" >> "$CONFIG_FILE"
        load_or_create_config > "$tmp/load"
        [[ "$S3_BACKUP_NOTIFY_MODE" == all ]]
    done
    grep -Fq "$(t cfg_s3_notify_invalid)" "$tmp/load"
    settings_telegram <<< $'6\n2\n\n0' > "$tmp/menu"
    grep -Fq "$(t st_tg_s3_errors_only)" "$tmp/menu"
    S3_BACKUP_NOTIFY_MODE=all
    load_or_create_config > /dev/null
    [[ "$S3_BACKUP_NOTIFY_MODE" == errors_only ]]
    settings_telegram <<< $'6\n0\n5\n\n0' > /dev/null
    grep -Fq "$(t st_tg_test_msg_text)" "$tmp/messages"
    [[ "$S3_BACKUP_NOTIFY_MODE" == errors_only ]]
    settings_telegram <<< $'6\n1\n\n0' > /dev/null
    [[ "$S3_BACKUP_NOTIFY_MODE" == all ]]
    echo "OK: $LANG_CODE config, menu, cancel and test message"
done

run_backup() {
    local expected="$1" rotated="$2"
    : > "$tmp/messages"
    : > "$tmp/uploads"
    : > "$tmp/rotated"
    touch -d yesterday "$BACKUP_DIR/remnawave_backup_old.tar.gz"
    save_config > /dev/null
    load_or_create_config > /dev/null
    create_backup > "$tmp/output"
    wait
    [[ ! -e "$BACKUP_DIR/remnawave_backup_old.tar.gz" ]]
    [[ "$(paste -sd, "$tmp/rotated")" == "$rotated" ]]
    if [[ "$expected" == silent ]]; then
        [[ ! -s "$tmp/messages" ]]
    else
        local calls=1
        [[ "$tg_status" == 503 ]] && calls=3
        [[ $(grep -c '/sendMessage\|/sendDocument' "$tmp/messages") == "$calls" ]]
        grep -Fq "$expected" "$tmp/messages"
        if grep -Fq 'private-diagnostics' "$tmp/messages"; then exit 1; fi
    fi
    echo "OK: $S3_BACKUP_NOTIFY_MODE, $expected, cleanup [${rotated}]"
}

run_backup 'backup\_success' 1
S3_BACKUP_NOTIFY_MODE=errors_only
run_backup silent 1
grep -Fq "$(t bk_s3_ok) $BACKUP_FILE_FINAL" "$LOG_DIR/backup.log"
S3_COUNT=2
S3_BACKUP_NOTIFY_MODE=all
run_backup 'backup\_success' 1,2
S3_BACKUP_NOTIFY_MODE=errors_only
run_backup silent 1,2
reject=once
run_backup silent 1,2
[[ $(wc -l < "$tmp/uploads") == 3 ]]
reject=two
for S3_BACKUP_NOTIFY_MODE in all errors_only; do
    run_backup '#backup_warning' 1
    grep -Fq "❌ $S3_2_NAME" "$tmp/messages"
    grep -Fq 'AccessDenied' "$tmp/messages"
    grep -Fq '✅ S3 #1' "$tmp/messages"
done
reject=all
run_backup '#backup_error' ''
tg_status=503
run_backup '#backup_error' ''
tg_status=200
reject=''
S3_2_SECRET_KEY=''
run_backup '#backup_warning' 1
grep -Fq "$(t cfg_s3_incomplete)" "$tmp/messages"
S3_BUCKET=''
run_backup '#backup_error' ''
[[ ! -s "$tmp/uploads" ]]
S3_2_SECRET_KEY=secret
run_backup '#backup_warning' 2
S3_BUCKET=one S3_2_LIMIT_GB=1
run_backup '#backup_warning' 2,1
grep -Fq "$(t s3_limit_short)" "$tmp/messages"
S3_2_LIMIT_GB='' BOT_BACKUP_ENABLED=true BOT_BACKUP_SELECTED=unknown
run_backup '#backup_warning' 1,2
grep -Fq "$(t cbot_skipped_tg)" "$tmp/messages"
EXTRA_PATHS="$tmp/missing_1|$tmp/missing_2|$tmp/missing_3|$tmp/missing_4|$tmp/missing_5|$tmp/missing_6"
run_backup '#backup_warning' 1,2
grep -Fq "$(t cbot_skipped_tg)" "$tmp/messages"
grep -Fq "$(t bk_s3_skipped) (6)" "$tmp/messages"
[[ $(grep -c 'missing_' "$tmp/messages") == 5 ]]
BOT_BACKUP_ENABLED=false EXTRA_PATHS="$tmp/missing"
tg_status=503
run_backup '#backup_warning' 1,2
grep -Fq "$(t bk_s3_notify_fail)" "$LOG_DIR/error.log"
tg_status=200 BOT_TOKEN=''
run_backup silent 1,2
grep -Fq "$(t bk_s3_warning)" "$tmp/output"
BOT_TOKEN=test EXTRA_PATHS='' UPLOAD_METHOD=telegram
run_backup '/sendDocument' ''
[[ ! -s "$tmp/uploads" ]]
UPLOAD_METHOD=s3
create_panel_db_dump() { return 7; }
: > "$tmp/messages"
rc=0
( create_backup ) > /dev/null || rc=$?
[[ "$rc" == 7 && ! -s "$tmp/uploads" ]]
grep -Fq "$(t bk_dump_err)" "$tmp/messages"
echo "OK: database error before upload"
