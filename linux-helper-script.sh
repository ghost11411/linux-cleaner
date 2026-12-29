#!/bin/bash
# linux-helper-script: updates, repairs and cleans Kali, Debian and Ubuntu.
# Shows what would change, asks Y or N, then reports what passed and what failed.

set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive

# Optional folder to treat as "/", for example a mounted disk image.
# The apt, dpkg and journal commands do not use it.
ROOT=${HELPER_ROOT:-}
LOG_DAYS=7
TMP_DAYS=7
PREVIEW_LINES=10

QUICK=(trash thumbnails apt_cache tmp)
STANDARD=("${QUICK[@]}" packages old_configs)
DEEP=("${STANDARD[@]}" old_kernels journal old_logs crash)
# Keep config files that were edited on this system when a package is upgraded.
KEEP_CONFIG=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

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
    [old_kernels]="Old kernels"
    [upgrade]="Updates"
    [full_upgrade]="Full upgrade"
    [repair]="Broken or half-installed packages"
)
declare -A COUNT SIZE ITEMS NOTE SCAN_ERROR

RED="" GREEN="" YELLOW="" BOLD="" RESET=""
if [ -t 1 ]; then
    RED=$'\033[0;31m' GREEN=$'\033[0;32m' YELLOW=$'\033[1;33m' BOLD=$'\033[1m' RESET=$'\033[0m'
fi

usage() {
    cat <<HELP
Usage: sudo bash linux-helper-script.sh [mode] [options]

Modes (with no mode, a menu is shown):
  --update        refresh the package lists and install updates
  --full-upgrade  same, but may also remove packages to finish the upgrade
  --old-kernels   remove old kernels, always keeping the running one and a spare
  --repair        finish interrupted installs and fix broken packages
  --quick         trash, thumbnails, APT cache, old temporary files
  --standard      quick, plus unused packages and leftover package config
  --deep          standard, plus old kernels, old journal entries, rotated logs,
                  crash reports
  --custom        choose each item yourself

Options:
  --dry-run       show what would change, then stop
  --tmp-days N    clean temporary files untouched for N days (default $TMP_DAYS)
  --verbose       list every item instead of the first $PREVIEW_LINES
  --help          show this help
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

last_error() { # output of a failed command
    local line
    line=$(grep '^E: ' <<< "$1" | tail -n 1)
    [ -n "$line" ] || line=$(grep -v '^[[:space:]]*$' <<< "$1" | tail -n 1)
    echo "${line:-no reason was given}"
}

# Prints $1 inside each home folder. A folder reached through a link is left out,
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

# Turns "apt-get -s" output into a list, with removals first.
planned_changes() {
    awk '$1 == "Remv" || $1 == "Purg" { print "REMOVE   " $2 }' <<< "$1"
    awk '$1 == "Inst" && $3 ~ /^\[/ {
             old = $3; gsub(/[][]/, "", old); new = $4; sub(/^\(/, "", new)
             print "update   " $2 " " old " -> " new }
         $1 == "Inst" && $3 !~ /^\[/ { new = $3; sub(/^\(/, "", new); print "install  " $2 " " new }' <<< "$1"
}

# Prints the release of every installed kernel, oldest first.
kernel_releases() {
    # shellcheck disable=SC2016
    dpkg-query -W -f='${db:Status-Abbrev}\t${Package}\n' |
        awk '($1 == "ii" || $1 == "hi") && $2 ~ /^linux-image-(unsigned-)?[0-9]/ && $2 !~ /-(dbg|unsigned)$/ {
            sub(/^linux-image-(unsigned-)?/, "", $2); print $2 }' | sort -uV
}

# Lists the packages of kernels that can go. Always keeps the running kernel and
# the newest one, or the newest two if the running kernel is the newest.
old_kernel_packages() {
    local running releases keep installed release kind
    running=$(uname -r)
    releases=$(set -o pipefail; kernel_releases) || { echo "could not read the package list"; return 1; }
    [ -n "$releases" ] || return 0
    if ! grep -Fxq -- "$running" <<< "$releases"; then
        echo "the running kernel $running was not installed by APT, so it is not safe to choose"
        return 1
    fi
    keep=$(tail -n 1 <<< "$releases")
    [ "$keep" = "$running" ] && keep=$(tail -n 2 <<< "$releases")
    # shellcheck disable=SC2016
    installed=$(dpkg-query -W -f='${db:Status-Abbrev}\t${Package}\n' | awk '$1 == "ii" { print $2 }')
    while read -r release; do
        grep -Fxq -- "$release" <<< "$keep"$'\n'"$running" && continue
        for kind in image image-unsigned headers modules modules-extra; do
            grep -Fx -- "linux-$kind-$release" <<< "$installed"
        done
    done <<< "$releases"
    return 0
}

scan_old_kernels() {
    local list plan extra packages kb
    if ! list=$(old_kernel_packages 2>/dev/null); then
        SCAN_ERROR[old_kernels]=$list
        return
    fi
    # In deep mode, leave out the ones the unused packages step already lists.
    [ -n "${ITEMS[packages]:-}" ] && list=$(grep -vFx -- "${ITEMS[packages]}" <<< "$list")
    [ -n "$list" ] || return
    mapfile -t packages <<< "$list"
    if ! plan=$(apt-get -s purge "${packages[@]}" 2>&1); then
        SCAN_ERROR[old_kernels]=$(tail -n 1 <<< "$plan")
        return
    fi
    extra=$(awk '$1 == "Remv" || $1 == "Purg" { sub(/:.*/, "", $2); print $2 }' <<< "$plan" |
        sort -u | grep -vFx -- "$list" | paste -sd ' ')
    if [ -n "$extra" ]; then
        SCAN_ERROR[old_kernels]="this would also remove: $extra"
        return
    fi
    ITEMS[old_kernels]=$list
    # shellcheck disable=SC2016
    kb=$(dpkg-query -W -f='${Installed-Size}\n' "${packages[@]}" 2>/dev/null |
        awk '{ s += $1 } END { printf "%.0f", s }')
    SIZE[old_kernels]=$((kb * 1024))
}

scan_upgrade() { # task, apt-get arguments...
    local task=$1 plan
    shift
    if ! plan=$(apt-get -s "$@" 2>&1); then
        SCAN_ERROR[$task]=$(tail -n 1 <<< "$plan")
        return
    fi
    ITEMS[$task]=$(planned_changes "$plan")
    NOTE[$task]=$(grep -E '^[0-9]+ upgraded, ' <<< "$plan")
    if [ "$task" = repair ]; then
        NOTE[$task]=""
        plan=$(dpkg --audit 2>&1)
        [ -n "$plan" ] && ITEMS[$task]=$(printf '%s\n' "${ITEMS[$task]}" "$plan" | grep -v '^[[:space:]]*$')
    fi
}

needs_restart() {
    local releases
    [ -e "$ROOT/var/run/reboot-required" ] && return 0
    releases=$(kernel_releases 2>/dev/null)
    grep -Fxq -- "$(uname -r)" <<< "$releases" && [ "$(tail -n 1 <<< "$releases")" != "$(uname -r)" ]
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
        upgrade) scan_upgrade "$task" upgrade --with-new-pkgs ;;
        full_upgrade) scan_upgrade "$task" full-upgrade ;;
        repair) scan_upgrade "$task" --fix-broken install ;;
        old_kernels) scan_old_kernels ;;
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

