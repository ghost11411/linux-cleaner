#!/bin/bash
# Tests for linux-cleaner.sh. Everything happens in a throwaway fake system:
# CLEANER_ROOT points at a temp folder, and apt, dpkg, journalctl and id are fakes.
# Run with: bash tests/test-linux-cleaner.sh

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/linux-cleaner.sh"
WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT
GROUPS_TOTAL=6
export REAL_FIND
REAL_FIND=$(command -v find)
passed=0
failed=0

fake() { # name, body
    printf '#!/bin/bash\n%s\n' "$2" > "$BIN/$1"
    chmod +x "$BIN/$1"
}

setup() {
    rm -rf "${WORK:?}/sys" "${WORK:?}/bin"
    SYS="$WORK/sys"
    BIN="$WORK/bin"
    export CALLS="$WORK/calls"
    : > "$CALLS"
    mkdir -p "$BIN" "$SYS"/{etc,tmp,root,var/tmp,var/crash,var/log/journal/abc,var/cache/apt/archives/partial}
    mkdir -p "$SYS"/home/amy/{Documents,.cache/thumbnails/large,.local/share/Trash/files/folder,.local/share/Trash/info}
    echo 12 > "$SYS/etc/debian_version"
    echo keep > "$SYS/home/amy/Documents/keep.txt"
    echo junk > "$SYS/home/amy/.local/share/Trash/files/junk one.txt"
    echo junk > "$SYS/home/amy/.local/share/Trash/files/folder/.hidden"
    echo junk > "$SYS/home/amy/.local/share/Trash/info/junk one.txt.trashinfo"
    echo thumb > "$SYS/home/amy/.cache/thumbnails/large/a.png"
    echo deb > "$SYS/var/cache/apt/archives/tool_1.deb"
    echo log > "$SYS/var/log/syslog"
    echo log > "$SYS/var/log/syslog.1"
    echo log > "$SYS/var/log/syslog.2.gz"
    echo core > "$SYS/var/crash/app.crash"
    echo j > "$SYS/var/log/journal/abc/system@1.journal"
    touch -d '30 days ago' "$SYS/var/log/journal/abc/system@1.journal"
    echo old > "$SYS/tmp/old.txt"
    touch -d '30 days ago' "$SYS/tmp/old.txt"

    fake id 'echo 0'
    fake apt-get 'echo "apt-get $*" >> "$CALLS"
case "$*" in
    *-s*) echo "Remv libunused [1.0]" ;;
    clean) rm -f "$CLEANER_ROOT"/var/cache/apt/archives/*.deb ;;
esac'
    fake dpkg-query 'case "$*" in
    *Installed-Size*) echo 2048 ;;
    *) printf "ii \tbash\nrc \toldpkg\n" ;;
esac'
    fake dpkg 'echo "dpkg $*" >> "$CALLS"'
    fake journalctl 'echo "journalctl $*" >> "$CALLS"; rm -f "$CLEANER_ROOT"/var/log/journal/abc/*@*'
}

run() { # stdin text, script args...
    local input=$1
    shift
    OUT=$(printf '%b' "$input" | CLEANER_ROOT="$SYS" PATH="$BIN:$PATH" timeout 60 bash "$SCRIPT" "$@" 2>&1)
    STATUS=$?
}

check() { # description, command...
    local name=$1
    shift
    if "$@"; then
        passed=$((passed + 1))
        echo "ok    $name"
    else
        failed=$((failed + 1))
        echo "FAIL  $name"
        printf '%s\n' "$OUT" | sed 's/^/        /'
    fi
}
says() { grep -Eq -- "$1" <<< "$OUT"; }
quiet() { ! says "$1"; }
called() { grep -Fxq -- "$1" "$CALLS"; }
not_called() { ! called "$1"; }
exists() { [ -e "$1" ]; }
gone() { [ ! -e "$1" ]; }
status() { [ "$STATUS" -eq "$1" ]; }
TRASH=home/amy/.local/share/Trash

group_1() {
# --- refusing to run ---
setup; fake id 'echo 1000'; run 'y\n' --quick
check "non-root is refused" status 1
check "non-root message mentions sudo" says 'sudo'
check "non-root deletes nothing" exists "$SYS/$TRASH/files/junk one.txt"

setup; rm "$SYS/etc/debian_version"; run 'y\n' --quick
check "a system that is not Debian-based is refused" status 1
check "refused system keeps its files" exists "$SYS/tmp/old.txt"

setup; run '' --nonsense
check "unknown option is an error" status 2
setup; run '' --quick --tmp-days abc
check "bad --tmp-days is an error" status 2
setup; fake id 'echo 1000'; run '' --help
check "help works without root" status 0

# --- Y or N ---
setup; run 'n\n' --quick
check "N cancels" says 'Cancelled'
check "N deletes nothing" exists "$SYS/$TRASH/files/junk one.txt"
check "N never cleans apt" not_called 'apt-get clean'
setup; run '' --quick
check "no answer deletes nothing" exists "$SYS/$TRASH/files/junk one.txt"
setup; run 'maybe\nY\n' --quick
check "unclear answer asks again" gone "$SYS/$TRASH/files/junk one.txt"
}

group_2() {
# --- preview ---
setup; run '' --deep --dry-run
check "dry run exits 0" status 0
check "preview shows trash files" says 'junk one\.txt'
check "preview shows packages" says 'libunused'
check "preview shows old config packages" says 'oldpkg'
check "dry run does not ask" quiet '\[Y/N\]'
check "dry run deletes nothing" exists "$SYS/$TRASH/files/junk one.txt"
check "dry run changes no packages" not_called 'apt-get -y autoremove'
setup; for i in {1..15}; do echo x > "$SYS/$TRASH/files/many$i"; done
run '' --quick --dry-run
check "long lists are shortened" says 'and [0-9]+ more'
run '' --quick --dry-run --verbose
check "verbose lists everything" quiet 'and [0-9]+ more'
}

group_3() {
# --- quick ---
setup; run 'y\n' --quick --tmp-days 0
check "quick succeeds" status 0
check "quick empties trash, spaces included" gone "$SYS/$TRASH/files/junk one.txt"
check "quick empties hidden trash files" gone "$SYS/$TRASH/files/folder"
check "quick keeps the trash folder" exists "$SYS/$TRASH/files"
check "quick clears thumbnails" gone "$SYS/home/amy/.cache/thumbnails/large/a.png"
check "quick clears the apt cache" called 'apt-get clean'
check "quick clears old temp files" gone "$SYS/tmp/old.txt"
check "quick keeps documents" exists "$SYS/home/amy/Documents/keep.txt"
check "quick keeps packages" not_called 'apt-get -y autoremove'
check "quick keeps logs" exists "$SYS/var/log/syslog.1"
check "summary lists what passed" says 'PASSED.*Trash'
check "summary counts results" says '4 passed, 0 failed'

# --- temp file safety ---
setup; echo new > "$SYS/tmp/new.txt"; mkdir "$SYS/tmp/systemd-private-x"
echo s > "$SYS/tmp/systemd-private-x/f"; touch -d '30 days ago' "$SYS/tmp/systemd-private-x/f"
run 'y\n' --quick --tmp-days 1
check "new temp files are kept" exists "$SYS/tmp/new.txt"
check "old-dated file that only just arrived is kept" exists "$SYS/tmp/old.txt"
run 'y\n' --quick --tmp-days 0
check "service private temp files are kept" exists "$SYS/tmp/systemd-private-x/f"
}

group_4() {
# --- standard ---
setup; run 'y\n' --standard
check "standard removes unused packages" called 'apt-get -y autoremove'
check "standard purges only leftover configs" called 'dpkg --purge oldpkg'
check "standard keeps logs" exists "$SYS/var/log/syslog.1"

# --- deep ---
setup; run 'y\n' --deep
check "deep removes rotated logs" gone "$SYS/var/log/syslog.1"
check "deep removes compressed logs" gone "$SYS/var/log/syslog.2.gz"
check "deep keeps live logs" exists "$SYS/var/log/syslog"
check "deep removes crash reports" gone "$SYS/var/crash/app.crash"
check "deep trims the journal" called 'journalctl --vacuum-time=7d'
}

group_5() {
# --- custom and menu ---
setup; run 'y\nn\nn\nn\nn\nn\nn\nn\ny\n' --custom
check "custom cleans what was chosen" gone "$SYS/$TRASH/files/junk one.txt"
check "custom leaves the rest" not_called 'apt-get clean'
setup; run '1\ny\n'
check "menu choice 1 runs quick" gone "$SYS/$TRASH/files/junk one.txt"
setup; run 'q\n'
check "menu can quit" status 0
check "menu quit deletes nothing" exists "$SYS/$TRASH/files/junk one.txt"
}

group_6() {
# --- failures ---
setup; fake apt-get 'case "$*" in clean) echo "E: Could not get lock" >&2; exit 100;; esac'
run 'y\n' --quick
check "a failure sets exit code 1" status 1
check "summary lists what failed" says 'FAILED.*APT'
check "summary gives the reason" says 'Could not get lock'
check "other tasks still run" gone "$SYS/$TRASH/files/junk one.txt"

setup; fake find 'case "$*" in *thumbnails*-delete*) echo "find: cannot delete a.png" >&2; exit 1;; esac; exec "$REAL_FIND" "$@"'
run 'y\n' --quick
check "a file that cannot be deleted is a failure" says 'FAILED.*[Tt]humbnail'

setup; fake apt-get 'case "$*" in *-s*) echo "E: dpkg was interrupted" >&2; exit 100;; esac'
run 'y\n' --standard
check "a failed check is reported, not called clean" says 'FAILED.*[Uu]nused packages'

# --- nothing to do ---
setup; rm -rf "$SYS"/home/amy "$SYS"/tmp/* "$SYS"/var/cache/apt/archives/*.deb; run '' --quick
check "clean system says so" says 'Nothing to clean'
check "clean system exits 0" status 0

# --- a user cannot trick root into deleting elsewhere ---
setup; mkdir -p "$SYS/precious/files"; echo p > "$SYS/precious/files/p.txt"
rm -rf "${SYS:?}/$TRASH"
if MSYS=winsymlinks:sys ln -s "$SYS/precious" "$SYS/$TRASH" 2>/dev/null && [ -L "$SYS/$TRASH" ]; then
    run 'y\n' --quick
    check "linked trash folder is not followed" exists "$SYS/precious/files/p.txt"
else
    echo "skip  linked trash folder (this system cannot make symlinks)"
fi
}

# Each group has its own temp folder, so they run side by side.
if [ $# -eq 0 ]; then
    for i in $(seq "$GROUPS_TOTAL"); do
        bash "$0" "$i" > "$WORK/out.$i" 2>&1 &
        pids[i]=$!
    done
    bad=0
    for i in $(seq "$GROUPS_TOTAL"); do
        wait "${pids[i]}" || bad=1
        cat "$WORK/out.$i"
    done
    echo
    if [ "$bad" -eq 0 ]; then echo "All groups passed"; else echo "Some tests FAILED"; fi
    exit "$bad"
fi

"group_$1"
echo "group $1: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
