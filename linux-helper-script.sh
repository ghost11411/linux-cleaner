#!/bin/bash
# linux-helper-script: updates, repairs, cleans, checks and sets up Kali, Debian and Ubuntu.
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

# Services many computers can start without, and what each is for. Only these are
# offered by --startup, so nothing important can be turned off by mistake.
declare -A OPTIONAL_SERVICE=(
    [NetworkManager-wait-online]="holds up startup until the network works. Keep it if you use network drives"
    [systemd-networkd-wait-online]="holds up startup until the network works. Keep it if you use network drives"
    [bluetooth]="Bluetooth headphones, mice and keyboards"
    [cups]="printing"
    [cups-browsed]="finds printers on the network"
    [avahi-daemon]="finds devices on the local network"
    [ModemManager]="mobile internet with a SIM card"
    [apache2]="web server"
    [nginx]="web server"
    [mariadb]="database"
    [mysql]="database"
    [postgresql]="database"
    [docker]="containers"
    [smbd]="shares files with Windows computers"
)

# New computer setup: a name and its packages for each group. The Kali groups are
# only offered on Kali.
SETUP_NAMES=("Everyday tools" "Media and office" "Programming")
SETUP_PACKAGES=(
    "git curl wget unzip 7zip htop tmux tree"
    "vlc gimp libreoffice"
    "build-essential python3-pip python3-venv pipx"
)
KALI_NAMES=("Kali: web testing" "Kali: Wi-Fi testing" "Kali: password testing"
    "Kali: forensics" "Kali: information gathering" "Kali: large set of tools (many GB)")
KALI_PACKAGES=(kali-tools-web kali-tools-wireless kali-tools-passwords
    kali-tools-forensics kali-tools-information-gathering kali-linux-large)

# Fingerprint from https://www.kali.org/blog/new-kali-archive-signing-key/
KALI_KEY=827C8569F2518CC677FECA1AED65462EC8D5E4C5
KALI_KEY_URL=https://archive.kali.org/archive-keyring.gpg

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
    [setup]="New software"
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
  --check         check-up: disk, memory, updates, services, restart needed
  --security      accounts, SSH, firewall and open ports
  --network       find network problems, and offer to restart the network service
  --big-files     list the largest files and folders
  --disk-health   warn if a disk is starting to fail
  --startup       show what slows down startup, and offer to turn services off
  --fix           common fixes: sound, clock, APT lock, Kali package sources
                  (or go straight to one: --fix-sound, --fix-clock,
                  --fix-apt-lock, --fix-kali-sources)
  --setup         new computer: pick groups of software to install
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
        setup) scan_upgrade "$task" install "${setup_packages[@]}" ;;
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
        setup) apt-get -y "${KEEP_CONFIG[@]}" install "${setup_packages[@]}" ;;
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
        upgrade|full_upgrade|repair|old_kernels|setup)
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

# --- checks: these only look, apart from the network restart, which asks first ---
good_count=0 attention_count=0
good() { good_count=$((good_count + 1)); echo "  ${GREEN}OK${RESET}         $1"; }
attention() { attention_count=$((attention_count + 1)); echo "  ${YELLOW}ATTENTION${RESET}  $1"; }
note() { echo "  NOTE       $1"; }