amount() { # "3 item(s)", with the size when it is known
    if [ "${SIZE[$1]}" -gt 0 ]; then
        echo "${COUNT[$1]} item(s), $(human "${SIZE[$1]}")"
    else
        echo "${COUNT[$1]} item(s)"
    fi
}

show() {
    local task=$1 count=${COUNT[$1]} limit=$PREVIEW_LINES removals
    echo "${BOLD}${LABEL[$task]}${RESET}: $(amount "$task")"
    [ -n "${NOTE[$task]:-}" ] && echo "    ${NOTE[$task]}"
    # Removals come first in the list and are never cut off.
    removals=$(grep -c '^REMOVE ' <<< "${ITEMS[$task]}")
    [ "$removals" -gt "$limit" ] && limit=$removals
    [ "$VERBOSE" = yes ] && limit=$count
    head -n "$limit" <<< "${ITEMS[$task]}" | sed 's/^/    /'
    [ "$count" -gt "$limit" ] && echo "    ... and $((count - limit)) more (--verbose lists them all)"
    echo
}

run_task() {
    local packages
    case "$1" in
        upgrade) apt-get -y "${KEEP_CONFIG[@]}" upgrade --with-new-pkgs ;;
        full_upgrade) apt-get -y "${KEEP_CONFIG[@]}" full-upgrade ;;
        repair) dpkg --configure -a && apt-get -y --fix-broken install ;;
        old_kernels)
            mapfile -t packages <<< "${ITEMS[$1]}"
            apt-get -y purge "${packages[@]}" ;;
        apt_cache) apt-get clean ;;
        packages) apt-get -y autoremove ;;
        old_configs)
            mapfile -t packages <<< "${ITEMS[$1]}"
            dpkg --purge "${packages[@]}" ;;
        journal) journalctl --vacuum-time="${LOG_DAYS}d" ;;
        *) find_files "$1" -delete ;;
    esac
}

# Runs a task and returns its output. Long package work is also shown live.
run_and_capture() {
    case "$1" in
        upgrade|full_upgrade|repair|old_kernels)
            (
                set -o pipefail
                run_task "$1" 2>&1 < /dev/null | while IFS= read -r line; do
                    printf '    %s\n' "$line" >&3
                    printf '%s\n' "$line"
                done
            ) ;;
        *) run_task "$1" 2>&1 < /dev/null ;;
    esac
}

