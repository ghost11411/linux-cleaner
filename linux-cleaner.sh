#!/bin/bash
# linux-cleaner: shows what can be cleaned on Kali, Debian and Ubuntu,
# asks Y or N, cleans it, then reports what passed and what failed.

set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

# Optional folder to treat as "/", for example a mounted disk image or the tests.
# The apt, dpkg and journal commands do not use it.
ROOT=${CLEANER_ROOT:-}
LOG_DAYS=7
TMP_DAYS=7
PREVIEW_LINES=10

QUICK=(trash thumbnails apt_cache tmp)
STANDARD=("${QUICK[@]}" packages old_configs)
DEEP=("${STANDARD[@]}" journal old_logs crash)

declare -A LABEL=(
    [trash]="Trash of every user"
    [thumbnails]="Thumbnail cache"
    [apt_cache]="APT package cache"
    [tmp]="Old temporary files"
    [packages]="Unused packages"
    [old_configs]="Leftover config of removed packages"
    [journal]="System journal older than $LOG_DAYS days"
    [old_logs]="Rotated logs"
    [crash]="Crash reports"
)
declare -A COUNT SIZE ITEMS SCAN_ERROR

RED="" GREEN="" YELLOW="" BOLD="" RESET=""
if [ -t 1 ]; then
    RED=$'\033[0;31m' GREEN=$'\033[0;32m' YELLOW=$'\033[1;33m' BOLD=$'\033[1m' RESET=$'\033[0m'
fi

usage() {
    cat <<HELP
Usage: sudo bash linux-cleaner.sh [mode] [options]

Modes (with no mode, a menu is shown):
  --quick       trash, thumbnails, APT cache, old temporary files
  --standard    quick, plus unused packages and leftover package config
  --deep        standard, plus old journal entries, rotated logs, crash reports
  --custom      choose each item yourself

Options:
  --dry-run     show what would be cleaned, then stop
  --tmp-days N  clean temporary files untouched for N days (default $TMP_DAYS)
  --verbose     list every item instead of the first $PREVIEW_LINES
  --help        show this help
HELP
}

die() { # exit code, message
    echo "${RED}Error: $2${RESET}" >&2
    exit "$1"
}

ask() { # question; succeeds on yes, and treats end of input as no
    local answer
    while true; do
        printf '%s [Y/N] ' "$1"
        read -r answer || { echo; return 1; }
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no) return 1 ;;
            *) echo "Please type Y or N." ;;
        esac
    done
}

human() { numfmt --to=iec --suffix=B "$1"; }