check_up() {
    local line use mount total free updates failed
    note "System: $(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOT/etc/os-release" 2>/dev/null), kernel $(uname -r), $(uptime -p 2>/dev/null)"

    while IFS=$'\t' read -r use mount; do
        if [ "$use" -ge 90 ]; then
            attention "Disk $mount is $use% full. --big-files shows what takes the space"
        else
            good "Disk $mount is $use% full"
        fi
    done < <(df -P -x tmpfs -x devtmpfs -x squashfs -x efivarfs 2>/dev/null | awk 'NR > 1 {
        use = $5; sub(/%/, "", use)
        mount = $6; for (i = 7; i <= NF; i++) mount = mount " " $i
        if (use ~ /^[0-9]+$/) print use "\t" mount }')

    read -r total free < <(awk '$1 == "MemTotal:" { t = $2 } $1 == "MemAvailable:" { a = $2 }
        END { print t + 0, a + 0 }' "$ROOT/proc/meminfo" 2>/dev/null)
    if [ "${total:-0}" -eq 0 ]; then
        note "Memory could not be checked"
    elif [ $((free * 100 / total)) -lt 10 ]; then
        attention "Memory is almost full: $((free * 100 / total))% free"
    else
        good "Memory: $((free * 100 / total))% free"
    fi

    if line=$(apt-get -s full-upgrade 2>&1); then
        updates=$(grep -c '^Inst ' <<< "$line")
        if [ "$updates" -gt 0 ]; then
            attention "$updates update(s) waiting. Install them with --update or --full-upgrade"
        else
            good "No updates waiting, as of the last package list refresh"
        fi
    else
        attention "APT reports a problem: $(last_error "$line")"
    fi

    if [ -n "$(dpkg --audit 2>&1)" ]; then
        attention "Some packages are broken or half installed. Fix them with --repair"
    else
        good "No broken packages"
    fi

    if ! failed=$(systemctl list-units --failed --plain --no-legend 2>/dev/null); then
        note "Services could not be checked"
    elif [ -n "$failed" ]; then
        attention "Failed services: $(awk '{ print $1 }' <<< "$failed" | paste -sd ' ')"
    else
        good "No failed services"
    fi

    if needs_restart; then
        attention "Restart the computer to finish an earlier update"
    else
        good "No restart needed"
    fi
}

has_firewall() {
    ufw status 2>/dev/null | grep -q '^Status: active' && return 0
    systemctl is-active --quiet firewalld 2>/dev/null && return 0
    # An input chain that accepts everything and has no rules does not count.
    nft list ruleset 2>/dev/null | awk '
        /hook input/ { input = 1; if (/policy drop/) found = 1; next }
        /}/ { input = 0 }
        input && NF { found = 1 }
        END { exit !found }' && return 0
    iptables -S INPUT 2>/dev/null | grep -qv '^-P INPUT ACCEPT$'
}