menu() {
    local choice
    echo "Update and repair"
    echo "  1) Update          refresh the package lists and install updates"
    echo "  2) Full upgrade    same, but may also remove packages to finish"
    echo "  3) Old kernels     remove them, keeping the running one and a spare"
    echo "  4) Repair          finish interrupted installs, fix broken packages"
    echo "Clean"
    echo "  5) Quick           trash, thumbnails, APT cache, old temporary files"
    echo "  6) Standard        quick, plus unused packages and leftover config"
    echo "  7) Deep            standard, plus old kernels, logs, crash reports"
    echo "  8) Custom          choose each item yourself"
    echo "  Q) Quit"
    while true; do
        printf 'Choose a mode: '
        read -r choice || { echo; exit 0; }
        case "${choice,,}" in
            1) MODE=update; return ;;
            2) MODE=full-upgrade; return ;;
            3) MODE=old-kernels; return ;;
            4) MODE=repair; return ;;
            5) MODE=quick; return ;;
            6) MODE=standard; return ;;
            7) MODE=deep; return ;;
            8) MODE=custom; return ;;
            q) exit 0 ;;
            *) echo "Please type a number from 1 to 8, or Q." ;;
        esac
    done
}

MODE="" DRY_RUN=no VERBOSE=no
while [ $# -gt 0 ]; do
    case "$1" in
        --update|--full-upgrade|--old-kernels|--repair|--quick|--standard|--deep|--custom) MODE=${1#--} ;;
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

[ "$(id -u)" -eq 0 ] || die 1 "this needs root. Run: sudo bash linux-helper-script.sh"
[ -e "$ROOT/etc/debian_version" ] || die 1 "this only supports Kali, Debian, Ubuntu and similar systems."

echo "${BOLD}Linux Helper Script by Ghost${RESET}"
echo
[ -n "$MODE" ] || menu

case "$MODE" in
    update) tasks=(upgrade) ;;
    full-upgrade) tasks=(full_upgrade) ;;
    old-kernels) tasks=(old_kernels) ;;
    repair) tasks=(repair) ;;
    quick) tasks=("${QUICK[@]}") ;;
    standard) tasks=("${STANDARD[@]}") ;;
    *) tasks=("${DEEP[@]}") ;;
esac

empty="Nothing to clean."
question="Permanently delete the items above?"
case "$MODE" in
    update|full-upgrade) empty="Nothing to do. The system is up to date." question="Install the changes above?" ;;
    custom) question="Permanently delete the items you chose?" ;;
    repair) empty="Nothing to do. No broken packages." question="Repair the packages above?" ;;
    old-kernels) empty="Nothing to do. No old kernels to remove." question="Remove the kernels above?" ;;
esac

exec 3>&1
selected=() results=() total=0 passed=0 failed=0 freed=0
if [ "$MODE" = update ] || [ "$MODE" = full-upgrade ]; then
    if [ "$DRY_RUN" = yes ]; then
        echo "Dry run: using the package lists from the last refresh."
    else
        echo "Refreshing the package lists..."
        if output=$(apt-get -o APT::Update::Error-Mode=any update 2>&1); then
            passed=$((passed + 1))
            results+=("${GREEN}PASSED${RESET}  Package lists: refreshed")
        else
            failed=$((failed + 1))
            results+=("${RED}FAILED${RESET}  Package lists: $(last_error "$output")")
            empty="Nothing to do, but the package lists may be out of date."
            echo "${YELLOW}The refresh failed, so newer updates may be missing below.${RESET}"
        fi
    fi
fi
echo "Checking..."
echo
for task in "${tasks[@]}"; do
    scan "$task"
    if [ -n "${SCAN_ERROR[$task]:-}" ]; then
        results+=("${RED}FAILED${RESET}  ${LABEL[$task]}: could not check it: ${SCAN_ERROR[$task]}")
        failed=$((failed + 1))
    elif [ "${COUNT[$task]}" -eq 0 ]; then
        results+=("CLEAN   ${LABEL[$task]}: nothing to do")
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
    echo "$empty"
elif [ "$DRY_RUN" = yes ]; then
    [ "$total" -gt 0 ] && echo "Up to $(human "$total") could be freed."
    echo "Dry run: nothing was changed."
elif ! ask "${YELLOW}$question${RESET}"; then
    echo "Cancelled. Nothing was installed, removed or deleted."
    exit 0
else
    echo
    step=0
    for task in "${selected[@]}"; do
        step=$((step + 1))
        echo "[$step/${#selected[@]}] ${LABEL[$task]}..."
        if output=$(run_and_capture "$task"); then
            passed=$((passed + 1))
            freed=$((freed + SIZE[$task]))
            results+=("${GREEN}PASSED${RESET}  ${LABEL[$task]}: $(amount "$task")")
        else
            failed=$((failed + 1))
            results+=("${RED}FAILED${RESET}  ${LABEL[$task]}: $(last_error "$output")")
        fi
    done
fi

echo
echo "${BOLD}Summary${RESET}"
printf '  %s\n' "${results[@]}"
echo
if [ "$passed" -gt 0 ] || [ "$failed" -gt 0 ]; then
    echo "$passed passed, $failed failed."
    [ "$freed" -gt 0 ] && echo "About $(human "$freed") freed."
fi
case "$MODE" in
    update|full-upgrade)
        needs_restart && echo "${YELLOW}Restart the computer to finish the update.${RESET}" ;;
esac
[ "$failed" -eq 0 ]
