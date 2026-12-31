#!/usr/bin/env bash
# update.sh run by root: which process it takes for the node of the folder, and what it starts again.
#
#   sudo packaging/setup/test/test-update-root.sh
#
# Linux, as root, with a C compiler (or FAKE_NODE=<the program below, already built>). It works in a
# new folder under /srv and with a made-up systemctl; the service cases need a writable cgroup v2.
# A process of another user that is only called "node", or that works in the folder, must be neither
# stopped nor have its command line run again as root.
set -eu

[ "$(id -u)" = 0 ] || { echo "run it as root"; exit 2; }
src=$(cd "$(dirname "$0")/.." && pwd)/update.sh
stranger=$(id -u nobody)
top=$(mktemp -d /srv/update-root-XXXXXX)
chmod 755 "$top"
cg=/sys/fs/cgroup
unit=credits-update-test-$$.service
pids=() failures=0

stop_all() {
    local p
    # the nodes update.sh started, and the ones of this test
    for p in $(pgrep -x node || true); do
        case "$(readlink "/proc/$p/exe" || true)" in "$top"/*) kill -KILL "$p" 2>/dev/null || true ;; esac
    done
    for p in ${pids[@]+"${pids[@]}"}; do wait "$p" 2>/dev/null || true; done
    pids=()
}
cleanup() {
    stop_all
    rmdir "$cg/system.slice/$unit" "$cg/update-test-$$/system.slice/$unit" "$cg/update-test-$$/system.slice" \
        "$cg/update-test-$$" 2>/dev/null || true
    rm -rf "$top"
}
trap cleanup EXIT

# a node that only notes how it was started (in its working folder, when it can) and waits
if [ -n "${FAKE_NODE:-}" ]; then cp "$FAKE_NODE" "$top/fake"; else
    cat > "$top/fake.c" <<'C'
#include <stdio.h>
#include <unistd.h>
int main(int argc, char** argv) {
    FILE* f = fopen("started.txt", "a");
    if (f) {
        fprintf(f, "uid=%d", (int)geteuid());
        for (int i = 1; i < argc; ++i) fprintf(f, " %s", argv[i]);
        fprintf(f, "\n");
        fclose(f);
    }
    for (;;) pause();
}
C
    cc -static -o "$top/fake" "$top/fake.c"
fi

mkdir "$top/bin" "$top/other"
cat > "$top/bin/systemctl" <<S
#!/bin/sh
case "\$1" in
    show) case "\$*" in *MainPID*) cat "$top/main.pid" ;; *WorkingDirectory*) echo / ;; esac; exit 0 ;;
    stop) pkill -KILL -F "$top/unit.pid" ;;
esac
echo "\$@" >> "$top/systemctl.txt"
S
chmod 755 "$top/bin/systemctl"
install -m 755 "$top/fake" "$top/other/node"
export PATH=$top/bin:$PATH

folder() { # a node folder owned by root, with an update to roll back
    here=$top/$1
    mkdir -p "$here/backup/20260101-000000-1/files"
    printf 'from 1\nto 2\n' > "$here/backup/20260101-000000-1/MANIFEST"
    install -m 755 "$top/fake" "$here/node"
    install -m 755 "$src" "$here/update.sh"
    echo 2 > "$here/VERSION"
    touch "$here/config.ini" "$here/config.pruned.ini"
    : > "$top/systemctl.txt"
    cd "$here"
}
run_as() { # run_as <uid> <program> <arguments>: in the folder, in the background -> $pid
    local uid=$1; shift
    setpriv --reuid "$uid" --clear-groups "$@" > /dev/null 2>&1 &
    pid=$!
    pids+=("$pid")
    local i
    for i in $(seq 50); do [ "$(cat "/proc/$pid/comm")" != node ] || return 0; sleep 0.1; done
    echo "the test's node did not start"; exit 2
}
rollback() { : > "$here/started.txt"; ./update.sh --rollback --yes > "$top/out.txt" 2>&1 || true; sleep 0.5; }
check() { # check <what> <command...>
    local what=$1; shift
    if "$@"; then echo "  ok: $what"; else echo "  FAILED: $what"; failures=$((failures + 1)); sed 's/^/    | /' "$top/out.txt"; fi
}
alive() { kill -0 "$1" 2>/dev/null && [ "$(awk '/^State:/ { print $2 }' "/proc/$1/status")" != Z ]; }
gone() { ! alive "$1"; }
nothing_started() { [ ! -s "$here/started.txt" ]; }
started_with() { [ "$(cat "$here/started.txt")" = "uid=0 $*" ]; }

echo "another user's program called node, working in the folder"
folder a
run_as "$stranger" "$top/other/node" --config-file /tmp/other.ini
rollback
check "it is not stopped" alive "$pid"
check "its command line is not run as root" nothing_started
stop_all

echo "another user runs the folder's own node program"
folder b
run_as "$stranger" "$here/node" --config-file /tmp/other.ini
rollback
check "it is not stopped" alive "$pid"
check "its command line is not run as root" nothing_started
stop_all

echo "another user starts a set-uid root program under the name node"
folder c
install -m 4755 "$top/fake" "$top/other/suid"
mkdir -p "$top/other/l"; ln -sf ../suid "$top/other/l/node"
run_as "$stranger" "$top/other/l/node" --config-file /tmp/other.ini
check "(it runs as root)" [ "$(awk '/^Uid:/ { print $3 }' "/proc/$pid/status")" = 0 ]
rollback
check "its command line is not run as root" nothing_started
stop_all

echo "root's own node, with another user's one started before it"
folder d
run_as "$stranger" "$top/other/node" --config-file /tmp/other.ini; other=$pid
run_as 0 ./node --config-file config.pruned.ini
rollback
check "root's node is stopped" gone "$pid"
check "it starts again with its own configuration" started_with --config-file config.pruned.ini
check "the other one is not stopped" alive "$other"
stop_all

echo "root's own node whose program file was replaced while it ran"
folder e
run_as 0 ./node --config-file config.pruned.ini
install -m 755 "$top/fake" node.new && mv node.new node
rollback
check "it is stopped" gone "$pid"
check "it starts again with its own configuration" started_with --config-file config.pruned.ini
stop_all

echo "a folder of another user: that user updates it, without root"
folder h
chown -R "$stranger" "$here"
run_as "$stranger" ./node --config-file config.pruned.ini
: > started.txt
setpriv --reuid "$stranger" --clear-groups ./update.sh --rollback --yes > "$top/out.txt" 2>&1 || true
sleep 0.5
check "the node is stopped" gone "$pid"
check "it starts again as that user, with its own configuration" [ "$(cat started.txt)" = "uid=$stranger --config-file config.pruned.ini" ]
stop_all

echo "the same folder, updated by root while the node runs in a terminal"
folder i
chown -R "$stranger" "$here"
run_as "$stranger" ./node --config-file config.pruned.ini
rollback
check "root asks to stop it first" grep -q "not as a service: stop it first" "$top/out.txt"
check "it is not stopped" alive "$pid"
stop_all

echo "root's node with a database folder of its own"
folder n
mkdir db
run_as 0 ./node --db-path db --config-file=config.ini
rollback
check "it starts again with the same options" started_with --db-path db --config-file=config.ini
stop_all

echo "another user keeps db/.lock locked"
folder p
mkdir db; touch db/.lock
run_as 0 ./node --config-file config.pruned.ini; own=$pid
setpriv --reuid "$stranger" --clear-groups flock db/.lock sleep 30 & pids+=("$!"); locker=$!
sleep 0.5
rollback
check "no file is changed" [ -f backup/20260101-000000-1/MANIFEST ]
check "root's node was stopped" gone "$own"
check "it is started again" started_with --config-file config.pruned.ini
pkill -KILL -P "$locker" 2>/dev/null || true; kill -KILL "$locker" 2>/dev/null || true
stop_all

echo "root's node with a configuration outside the folder"
folder j
run_as 0 ./node --config-file "$top/outside.ini"
rollback
check "it is stopped" gone "$pid"
check "root does not start it by itself" nothing_started
check "it says so" grep -q "start it yourself" "$top/out.txt"
stop_all

echo "root's node with a configuration in the folder that another user owns"
folder k
touch theirs.ini; chown "$stranger" theirs.ini
run_as 0 ./node --config-file theirs.ini
rollback
check "root does not start it by itself" nothing_started
stop_all

echo "the folder's program is set-uid root and another user runs it"
folder l
chmod 4755 node
run_as "$stranger" "$here/node" --config-file config.pruned.ini
rollback
check "it is not stopped" alive "$pid"
check "nothing is started" nothing_started
stop_all

if mkdir -p "$cg/system.slice/$unit" "$cg/update-test-$$/system.slice/$unit" 2>/dev/null && [ -f "$cg/system.slice/$unit/cgroup.procs" ]; then
    echo "the node runs as a system service, under its own user"
    folder f
    run_as "$stranger" "$here/node" --config-file config.ini
    echo "$pid" > "$cg/system.slice/$unit/cgroup.procs"; echo "$pid" | tee "$top/unit.pid" > "$top/main.pid"
    rollback
    check "the service is stopped and started" [ "$(tr '\n' ' ' < "$top/systemctl.txt")" = "stop $unit start $unit " ]
    check "nothing else is started" nothing_started
    stop_all

    echo "another service's process runs the folder's node program"
    folder m
    run_as "$stranger" "$here/node" --config-file config.ini
    echo "$pid" > "$cg/system.slice/$unit/cgroup.procs"; echo "$pid" > "$top/unit.pid"; echo 1 > "$top/main.pid"
    rollback
    check "that service is not touched" [ ! -s "$top/systemctl.txt" ]
    stop_all

    echo "root's node started by another service (cron, say)"
    folder o
    run_as 0 ./node --config-file config.pruned.ini
    echo "$pid" > "$cg/system.slice/$unit/cgroup.procs"; echo "$pid" > "$top/unit.pid"; echo 1 > "$top/main.pid"
    rollback
    check "that service is not touched" [ ! -s "$top/systemctl.txt" ]
    check "the node is stopped" gone "$pid"
    check "it starts again with its own configuration" started_with --config-file config.pruned.ini
    stop_all

    echo "another user's process in a cgroup that only looks like a system service"
    folder g
    run_as "$stranger" "$here/node" --config-file config.ini
    echo "$pid" > "$cg/update-test-$$/system.slice/$unit/cgroup.procs"; echo "$pid" | tee "$top/unit.pid" > "$top/main.pid"
    rollback
    check "no service is touched" [ ! -s "$top/systemctl.txt" ]
    check "it is not stopped" alive "$pid"
    stop_all
else
    echo "SKIPPED: the service cases (no writable cgroup v2)"
fi

[ "$failures" = 0 ] || { echo "$failures check(s) failed"; exit 1; }
echo "all passed"