security_check() {
    local names settings ports
    names=$(awk -F: '$3 == 0 && $1 != "root" { print $1 }' "$ROOT/etc/passwd" | paste -sd ' ')
    if [ -n "$names" ]; then
        attention "Accounts with full admin rights besides root: $names"
    else
        good "Only root has the root user ID"
    fi

    if ! names=$(awk -F: '$2 == "" { print $1 }' "$ROOT/etc/shadow" 2>/dev/null); then
        note "Passwords could not be checked"
    elif [ -n "$names" ]; then
        attention "Accounts without a password: $(paste -sd ' ' <<< "$names")"
    else
        good "No account has an empty password"
    fi

    if ! command -v sshd > /dev/null; then
        good "SSH server is not installed"
    elif ! settings=$(sshd -T 2>/dev/null); then
        note "SSH settings could not be read"
    else
        if grep -qix 'permitrootlogin yes' <<< "$settings"; then
            attention "SSH lets root log in with a password. Set PermitRootLogin no in /etc/ssh/sshd_config"
        else
            good "SSH does not let root log in with a password"
        fi
        if grep -qix 'permitemptypasswords yes' <<< "$settings"; then
            attention "SSH accepts empty passwords. Set PermitEmptyPasswords no in /etc/ssh/sshd_config"
        else
            good "SSH refuses empty passwords"
        fi
    fi

    if has_firewall; then
        good "Firewall rules are active"
    else
        attention "No firewall rules found. To turn one on: apt install ufw, then ufw enable (over SSH, run ufw allow ssh first)"
    fi

    if ! ports=$(ss -H -tulnp 2>/dev/null); then
        note "Open ports could not be checked"
        return
    fi
    ports=$(awk '{
        port = $5; sub(/.*:/, "", port); address = $5; sub(/:[^:]*$/, "", address)
        if (address ~ /^127\./ || address == "[::1]") next
        program = "unknown program"
        if (match($0, /users:\(\("[^"]*"/)) program = substr($0, RSTART + 9, RLENGTH - 10)
        print port "/" $1 " (" program ")" }' <<< "$ports" | sort -u | sort -n)
    if [ -z "$ports" ]; then
        good "No program accepts connections from other computers"
    else
        note "Ports other computers may reach. Check that you know each one:"
        printf '%s\n' "$ports" | sed 's/^/               /'
    fi
}

network_check() {
    local address gateway replies=no
    network_ok=yes
    address=$(ip -o addr show scope global 2>/dev/null | awk '{ print $2 " " $4 }' | paste -sd ' ')
    if [ -n "$address" ]; then
        good "This computer has an address: $address"
    else
        network_ok=no
        attention "No network address. Check the cable or the Wi-Fi connection"
    fi

    gateway=$(ip route show default 2>/dev/null | awk '$2 == "via" { print $3; exit }')
    if [ -z "$gateway" ]; then
        note "No router address found"
    elif ping -c 1 -W 2 "$gateway" > /dev/null 2>&1; then
        good "The router $gateway replies"
    else
        note "The router $gateway does not reply to ping. Some routers never do"
    fi

    if ping -c 1 -W 3 1.1.1.1 > /dev/null 2>&1 || ping -c 1 -W 3 8.8.8.8 > /dev/null 2>&1; then
        replies=yes
        good "The internet replies"
    fi
    if getent ahosts deb.debian.org > /dev/null 2>&1; then
        good "DNS works: website names can be looked up"
        [ "$replies" = yes ] || note "The internet does not reply to ping. Some networks block it"
    else
        network_ok=no
        attention "DNS does not work: website names cannot be looked up"
        [ "$replies" = yes ] || attention "The internet does not reply"
    fi
}

network_mode() {
    local service found="" output
    network_check
    [ "$network_ok" = yes ] && return 0
    [ "$DRY_RUN" = yes ] && return 1
    for service in NetworkManager systemd-networkd networking; do
        systemctl is-active --quiet "$service" 2>/dev/null && { found=$service; break; }
    done
    echo
    if [ -z "$found" ]; then
        echo "No running network service was found to restart."
        return 1
    fi
    echo "Restarting $found may fix this. It briefly disconnects you, also from SSH."
    ask "${YELLOW}Restart $found?${RESET}" || return 1
    if ! output=$(systemctl restart "$found" 2>&1); then
        echo "${RED}FAILED${RESET}  Restart $found: $(last_error "$output")"
        return 1
    fi
    echo "Waiting for the network..."
    sleep 10
    echo
    good_count=0 attention_count=0
    network_check
    echo
    if [ "$network_ok" = yes ]; then
        echo "${GREEN}PASSED${RESET}  The network works again"
    else
        echo "${RED}FAILED${RESET}  The restart did not fix the network"
        return 1
    fi
}

big_files() {
    local files
    echo "Looking for big files. This can take a few minutes."
    echo
    # /home can be a separate disk, so it is searched by name too. sort -u drops
    # what is found twice.
    files=$(find "$ROOT/" "$ROOT/home" -ignore_readdir_race -xdev -type f -size +100M -printf '%s\t%p\n' 2>/dev/null |
        tr '\001-\010\013-\037\177' '?' | sort -u | sort -rn | head -n 15)
    if [ -z "$files" ]; then
        echo "No files over 100 MB."
    else
        echo "${BOLD}Largest files over 100 MB${RESET}"
        list_sizes <<< "$files"
    fi
    echo
    echo "${BOLD}Largest folders in /home, /root, /var, /opt and /usr/local${RESET}"
    du -xk --max-depth=2 "$ROOT"/{home,root,var,opt,usr/local} 2>/dev/null |
        tr '\001-\010\013-\037\177' '?' | sort -rn | head -n 15 |
        awk -F '\t' '{ printf "%.0f\t%s\n", $1 * 1024, $2 }' | list_sizes
    echo
    echo "Nothing was deleted. Be sure what a file is before you remove it."
}

list_sizes() { # reads "bytes<tab>path" lines
    local size path
    while IFS=$'\t' read -r size path; do
        printf '  %8s  %s\n' "$(human "$size")" "$path"
    done
}

# Asks before a fix. In a dry run it only says what it would ask.
offer() {
    if [ "$DRY_RUN" = yes ]; then
        echo "Dry run: would ask: $1"
        return 1
    fi
    ask "${YELLOW}$1${RESET}"
}

# Runs a command and prints whether it worked: description, command...
step() {
    local name=$1 output
    shift
    if output=$("$@" 2>&1 < /dev/null); then
        echo "  ${GREEN}PASSED${RESET}  $name"
    else
        echo "  ${RED}FAILED${RESET}  $name: $(last_error "$output")"
        return 1
    fi
}

is_kali() { grep -Eqx 'ID="?kali"?' "$ROOT/etc/os-release" 2>/dev/null; }

disk_health() {
    local disk report result problems found=no
    if ! command -v smartctl > /dev/null; then
        echo "This needs the small tool smartmontools, which is not installed."
        offer "Install smartmontools?" || return 0
        step "Install smartmontools" apt-get -y install smartmontools || return 1
        command -v smartctl > /dev/null || { echo "smartctl is still missing."; return 1; }
        echo
    fi
    while read -r disk; do
        found=yes
        # The exit code of smartctl also counts old, harmless errors, so the
        # report itself is read instead.
        report=$(smartctl -H -A "$disk" 2>&1)
        result=$(sed -nE 's/^(SMART overall-health self-assessment test result|SMART Health Status): *//p' <<< "$report" | head -n 1)
        problems=$(awk '
            $2 ~ /^(Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable)$/ && $10 + 0 > 0 { bad += $10 }
            /^Media and Data Integrity Errors:/ { gsub(/,/, "", $NF); bad += $NF }
            /^Percentage Used:/ { sub(/%/, "", $NF); used = $NF + 0 }
            END {
                if (bad > 0) printf "%.0f damaged spots or data errors", bad
                if (bad > 0 && used >= 90) printf ", "
                if (used >= 90) printf "%.0f%% of its expected life is used", used
            }' <<< "$report")
        if [ -z "$result" ]; then
            note "$disk does not report its health. This is normal for virtual and some USB disks"
        elif [ "$result" != PASSED ] && [ "$result" != OK ]; then
            attention "$disk says it is failing. Back up your files now and replace it"
        elif [ -n "$problems" ]; then
            attention "$disk shows wear: $problems. Back up your files and plan to replace it"
        else
            good "$disk is healthy"
        fi
    done < <(lsblk -dnpo NAME,TYPE 2>/dev/null | awk '$2 == "disk" && $1 !~ /\/(zram|loop|ram|nbd|fd)[0-9]/ { print $1 }')
    [ "$found" = yes ] || note "No disks found to check"
    return 0
}

startup_mode() {
    local blame time name offered=no failed=0
    if ! blame=$(systemd-analyze blame 2>&1); then
        echo "Startup times could not be read: $(last_error "$blame")"
        return 1
    fi
    systemd-analyze time 2>/dev/null | head -n 1
    echo
    echo "${BOLD}Slowest at startup${RESET} (many start side by side, so these do not add up)"
    head -n 10 <<< "$blame"
    echo
    while IFS=$'\t' read -r -u 4 time name; do
        [ -n "${OPTIONAL_SERVICE[$name]:-}" ] || continue
        systemctl is-enabled --quiet "$name.service" 2>/dev/null || continue
        offered=yes
        echo "$name took $time. Used for: ${OPTIONAL_SERVICE[$name]}."
        if offer "Stop starting $name with the computer?"; then
            if step "Turn off $name at startup" systemctl disable "$name.service"; then
                echo "          To undo: sudo systemctl enable $name.service"
            else
                failed=1
            fi
        fi
        echo
    done 4< <(awk '{ name = $NF; if (!sub(/\.service$/, "", name)) next
        $NF = ""; gsub(/^ +| +$/, ""); print $0 "\t" name }' <<< "$blame")
    [ "$offered" = yes ] || echo "None of these are services that are known to be safe to turn off."
    return "$failed"
}

clock_synced() { [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; }

wait_for_clock() {
    local i
    for i in {1..15}; do
        clock_synced && return 0
        sleep 2
    done
    echo "it has not synced yet. Check the internet connection with --network"
    return 1
}

fix_clock() {
    note "Time now: $(date '+%Y-%m-%d %H:%M'), time zone $(timedatectl show -p Timezone --value 2>/dev/null)"
    note "Wrong time zone? List them with: timedatectl list-timezones. Then: sudo timedatectl set-timezone NAME"
    if clock_synced; then
        good "The clock is set from the internet"
        return 0
    fi
    attention "The clock is not set from the internet"
    echo
    if [ "$(timedatectl show -p CanNTP --value 2>/dev/null)" = no ]; then
        offer "Install systemd-timesyncd and set the clock from the internet?" || return 0
        step "Install systemd-timesyncd" apt-get -y install systemd-timesyncd || return 1
    else
        offer "Set the clock from the internet?" || return 0
    fi
    step "Turn on automatic time" timedatectl set-ntp true || return 1
    step "Set the clock" wait_for_clock
}

fix_sound() {
    local user=${SUDO_USER:-} uid units=() unit
    # Sound runs separately for each person, not for root.
    uid=$(awk -F: -v user="$user" '$1 == user { print $3 }' "$ROOT/etc/passwd")
    if [ -z "$uid" ] || [ "$uid" -eq 0 ]; then
        echo "Run this with sudo from your own account, so the script knows whose sound to fix."
        return 1
    fi
    if ! grep -q '\[' "$ROOT/proc/asound/cards" 2>/dev/null; then
        attention "Linux finds no sound card. Check that sound is on in the BIOS, or update with --full-upgrade for newer drivers"
        return 0
    fi
    good "Linux finds a sound card"
    as_user() { runuser -u "$user" -- env "XDG_RUNTIME_DIR=/run/user/$uid" "$@"; }
    for unit in pipewire wireplumber pipewire-pulse pulseaudio; do
        as_user systemctl --user cat "$unit" > /dev/null 2>&1 && units+=("$unit")
    done
    if [ ${#units[@]} -eq 0 ]; then
        attention "No sound service found. Install one with: sudo apt install pipewire-audio"
        return 0
    fi
    echo
    offer "Restart the sound of $user and turn off mute? Playing sound stops for a moment." || return 0
    step "Restart ${units[*]}" as_user systemctl --user restart "${units[@]}" || return 1
    sleep 2
    # Which of these exists depends on the sound system.
    as_user wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 > /dev/null 2>&1
    as_user amixer -q sset Master unmute > /dev/null 2>&1
    echo "Try playing something. If it is still silent, check the volume and the chosen output in the sound settings."
}

apt_lock_holders() { # prints the process IDs that hold an APT or dpkg lock
    lslocks -n -u -o PID,PATH 2>/dev/null |
        awk '$NF ~ /^\/var\/(lib\/dpkg\/lock|lib\/apt\/lists\/lock|cache\/apt\/archives\/lock)/ { print $1 }' | sort -u
}

wait_for_apt_lock() {
    local i
    for i in {1..60}; do
        [ -z "$(apt_lock_holders)" ] && return 0
        sleep 5
    done
    echo "still in use after 5 minutes. Restart the computer, then run --repair"
    return 1
}

fix_apt_lock() {
    local pid names=""
    for pid in $(apt_lock_holders); do
        names+="$(cat "$ROOT/proc/$pid/comm" 2>/dev/null || echo unknown) (process $pid) "
    done
    if [ -n "$names" ]; then
        attention "APT is in use by: $names"
        echo
        # Stopping an install halfway or deleting the lock can break packages.
        echo "It is most likely installing updates. Stopping it could break packages."
        offer "Wait up to 5 minutes for it to finish?" || return 0
        step "Wait for APT" wait_for_apt_lock || return 1
    else
        good "No program is holding the APT lock"
    fi
    if [ -n "$(dpkg --audit 2>&1)" ]; then
        attention "An install was interrupted"
        echo
        offer "Finish it?" || return 0
        step "Finish the interrupted install" dpkg --configure -a
    fi
}

install_kali_key() {
    local new target="$ROOT/usr/share/keyrings/kali-archive-keyring.gpg"
    new=$(mktemp) || return 1
    if ! curl -fsSL "$KALI_KEY_URL" -o "$new" && ! wget -qO "$new" "$KALI_KEY_URL"; then
        echo "the key could not be downloaded"
    elif ! command -v gpg > /dev/null; then
        echo "gpg is needed to check the key, and it is not installed"
    elif ! gpg --show-keys --with-colons "$new" 2>/dev/null | grep -q "^fpr:.*:$KALI_KEY:"; then
        echo "the downloaded key is not the Kali key, so it was not used"
    elif install -D -m 644 "$new" "$target"; then
        rm -f "$new"
        return 0
    fi
    rm -f "$new"
    return 1
}

refresh_lists() { apt-get -o APT::Update::Error-Mode=any update; }

add_kali_source() {
    local file="$ROOT/etc/apt/sources.list.d/kali.sources"
    if [ -e "$file" ]; then
        cp -p "$file" "$file.backup-$(date +%Y%m%d-%H%M%S)" || return 1
    fi
    cat > "$file" <<SOURCE
Types: deb
URIs: http://http.kali.org/kali/
Suites: kali-rolling
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/kali-archive-keyring.gpg
SOURCE
}

fix_kali_sources() {
    local output
    if ! is_kali; then
        echo "This fix is only for Kali. This computer runs another system."
        return 1
    fi
    if grep -rEhqs '^[[:space:]]*(deb[[:space:]]|URIs:).*kali' "$ROOT/etc/apt/sources.list" "$ROOT/etc/apt/sources.list.d" \
        --include=sources.list --include='*.list' --include='*.sources'; then
        good "A Kali package source is set up"
    else
        attention "No Kali package source is set up, so updates cannot work"
        echo
        offer "Add the official Kali source?" || return 0
        step "Add the Kali source" add_kali_source || return 1
    fi
    if [ "$DRY_RUN" = yes ]; then
        note "The signing key is only tested without --dry-run, because that refreshes the package lists"
        return 0
    fi
    echo "Testing the package sources..."
    if output=$(refresh_lists 2>&1); then
        good "The package sources work"
        return 0
    fi
    if ! grep -Eq 'ED65462EC8D5E4C5|ED444FF07D8D0BF6' <<< "$output"; then
        attention "The sources do not work, but the Kali key is not the cause: $(last_error "$output")"
        return 1
    fi
    attention "The Kali signing key on this computer is missing or too old"
    echo
    offer "Download the current key from archive.kali.org?" || return 0
    step "Install and check the key" install_kali_key || return 1
    step "Refresh the package lists" refresh_lists
}

fix_menu() {
    local choice
    echo "What needs fixing?"
    echo "   1) No sound"
    echo "   2) Wrong clock"
    echo "   3) APT says it is locked or in use"
    echo "   4) Kali package sources or signing key"
    echo "   Q) Quit"
    while true; do
        printf 'Choose a fix: '
        read -r choice || { echo; exit 0; }
        echo
        case "${choice,,}" in
            1) MODE=fix-sound; return ;;
            2) MODE=fix-clock; return ;;
            3) MODE=fix-apt-lock; return ;;
            4) MODE=fix-kali-sources; return ;;
            q) exit 0 ;;
            *) echo "Please type 1, 2, 3, 4 or Q." ;;
        esac
    done
}

# Fills setup_packages with what is missing from the chosen groups.
choose_software() {
    local names=("${SETUP_NAMES[@]}") groups=("${SETUP_PACKAGES[@]}") i choice number ok
    local installed package missing=()
    if is_kali; then
        names+=("${KALI_NAMES[@]}")
        groups+=("${KALI_PACKAGES[@]}")
    fi
    echo "Software groups"
    for i in "${!names[@]}"; do
        printf '  %2d) %s: %s\n' $((i + 1)) "${names[$i]}" "${groups[$i]}"
    done
    while true; do
        printf 'Type one or more numbers, such as 1 3, or Q to quit: '
        read -r -a choice || { echo; exit 0; }
        [ "${choice[0]:-}" = q ] || [ "${choice[0]:-}" = Q ] && exit 0
        ok=yes
        [ ${#choice[@]} -gt 0 ] || ok=no
        for number in "${choice[@]}"; do
            [[ $number =~ ^[1-9][0-9]?$ ]] && [ "$number" -le ${#names[@]} ] || ok=no
        done
        [ "$ok" = yes ] && break
        echo "Please type numbers from the list."
    done
    echo
    # shellcheck disable=SC2016
    installed=$(dpkg-query -W -f='${db:Status-Abbrev}\t${Package}\n' | awk '$1 == "ii" { print $2 }')
    for number in "${choice[@]}"; do
        for package in ${groups[$((number - 1))]}; do
            grep -Fxq -- "$package" <<< "$installed" && continue
            [[ " ${setup_packages[*]} " == *" $package "* ]] && continue
            if [ -n "$(apt-cache show --no-all-versions "$package" 2>/dev/null)" ]; then
                setup_packages+=("$package")
            else
                missing+=("$package")
            fi
        done
    done
    [ ${#missing[@]} -eq 0 ] || note "Not available on this system, so left out: ${missing[*]}"
}

menu() {
    local choice
    echo "Update and repair"
    echo "   1) Update        refresh the package lists and install updates"
    echo "   2) Full upgrade  same, but may also remove packages to finish"
    echo "   3) Old kernels   remove them, keeping the running one and a spare"
    echo "   4) Repair        finish interrupted installs, fix broken packages"
    echo "Clean"
    echo "   5) Quick         trash, thumbnails, APT cache, old temporary files"
    echo "   6) Standard      quick, plus unused packages and leftover config"
    echo "   7) Deep          standard, plus old kernels, logs, crash reports"
    echo "   8) Custom        choose each item yourself"
    echo "Check"
    echo "   9) Check-up      disk, memory, updates, services, restart needed"
    echo "  10) Security      accounts, SSH, firewall and open ports"
    echo "  11) Network       find problems, offer to restart the network service"
    echo "  12) Big files     list the largest files and folders"
    echo "  13) Disk health   warn if a disk is starting to fail"
    echo "Fix and set up"
    echo "  14) Common fixes  sound, clock, APT lock, Kali package sources"
    echo "  15) Startup       what slows it down, offer to turn services off"
    echo "  16) New computer  pick groups of software to install"
    echo "   Q) Quit"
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
            9) MODE=check; return ;;
            10) MODE=security; return ;;
            11) MODE=network; return ;;
            12) MODE=big-files; return ;;
            13) MODE=disk-health; return ;;
            14) MODE=fix; return ;;
            15) MODE=startup; return ;;
            16) MODE=setup; return ;;
            q) exit 0 ;;
            *) echo "Please type a number from 1 to 16, or Q." ;;
        esac
    done
}

