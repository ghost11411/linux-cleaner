#!/bin/bash
# Runs linux-helper-script.sh for real. Only use this in a throwaway container:
# it installs, breaks, repairs and removes packages.
set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
SCRIPT=/work/linux-helper-script.sh
failed=0 output="" code=0

if command -v apt-get > /dev/null; then PKG=apt
elif command -v dnf > /dev/null; then PKG=dnf
else PKG=pacman; fi

helper() { # answers, options...
    local answers=$1
    shift
    output=$(printf '%b' "$answers" | bash "$SCRIPT" "$@" 2>&1)
    code=$?
}
check() { # description, command...
    local name=$1
    shift
    if "$@" > /dev/null 2>&1; then
        echo "ok      $name"
    else
        failed=$((failed + 1))
        echo "FAILED  $name (exit code $code)"
        printf '%s\n' "$output" | tail -n 40 | sed 's/^/        /'
        # The last lines, on one line, so they also show on the summary page.
        echo "::error::$PKG: $name (exit code $code): $(printf '%s' "$output" | tail -n 12 | tr '\n' '|' | cut -c1-900)"
    fi
}
says() { grep -qE -- "$1" <<< "$output"; }
passed() { [ "$code" -eq 0 ] && ! says 'FAILED'; }
missing() { [ ! -e "$1" ]; }
no_command() { hash -r; ! command -v "$1"; }
packages() {
    case "$PKG" in
        apt) dpkg-query -W ;;
        dnf) rpm -qa | sort ;;
        pacman) pacman -Q ;;
    esac
}
healthy() {
    case "$PKG" in
        apt) [ -z "$(dpkg --audit)" ] && apt-get check ;;
        dnf) dnf -q check ;;
        pacman) pacman -Dk ;;
    esac
}

unhealthy() { ! healthy; }
runs() { hash -r; if [ "$1" = tmux ]; then tmux -V; else git --version; fi; }

echo "== Prepare"
case "$PKG" in
    apt) apt-get -qq update && apt-get -qq -y install iproute2 iputils-ping procps ;;
    dnf) dnf -q -y install findutils gawk procps-ng iproute iputils util-linux ;;
    # Marked as wanted, so cleaning unused packages does not remove them.
    pacman) pacman -Sy --noconfirm --needed iproute2 iputils procps-ng &&
        pacman -D --asexplicit iproute2 iputils procps-ng ;;
esac > /dev/null 2>&1

echo "== Help and wrong options"
helper '' --help;        check "help is shown" passed
helper '' --nonsense;    check "a wrong option gives exit code 2" test "$code" -eq 2

echo "== A dry run and answering N change nothing"
before=$(packages)
mkdir -p /root/.local/share/Trash/files /root/.cache/thumbnails
echo x > /root/.local/share/Trash/files/old-file
echo x > /root/.cache/thumbnails/picture.png
for mode in --update --full-upgrade --quick --standard --deep --repair --old-kernels; do
    helper '' "$mode" --dry-run
    check "$mode --dry-run works" passed
done
helper 'n\n' --quick
check "N cancels" says 'Cancelled'
check "the packages are the same" test "$before" = "$(packages)"
check "the trash is still there" test -e /root/.local/share/Trash/files/old-file

echo "== Update"
helper 'y\n' --update;       check "--update works" passed
helper 'y\n' --full-upgrade; check "--full-upgrade works" passed
helper '' --update;          check "nothing is left to update" says 'up to date'
check "packages are healthy after the update" healthy

echo "== Set up"
helper '1\ny\n' --setup
check "--setup works" passed
for tool in git tmux tree; do check "$tool was installed" command -v "$tool"; done

echo "== Repair"
# Removes a package that another one needs. DNF itself uses libevent, so there
# it is git-core instead.
broken=tmux
case "$PKG" in
    apt) dpkg --remove --force-depends "$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'libevent-core*' | awk '$1 == "ii" { print $2; exit }')" ;;
    dnf) broken=git; rpm -e --nodeps git-core ;;
    pacman) pacman -Rdd --noconfirm libevent ;;
esac > /dev/null 2>&1
output="nothing is broken"
check "the test broke a package" unhealthy
helper '' --check;      check "--check sees the broken package" says 'ATTENTION.*(broken|reports a problem)'
helper 'y\n' --repair;  check "--repair works" passed
check "packages are healthy after the repair" healthy
check "$broken runs again" runs "$broken"

echo "== Clean"
echo x > /var/log/example.log.1
helper 'y\n' --quick
check "--quick works" passed
check "the trash is empty" missing /root/.local/share/Trash/files/old-file
check "the thumbnail is gone" missing /root/.cache/thumbnails/picture.png
echo x > /tmp/new-file
helper 'y\n' --quick
check "a new temporary file is kept" test -e /tmp/new-file
case "$PKG" in
    apt) apt-mark auto tree ;;
    dnf) dnf -y mark dependency tree || dnf -y mark remove tree ;;
    pacman) pacman -D --asdeps tree ;;
esac > /dev/null 2>&1
helper 'y\n' --standard
check "--standard works" passed
check "the unused package is gone" no_command tree
check "a package in use is kept" command -v git
helper 'y\n' --deep
check "--deep works" passed
check "the rotated log is gone" missing /var/log/example.log.1
check "packages are healthy after cleaning" healthy

echo "== Checks"
helper '' --check;     check "--check works" passed
check "--check finds no broken packages" says 'OK +No broken packages'
helper '' --security;  check "--security works" passed
useradd -o -u 0 -g 0 -M second-root > /dev/null 2>&1
helper '' --security;  check "--security finds an extra admin account" says 'ATTENTION.*second-root'
helper '' --network;   check "--network works" passed
head -c 120M /dev/zero > /opt/big-file
helper '' --big-files; check "--big-files finds a big file" says '/opt/big-file'

echo "== Package lock"
helper '' --fix-package-lock; check "--fix-package-lock works" passed
if [ "$PKG" = pacman ]; then
    touch /var/lib/pacman/db.lck
    helper 'y\n' --fix-package-lock
    check "a leftover lock is removed" missing /var/lib/pacman/db.lck
fi

echo
echo "$failed failed."
[ "$failed" -eq 0 ]