# Prints $2 inside each home folder. A folder reached through a link is left out,
# so a user cannot point their trash at someone else's files.
in_homes() {
    local home real
    for home in "$ROOT"/home/* "$ROOT/root"; do
        [ -d "$home/$1" ] || continue
        real=$(realpath -- "$home") || continue
        [ "$(realpath -- "$home/$1")" = "$real/$1" ] && printf '%s\0' "$home/$1"
    done
}

# Runs find on the files a task covers. The preview and the cleaning both use
# this, so they always follow the same rules.
find_files() { # task, find action...
    local task=$1 dirs=() filter=()
    shift
    case "$task" in
        trash)
            mapfile -d '' -t dirs < <(in_homes .local/share/Trash/files
                in_homes .local/share/Trash/info
                in_homes .local/share/Trash/expunged) ;;
        thumbnails)
            mapfile -d '' -t dirs < <(in_homes .cache/thumbnails)
            filter=(-type f) ;;
        apt_cache)
            dirs=("$ROOT/var/cache/apt/archives")
            filter=(-type f -name '*.deb') ;;
        tmp)
            dirs=("$ROOT/tmp" "$ROOT/var/tmp")
            # The changed time also has to be old: a file copied in today can
            # carry an old modified date.
            filter=(-type f ! -path '*/systemd-private-*' ! -path '*/snap-private-tmp/*'
                ! -newermt "$TMP_DAYS days ago" ! -newerat "$TMP_DAYS days ago"
                ! -newerct "$TMP_DAYS days ago") ;;
        journal)
            dirs=("$ROOT/var/log/journal")
            filter=(-type f -name '*@*' ! -newermt "$LOG_DAYS days ago") ;;
        old_logs)
            dirs=("$ROOT/var/log")
            filter=(-type f ! -path '*/log/journal/*' ! -path '*/log/installer/*'
                '(' -name '*.gz' -o -name '*.xz' -o -name '*.old' -o -name '*.[0-9]' ')') ;;
        crash)
            dirs=("$ROOT/var/crash" "$ROOT/var/lib/systemd/coredump")
            filter=(-type f) ;;
    esac
    local dir existing=()
    for dir in "${dirs[@]}"; do
        [ -d "$dir" ] && existing+=("$dir")
    done
    [ ${#existing[@]} -eq 0 ] && return 0
    find "${existing[@]}" -ignore_readdir_race -mindepth 1 -xdev "${filter[@]}" "$@"
}

leftover_configs() {
    # shellcheck disable=SC2016  # dpkg-query fills these in, not bash
    dpkg-query -W -f='${db:Status-Abbrev}\t${binary:Package}\n' | awk '$1 == "rc" { print $2 }'
}

# Fills COUNT, SIZE and ITEMS for a task, or SCAN_ERROR if it cannot be checked.
scan() {
    local task=$1 out kb
    COUNT[$task]=0 SIZE[$task]=0 ITEMS[$task]=""
    case "$task" in
        packages)
            if ! out=$(apt-get -s autoremove 2>&1); then
                SCAN_ERROR[$task]=$(tail -n 1 <<< "$out")
                return
            fi
            ITEMS[$task]=$(awk '$1 == "Remv" { print $2 }' <<< "$out")
            if [ -n "${ITEMS[$task]}" ]; then
                # shellcheck disable=SC2016,SC2086  # one argument per package
                kb=$(dpkg-query -W -f='${Installed-Size}\n' ${ITEMS[$task]} 2>/dev/null |
                    awk '{ s += $1 } END { printf "%.0f", s }')
                SIZE[$task]=$((kb * 1024))
            fi ;;
        old_configs)
            if ! out=$(set -o pipefail; leftover_configs 2>&1); then
                SCAN_ERROR[$task]="could not read the package list"
                return
            fi
            ITEMS[$task]=$out ;;
        *)
            out=$(find_files "$task" -printf '%s\t%p\n' 2>/dev/null | tr '\001-\010\013-\037\177' '?')
            SIZE[$task]=$(awk -F '\t' '{ s += $1 } END { printf "%.0f", s }' <<< "$out")
            ITEMS[$task]=$(cut -f 2- <<< "$out") ;;
    esac
    [ -n "${ITEMS[$task]}" ] && COUNT[$task]=$(wc -l <<< "${ITEMS[$task]}")
}

show() {
    local task=$1 count=${COUNT[$1]} limit=$PREVIEW_LINES
    echo "${BOLD}${LABEL[$task]}${RESET}: $count item(s), $(human "${SIZE[$task]}")"
    [ "$VERBOSE" = yes ] && limit=$count
    head -n "$limit" <<< "${ITEMS[$task]}" | sed 's/^/    /'
    [ "$count" -gt "$limit" ] && echo "    ... and $((count - limit)) more (--verbose lists them all)"
    echo
}

clean() {
    local packages
    case "$1" in
        apt_cache) apt-get clean ;;
        packages) apt-get -y autoremove ;;
        old_configs)
            mapfile -t packages <<< "${ITEMS[$1]}"
            dpkg --purge "${packages[@]}" ;;
        journal) journalctl --vacuum-time="${LOG_DAYS}d" ;;
        *) find_files "$1" -delete ;;
    esac
}

menu() {
    local choice
    echo "1) Quick     trash, thumbnails, APT cache, old temporary files"
    echo "2) Standard  quick, plus unused packages and leftover package config"
    echo "3) Deep      standard, plus old journal entries, rotated logs, crash reports"
    echo "4) Custom    choose each item yourself"
    echo "Q) Quit"
    while true; do
        printf 'Choose a mode: '
        read -r choice || { echo; exit 0; }
        case "${choice,,}" in
            1) MODE=quick; return ;;
            2) MODE=standard; return ;;
            3) MODE=deep; return ;;
            4) MODE=custom; return ;;
            q) exit 0 ;;
            *) echo "Please type 1, 2, 3, 4 or Q." ;;
        esac
    done
}

MODE="" DRY_RUN=no VERBOSE=no
while [ $# -gt 0 ]; do
    case "$1" in
        --quick|--standard|--deep|--custom) MODE=${1#--} ;;
        --dry-run) DRY_RUN=yes ;;
        --verbose) VERBOSE=yes ;;
        --tmp-days)
            [[ ${2:-} =~ ^[0-9]{1,4}$ ]] || die 2 "--tmp-days needs a whole number of days."
            TMP_DAYS=$2
            shift ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; die 2 "unknown option: $1" ;;
    esac
    shift
done

[ "$(id -u)" -eq 0 ] || die 1 "this needs root. Run: sudo bash linux-cleaner.sh"
[ -e "$ROOT/etc/debian_version" ] || die 1 "this only supports Kali, Debian, Ubuntu and similar systems."

echo "${BOLD}Linux Cleaner by Ghost${RESET}"
echo
[ -n "$MODE" ] || menu

case "$MODE" in
    quick) tasks=("${QUICK[@]}") ;;
    standard) tasks=("${STANDARD[@]}") ;;
    *) tasks=("${DEEP[@]}") ;;
esac

echo "Checking what can be cleaned..."
echo
selected=() results=() total=0 passed=0 failed=0
for task in "${tasks[@]}"; do
    scan "$task"
    if [ -n "${SCAN_ERROR[$task]:-}" ]; then
        results+=("${RED}FAILED${RESET}  ${LABEL[$task]}: could not check it: ${SCAN_ERROR[$task]}")
        failed=$((failed + 1))
    elif [ "${COUNT[$task]}" -eq 0 ]; then
        results+=("CLEAN   ${LABEL[$task]}: nothing to clean")
    else
        show "$task"
        if [ "$MODE" = custom ] && [ "$DRY_RUN" = no ] && ! ask "Include ${LABEL[$task]}?"; then
            results+=("${YELLOW}SKIPPED${RESET} ${LABEL[$task]}: you chose N")
            continue
        fi
        selected+=("$task")
        total=$((total + SIZE[$task]))
    fi
done

if [ ${#selected[@]} -eq 0 ]; then
    echo "Nothing to clean."
elif [ "$DRY_RUN" = yes ]; then
    echo "Dry run: up to $(human "$total") could be freed. Nothing was changed."
elif ! ask "${YELLOW}Permanently delete ${#selected[@]} selected group(s) (about $(human "$total"))?${RESET}"; then
    echo "Cancelled. Nothing was changed."
    exit 0
else
    echo
    freed=0 step=0
    for task in "${selected[@]}"; do
        step=$((step + 1))
        echo "[$step/${#selected[@]}] Cleaning ${LABEL[$task]}..."
        if output=$(clean "$task" 2>&1); then
            passed=$((passed + 1))
            freed=$((freed + SIZE[$task]))
            results+=("${GREEN}PASSED${RESET}  ${LABEL[$task]}: ${COUNT[$task]} item(s), $(human "${SIZE[$task]}")")
        else
            failed=$((failed + 1))
            reason=$(grep -v '^[[:space:]]*$' <<< "$output" | tail -n 1)
            results+=("${RED}FAILED${RESET}  ${LABEL[$task]}: ${reason:-no reason was given}")
        fi
    done
fi

echo
echo "${BOLD}Summary${RESET}"
printf '  %s\n' "${results[@]}"
echo
if [ "$passed" -gt 0 ] || [ "$failed" -gt 0 ]; then
    echo "$passed passed, $failed failed. About $(human "${freed:-0}") freed."
fi
[ "$failed" -eq 0 ]