MODE="" DRY_RUN=no VERBOSE=no
while [ $# -gt 0 ]; do
    case "$1" in
        --check|--security|--network|--big-files|--disk-health|--startup|--setup|\
        --fix|--fix-sound|--fix-clock|--fix-apt-lock|--fix-kali-sources|\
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

[ "$MODE" = fix ] && fix_menu

status=0
case "$MODE" in
    disk-health) disk_health || status=1 ;;
    startup) startup_mode; exit ;;
    fix-sound) fix_sound; exit ;;
    fix-clock) fix_clock; exit ;;
    fix-apt-lock) fix_apt_lock; exit ;;
    fix-kali-sources) fix_kali_sources; exit ;;
    big-files) big_files; exit 0 ;;
    check) check_up ;;
    security) security_check ;;
    network) network_mode || status=1 ;;
esac
case "$MODE" in
    check|security|network|disk-health)
        echo
        echo "$good_count OK, $attention_count need attention."
        exit "$status" ;;
esac

case "$MODE" in
    update) tasks=(upgrade) ;;
    full-upgrade) tasks=(full_upgrade) ;;
    old-kernels) tasks=(old_kernels) ;;
    repair) tasks=(repair) ;;
    setup) tasks=(setup) ;;
    quick) tasks=("${QUICK[@]}") ;;
    standard) tasks=("${STANDARD[@]}") ;;
    *) tasks=("${DEEP[@]}") ;;
esac

empty="Nothing to clean."
question="Permanently delete the items above?"
case "$MODE" in
    update|full-upgrade) empty="Nothing to do. The system is up to date." question="Install the changes above?" ;;
    custom) question="Permanently delete the items you chose?" ;;
    setup) empty="Nothing left to install from your choice." question="Install the software above?" ;;
    repair) empty="Nothing to do. No broken packages." question="Repair the packages above?" ;;
    old-kernels) empty="Nothing to do. No old kernels to remove." question="Remove the kernels above?" ;;
esac

exec 3>&1
selected=() results=() total=0 passed=0 failed=0 freed=0
if [ "$MODE" = update ] || [ "$MODE" = full-upgrade ] || [ "$MODE" = setup ]; then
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
setup_packages=()
[ "$MODE" = setup ] && choose_software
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
