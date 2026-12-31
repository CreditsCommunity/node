#!/usr/bin/env bash
# Updates the node in this folder to the latest community release, keeping its configuration.
#
#   ./update.sh                    asks before each change, showing the default: Enter keeps it
#   ./update.sh --check            says which release is installed and which is the latest, and stops
#   ./update.sh --yes              no questions: the defaults, nothing cleaned (for scripts and cron)
#   ./update.sh --version 20.5.2   a given release instead of the latest (an older one needs --force)
#   ./update.sh --package FILE     a package already downloaded (its SHA256SUMS next to it is checked)
#   ./update.sh --clean LIST       with --yes: what to delete, comma separated: chain,peers,logs,backups
#   ./update.sh --rollback         puts back the files the last update replaced
#   ./update.sh --no-start         does not start the node afterwards
#
# What it does, in order:
#   1. finds the release for this system (Linux x64, glibc 2.31 or later; Windows has update.ps1;
#      macOS Apple Silicon), downloads it and checks it against the release's SHA256SUMS;
#   2. stops the node of this folder (its systemd service, or the process) and its contract executor;
#   3. replaces the program files (node, executor jars, JDK, wallet, scripts, guides), keeping the
#      replaced ones in backup/<version>-<date>/ with a list of what changed (--rollback reads it);
#   4. brings the package's configuration changes into config.ini (and config.pruned.ini): keys that
#      are new, defaults the package changed and you had not, and asks about the rest; the lists the
#      package ships (known_hosts.txt, community_bootstrap.txt...) likewise. [storage], [snapshot],
#      [community_bootstrap] and the executor's keys are the set-up's (step 6);
#   5. offers a clean start: tick what to delete (the chain data, the peers it learned, the logs,
#      the backups of older updates);
#   6. runs the package's set-up (setup.sh): Enter keeps every current answer, it lines the executor
#      up with the new jars, and on an emptied folder asks how to get the chain (the snapshot);
#   7. starts the node again the way it ran (its service, or the same command).
#
# Never touched: the node's keys (NodePrivate.txt, NodePublic.txt) and the wallet's accounts. The
# data (db/, qs/, caches/) only when you tick it at step 5.
#
# Run with sudo in a folder another user owns (/opt/credits of the user credits, say), root only
# stops and starts the node's systemd service: the update itself runs as that user.
# Exit codes: 0 done (or nothing to do), 1 nothing was changed, 2 wrong options, 3 the folder was
# changed but the update did not finish (run ./setup.sh, or ./update.sh --rollback).
#
# Runs with the bash of Linux and of macOS (3.2).
set -eu

repo=${CREDITS_UPDATE_REPO:-CreditsCommunity/node}
tag_prefix=community-v4.2.532-community.

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }

orig_args=("$@")
self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
mode=update yes=no force=no start_after=yes want_version= package= clean_list= clean_given=no dir=
while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check ;;
        --rollback) mode=rollback ;;
        --yes|-y) yes=yes ;;
        --force) force=yes ;;
        --no-start) start_after=no ;;
        --version) [ $# -ge 2 ] || usage; want_version=$2; shift ;;
        --package) [ $# -ge 2 ] || usage; package=$2; shift ;;
        --clean) [ $# -ge 2 ] || usage; clean_list=$2; clean_given=yes; shift ;;
        --dir) [ $# -ge 2 ] || usage; dir=$2; shift ;;
        -h|--help) usage 0 ;;
        *) echo "unknown option: $1"; usage ;;
    esac
    shift
done
case "$package" in ""|/*) ;; *) package=$(pwd)/$package ;; esac

# the folder: --dir, else this script's folder when it holds a node, else the current one
if [ -z "$dir" ]; then
    dir=$(cd "$(dirname "$0")" && pwd)
    [ -x "$dir/node" ] || dir=$(pwd)
fi
cd "$dir"
here=$(pwd -P)
[ -x node ] || { echo "No node binary in $here: run update.sh in the csnode folder of the node (or --dir FOLDER)."; exit 1; }
[ -f config.ini ] || { echo "No config.ini in $here: this is not a node folder."; exit 1; }
[ ! -f /.dockerenv ] || { echo "This runs inside a container: update the Docker image instead (docker compose pull)."; exit 1; }

# root: in a root-owned folder (others must not be able to write to it) the update runs as root; in a
# folder another user owns, root only stops and starts the node's service and the update itself
# runs as that user (below), so nothing there is written, deleted or started as root
owner_uid=$(ls -nd . | awk '{ print $3 }')
owner_gid=$(ls -nd . | awk '{ print $4 }')
as_root=no
if [ "$(id -u)" = 0 ]; then
    as_root=yes
    if [ "$owner_uid" = 0 ]; then
        case "$(ls -ld . | cut -c6,9)" in
            *w*) echo "This folder is owned by root but others can write to it: fix its permissions (chmod go-w) first."; exit 1 ;;
        esac
    fi
fi
for d in backup .update; do
    [ ! -L "$d" ] || { echo "$d is a symbolic link: remove it first."; exit 1; }
done

# ask "question" default choice... -> $answer (the first letters are enough)
ask() {
    local question=$1 default=$2 reply c
    shift 2
    while :; do
        if [ "$yes" = yes ]; then
            answer=$default
            echo "$question [$default]: $default"
            return
        fi
        printf '%s [%s]: ' "$question" "$default"
        read -r reply || reply=
        reply=$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
        [ -n "$reply" ] || { answer=$default; return; }
        for c in "$@"; do [ "$c" != "$reply" ] || { answer=$c; return; }; done
        for c in "$@"; do case "$c" in "$reply"*) answer=$c; return ;; esac; done
        echo "  Please answer one of: $*"
    done
}

# vercmp A B -> prints -1, 0 or 1 comparing the numbers of two versions (4.2.532-community.20.5.2)
vercmp() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, x, /[^0-9]+/); nb = split(b, y, /[^0-9]+/); n = na > nb ? na : nb
        for (i = 1; i <= n; i++) { p = x[i] + 0; q = y[i] + 0; if (p < q) { print -1; exit } if (p > q) { print 1; exit } }
        print 0 }'
}

fetch() { # fetch URL FILE (GITHUB_TOKEN, when set, raises GitHub's limit on API reads with curl; the
    # header is read from a file descriptor, never put on a command line that ps shows)
    if command -v curl >/dev/null 2>&1; then
        case "$1" in
            https://api.github.com/*) if [ -n "${GITHUB_TOKEN:-}" ]; then
                curl -fsSL --retry 3 -H @<(printf 'Authorization: Bearer %s\n' "$GITHUB_TOKEN") -o "$2" "$1"; return; fi ;;
        esac
        curl -fsSL --retry 3 -o "$2" "$1"
    elif command -v wget >/dev/null 2>&1; then wget -q -O "$2" "$1"
    else echo "Neither curl nor wget is installed."; return 1; fi
}
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'
    else shasum -a 256 "$1" | awk '{ print $1 }'; fi
}

installed=$(tr -d '[:space:]' < VERSION 2>/dev/null || true)
[ -n "$installed" ] || installed=unknown

# --- the running node ----------------------------------------------------------------------------
# the node process of this folder (its working folder or its binary is here), its systemd unit, and
# the command it was started with (to start it again the same way)
node_pid= node_unit= node_cmd=()
unit_of() { # the system service a process belongs to (the path from its start: a user can make cgroups
    # named system.slice/... below their own)
    [ ! -r "/proc/$1/cgroup" ] || sed -n 's#^[0-9]*:[^:]*:/system\.slice/\([^/]*\.service\)$#\1#p' "/proc/$1/cgroup" | head -1
}
own_unit() { # own_unit <pid>: that service, when it is the node's: the node is its main process, or it works in
    # this folder or starts something of it. A node started by cron, say, is in cron's service.
    local unit
    unit=$(unit_of "$1")
    [ -n "$unit" ] || return 0
    if [ "$(systemctl show --property MainPID --value "$unit" 2>/dev/null)" = "$1" ] \
        || [ "$(systemctl show --property WorkingDirectory --value "$unit" 2>/dev/null)" = "$here" ]; then echo "$unit"; return 0; fi
    case "$(systemctl show --property ExecStart --value "$unit" 2>/dev/null)" in *"$here/"*) echo "$unit" ;; esac
}
uids_of() { # its users: real, effective, saved, file system (a set-uid program keeps the real one of who
    # started it; not the owner of /proc/<pid>, which a process can turn into root)
    if [ -r "/proc/$1/status" ]; then awk '/^Uid:/ { print $2, $3, $4, $5 }' "/proc/$1/status"
    else ps -o ruid= -o uid= -p "$1"; fi
}
# trusted_node <pid> <its program>: for root a process called node in this folder is not enough, anybody
# can start one. It must run this folder's program, and as root or the folder's owner, or in the
# node's own system service (any user).
trusted_node() {
    [ "$as_root" = yes ] || return 0
    case "$2" in "$here/node"|"$here/node (deleted)") ;; *) return 1 ;; esac
    local u uids ok=yes
    uids=$(uids_of "$1")
    [ -n "$uids" ] || return 1
    for u in $uids; do case "$u" in 0|"$owner_uid") ;; *) ok=no ;; esac; done
    [ "$ok" = no ] || return 0
    [ -n "$(own_unit "$1")" ]
}
# plain_command: root starts again only a command made of these options with names in this folder that
# are root's own. The command line was read from a process, which can change between two reads.
plain_command() {
    local i=1 v
    while [ $i -lt ${#node_cmd[@]} ]; do
        case "${node_cmd[$i]}" in
            --config-file|--db-path) i=$((i + 1)); v=${node_cmd[$i]:-} ;;
            --config-file=*|--db-path=*) v=${node_cmd[$i]#*=} ;;
            *) return 1 ;;
        esac
        case "$v" in ""|-*|.|..|*/*) return 1 ;; esac
        [ -e "$v" ] && [ ! -L "$v" ] && [ "$(ls -nd "$v" | awk '{ print $3 }')" = 0 ] || return 1
        i=$((i + 1))
    done
}
find_node() {
    node_pid= node_unit=
    local p cwd exe
    for p in $(pgrep -x node 2>/dev/null || true); do
        if [ -d /proc/$p ]; then
            cwd=$(readlink /proc/$p/cwd 2>/dev/null || true)
            exe=$(readlink /proc/$p/exe 2>/dev/null || true)
        else
            cwd=$(lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
            exe=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
        fi
        if [ "$cwd" = "$here" ] || [ "$exe" = "$here/node" ]; then
            trusted_node "$p" "$exe" || continue
            node_pid=$p
            break
        fi
    done
    [ -n "$node_pid" ] || return 0
    node_unit=$(own_unit "$node_pid")
    node_cmd=()
    if [ -r /proc/$node_pid/cmdline ]; then
        while IFS= read -r -d '' a; do node_cmd+=("$a"); done < /proc/$node_pid/cmdline
    else
        # macOS: the arguments as ps shows them (a path with spaces would be split)
        read -r -a node_cmd <<< "$(ps -o args= -p "$node_pid")"
    fi
}
# the contract executor the node started from this folder (it keeps running a short while after the node)
executor_pids() {
    local p cwd
    for p in $(pgrep -f 'contract-executor' 2>/dev/null || true); do
        if [ -d /proc/$p ]; then cwd=$(readlink /proc/$p/cwd 2>/dev/null || true)
        else cwd=$(lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1); fi
        [ "$cwd" != "$here" ] || echo "$p"
    done
}
systemctl_() { if [ "$as_root" = yes ]; then systemctl "$@"; else sudo systemctl "$@"; fi; }

was_running=no
db_locked() { [ -f db/.lock ] && command -v flock >/dev/null 2>&1 && ! flock -n db/.lock true 2>/dev/null; }
stop_node() {
    find_node
    if [ -z "$node_pid" ]; then
        # a node of another user (or in a container) is not visible here, but it holds db/.lock
        if db_locked; then
            echo "A node is using this folder (db/.lock is held) but update.sh cannot see it (another user? a container?)."
            echo "Stop it first, then run update.sh again. Nothing was changed."
            exit 1
        fi
        echo "The node of this folder is not running."
        return 0
    fi
    was_running=yes
    echo "The node is running (pid $node_pid${node_unit:+, service $node_unit}): it stops now and saves its state (up to 5 minutes)."
    if [ -n "$node_unit" ]; then
        systemctl_ stop "$node_unit"
    else
        kill -TERM "$node_pid"
        local i=0
        while kill -0 "$node_pid" 2>/dev/null; do
            i=$((i + 1))
            [ $i -le 300 ] || { echo "The node is still running after 5 minutes: nothing was changed. Stop it, then run update.sh again."; exit 1; }
            sleep 1
        done
    fi
    local e
    for e in $(executor_pids); do kill -TERM "$e" 2>/dev/null || true; done
    sleep 2
    for e in $(executor_pids); do kill -KILL "$e" 2>/dev/null || true; done
    if db_locked; then
        echo "Stopped, but another process still holds db/.lock: stop it (lslocks shows it), then run update.sh again."
        echo "No file was changed: the node starts again as it was."
        start_node
        exit 1
    fi
    echo "Stopped."
}

start_node() {
    local cfg=config.ini
    [ "$start_after" = yes ] || { echo "Start the node with: cd \"$here\" && ./node --config-file $cfg"; return 0; }
    if [ -n "$node_unit" ]; then
        echo "Starting the service $node_unit..."
        systemctl_ start "$node_unit"
        echo "Started: journalctl -u $node_unit -f shows its output; its log is in $here/log/."
        return 0
    fi
    if [ "$as_root" = yes ] && ! plain_command; then
        echo "The node was started with options that root does not repeat by itself: start it yourself."
        printf 'It ran in %s as:' "$here"; printf ' %q' "${node_cmd[@]}"; echo
        return 0
    fi
    local default=no
    [ "$was_running" = no ] || default=yes
    ask "Start the node now? (yes/no)" "$default" yes no
    if [ "$answer" = no ]; then
        if [ ${#node_cmd[@]} -gt 0 ]; then echo "Start it as before: cd \"$here\" && ${node_cmd[*]}"
        else echo "Start it with: cd \"$here\" && ./node --config-file $cfg"; fi
        return 0
    fi
    [ ${#node_cmd[@]} -gt 0 ] || node_cmd=(./node --config-file "$cfg")
    node_cmd[0]=./node
    if [ "$yes" = yes ]; then
        # no terminal to keep it in: in the background, its console output in node-console.log
        nohup "${node_cmd[@]}" >> node-console.log 2>&1 < /dev/null &
        echo "Started in the background (pid $!), console output in $here/node-console.log."
    else
        echo "Starting the node (Ctrl+C stops it and saves its state)..."
        exec "${node_cmd[@]}"
    fi
}

# --- root in a folder another user owns ----------------------------------------------------------
if [ "$as_root" = yes ] && [ "$owner_uid" != 0 ] && [ -z "${CREDITS_UPDATE_AS_OWNER:-}" ]; then
    owner_name=$(ls -ld . | awk '{ print $3 }')
    command -v sudo >/dev/null 2>&1 || { echo "This folder belongs to $owner_name: run update.sh as $owner_name."; exit 1; }
    unit=
    if [ "$mode" != check ]; then
        find_node
        if [ -n "$node_pid" ] && [ -n "$node_unit" ]; then
            echo "The node runs as the service $node_unit: it stops now and saves its state (up to 5 minutes)."
            systemctl stop "$node_unit"
            unit=$node_unit
        elif [ -n "$node_pid" ]; then
            echo "The node of this folder is running (pid $node_pid), not as a service: stop it first (Ctrl+C in its"
            echo "terminal, or kill -TERM $node_pid), then run update.sh again. Nothing was changed."
            exit 1
        fi
    fi
    echo "This folder belongs to $owner_name: the update continues as $owner_name."
    rc=0
    # the environment is passed by sudo itself (--preserve-env), not on the command line
    export CREDITS_UPDATE_AS_OWNER=1
    keep=CREDITS_UPDATE_AS_OWNER
    [ -z "${CREDITS_WALLET_HOME:-}" ] || keep="$keep,CREDITS_WALLET_HOME"
    [ -z "${GITHUB_TOKEN:-}" ] || keep="$keep,GITHUB_TOKEN"
    sudo --preserve-env="$keep" -u "#$owner_uid" -H "$self" ${orig_args[@]+"${orig_args[@]}"} --no-start || rc=$?
    if [ -n "$unit" ]; then
        # exit code 3: the update changed the folder but did not finish (the service stays stopped)
        if [ "$rc" != 3 ] && [ "$start_after" = yes ]; then
            echo "Starting the service $unit..."
            systemctl start "$unit"
            echo "Started: journalctl -u $unit -f shows its output."
        else
            echo "The service $unit stays stopped: systemctl start $unit once the folder is right."
        fi
    fi
    exit "$rc"
fi

# --- rollback ------------------------------------------------------------------------------------
if [ "$mode" = rollback ]; then
    # the newest backup/<date>-<version> that has not been rolled back
    last=$(ls -d backup/*/ 2>/dev/null | sed 's#/$##' | while read -r b; do [ ! -f "$b/MANIFEST" ] || echo "$b"; done | sort | tail -1)
    [ -n "$last" ] || { echo "No update to roll back (backup/ holds none)."; exit 1; }
    from=$(sed -n 's/^from //p' "$last/MANIFEST") to=$(sed -n 's/^to //p' "$last/MANIFEST")
    echo "The last update went from $from to $to ($last)."
    echo "Rolling back puts back the files it replaced and its configuration; data deleted by a clean start is not restored."
    # --rollback --yes: asked for on the command line
    ask "Roll back to $from? (yes/no)" "$yes" yes no
    [ "$answer" = yes ] || exit 0
    stop_node
    while read -r kind path; do
        # the update writes top-level names of this folder only
        case "$path" in ""|.|..|*/*) [ "$kind" = from ] || [ "$kind" = to ] || echo "skipped: $kind $path"; continue ;; esac
        case "$kind" in
            added)    rm -rf -- "$path"; echo "removed $path" ;;
            replaced) rm -rf -- "$path"; mv -- "$last/files/$path" "$path"; echo "restored $path" ;;
        esac
    done < "$last/MANIFEST"
    # the package's files of the release rolled back to (none when it came before update.sh)
    rm -rf .update
    [ ! -d "$last/templates" ] || mv "$last/templates" .update
    mv "$last/MANIFEST" "$last/MANIFEST.rolled-back"
    echo "Back to $(cat VERSION 2>/dev/null || echo "$from")."
    start_node
    exit 0
fi

# --- 1. the release ------------------------------------------------------------------------------
asset_suffix=
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)
        glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{ print $2 }')
        [ -n "$glibc" ] || glibc=$(ldd --version 2>/dev/null | head -1 | awk '{ print $NF }')
        if [ "$(vercmp "${glibc:-0}" 2.38)" -ge 0 ]; then asset_suffix=linux-x64.tar.gz
        elif [ "$(vercmp "${glibc:-0}" 2.31)" -ge 0 ]; then asset_suffix=linux-x64-glibc2.31.tar.gz
        elif [ -z "$package" ]; then echo "This system has glibc ${glibc:-unknown}: the packages need 2.31 or later (Ubuntu 20.04, Debian 11)."; exit 1; fi ;;
    Darwin-arm64) asset_suffix=macos-arm64.tar.gz ;;
    *) [ -n "$package" ] || { echo "No package for $(uname -s) $(uname -m): build the node from source (README.md)."; exit 1; } ;;
esac

work=
cleanup() { [ -z "$work" ] || rm -rf "$work"; }
trap cleanup EXIT

if [ -z "$package" ]; then
    case "$want_version" in
        "") ;;
        community-v*) want_version=${want_version#$tag_prefix} ;;
        4.2.532-community.*) want_version=${want_version#4.2.532-community.} ;;
    esac
    work=$(mktemp -d ./.update-XXXXXX)
    echo "Looking for the release on github.com/$repo..."
    fetch "https://api.github.com/repos/$repo/releases?per_page=40" "$work/releases.json" \
        || { echo "Could not read the releases from GitHub."; exit 1; }
    # tag, prerelease and the download links of each release, newest first
    tr ',' '\n' < "$work/releases.json" | awk '
        /"tag_name":/ { gsub(/.*"tag_name": *"|".*/, ""); tag = $0; pre = 0 }
        /"prerelease": *true/ { pre = 1 }
        /"browser_download_url":/ { gsub(/.*"browser_download_url": *"|".*/, ""); print tag, pre, $0 }
    ' > "$work/assets"
    tag= url= newest=
    while read -r t pre u; do
        case "$t" in "$tag_prefix"*) ;; *) continue ;; esac
        [ "$pre" = 0 ] || continue
        [ -n "$newest" ] || newest=$t
        if [ -n "$want_version" ] && [ "$t" != "$tag_prefix$want_version" ]; then continue; fi
        case "$u" in *"-$asset_suffix") tag=$t; url=$u; break ;; esac
    done < "$work/assets"
    [ -n "$newest" ] || { echo "No community release found on github.com/$repo."; exit 1; }
    if [ -z "$url" ]; then
        if [ -n "$want_version" ]; then echo "The release $want_version has no package for this system ($asset_suffix)."
        else echo "No recent release has a package for this system ($asset_suffix)."; fi
        exit 1
    fi
    version=${tag#community-v}
    if [ "$mode" = check ]; then
        echo "installed: $installed"
        echo "latest:    ${newest#community-v}"
        if [ -n "$want_version" ]; then echo "asked for: $version"
        elif [ "$tag" != "$newest" ]; then echo "for this system: $version (the latest release has no $asset_suffix package)"; fi
        case "$(vercmp "$installed" "$version")" in
            -1) echo "An update is available: ./update.sh" ;;
            *)  echo "Up to date." ;;
        esac
        exit 0
    fi
    [ -n "$want_version" ] || [ "$tag" = "$newest" ] || echo "The latest release (${newest#community-v}) has no package for this system: the newest that has one is $version."
else
    [ "$mode" = update ] || { echo "--check reads GitHub: not with --package."; exit 2; }
    [ -f "$package" ] || { echo "$package is not a file."; exit 1; }
    version=
fi

if [ -n "${version:-}" ] && [ "$force" = no ]; then
    case "$(vercmp "$installed" "$version")" in
        0) echo "This folder runs $installed already: nothing to update (--force reinstalls it)."; exit 0 ;;
        1) echo "This folder runs $installed, newer than $version: --force installs the older one."; exit 1 ;;
    esac
fi

[ -n "$work" ] || work=$(mktemp -d ./.update-XXXXXX)
if [ -z "$package" ]; then
    name=${url##*/}
    echo "Downloading $name..."
    fetch "$url" "$work/$name" || { echo "The download failed: nothing was changed."; exit 1; }
    # the release's checksum files (SHA256SUMS, and SHA256SUMS-windows-macos or the like)
    : > "$work/sums"
    while read -r t pre u; do
        [ "$t" = "$tag" ] || continue
        case "${u##*/}" in SHA256SUMS*) fetch "$u" "$work/sums.part" && cat "$work/sums.part" >> "$work/sums" ;; esac
    done < "$work/assets"
    want=$(awk -v n="$name" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1; exit }' "$work/sums")
    [ -n "$want" ] || { echo "The release has no checksum for $name: nothing was changed."; exit 1; }
    [ "$(sha256 "$work/$name")" = "$want" ] || { echo "$name does not match the release's checksum: nothing was changed."; exit 1; }
    echo "Checksum verified (SHA256 $want)."
    package=$work/$name
else
    name=${package##*/}
    sums=$(ls "$(dirname "$package")"/SHA256SUMS* 2>/dev/null || true)
    want=
    [ -z "$sums" ] || want=$(cat $sums | awk -v n="$name" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1; exit }')
    if [ -n "$want" ]; then
        [ "$(sha256 "$package")" = "$want" ] || { echo "$name does not match its SHA256SUMS: nothing was changed."; exit 1; }
        echo "Checksum verified (SHA256 $want)."
    else
        echo "No SHA256SUMS next to $name lists it: the package is not checked."
        ask "Install it anyway? (yes/no)" no yes no
        [ "$answer" = yes ] || exit 1
    fi
fi

echo "Extracting..."
mkdir "$work/x"
case "$package" in
    *.zip) unzip -q "$package" -d "$work/x" ;;
    *)     tar -xzf "$package" -C "$work/x" ;;
esac
new=$work/x/csnode
[ -x "$new/node" ] && [ -f "$new/config.ini" ] || { echo "$name does not hold a csnode folder with a node: nothing was changed."; exit 1; }
new_version=$(tr -d '[:space:]' < "$new/VERSION" 2>/dev/null || echo unknown)
if [ -z "${version:-}" ] && [ "$force" = no ]; then
    case "$(vercmp "$installed" "$new_version")" in
        0) echo "This folder runs $installed already: nothing to update (--force reinstalls it)."; exit 0 ;;
        1) echo "This folder runs $installed, newer than the package's $new_version: --force installs it."; exit 1 ;;
    esac
fi
echo
echo "Update: $installed -> $new_version"
free_kb=$(df -Pk . | awk 'NR == 2 { print $4 }')
need_kb=$(du -sk "$new" | awk '{ print $1 * 2 }')
[ "${free_kb:-0}" -ge "$need_kb" ] || { echo "Not enough free space here: about $((need_kb / 1024)) MB are needed. Nothing was changed."; exit 1; }
ask "Go on? (yes/no)" yes yes no
[ "$answer" = yes ] || exit 0

# --- 2. stop -------------------------------------------------------------------------------------
echo
stop_node

# --- 3. the program files ------------------------------------------------------------------------
stamp=$(date +%Y%m%d-%H%M%S)
bk=backup/$stamp-$installed
mkdir -p "$bk/files"
{ echo "from $installed"; echo "to $new_version"; } > "$bk/MANIFEST"

# the files the update brings in place of the folder's own; the configuration (config*.ini) and the
# lists (below) are merged instead, the keys and the data are never in a package
lists="known_hosts.txt community_bootstrap.txt default_confidants.txt settings.properties snapshot_sources.txt"
is_list() { case " $lists " in *" $1 "*) return 0 ;; esac; return 1; }
replace() { # replace <path in the package>: the old one (file or folder) to the backup, the new one in place
    local p=$1
    if [ -e "$p" ] || [ -L "$p" ]; then
        mkdir -p "$bk/files/$(dirname "$p")"
        mv -- "$p" "$bk/files/$p"
        echo "replaced $p" >> "$bk/MANIFEST"
    else
        echo "added $p" >> "$bk/MANIFEST"
    fi
    mkdir -p "$(dirname "$p")"
    mv -- "$new/$p" "$p"
}
echo
echo "3. Program files"
for f in $(cd "$new" && ls -A); do
    case "$f" in
        NodePrivate.txt|NodePublic.txt|wallet.toml|db|qs|caches|log) continue ;;
        config.ini|config.pruned.ini) continue ;;
    esac
    is_list "$f" && continue
    if [ -d "$new/$f" ]; then
        if [ -d "$f" ] && diff -rq "$new/$f" "$f" > /dev/null 2>&1; then
            echo "  $f/: unchanged"
            continue
        fi
    elif [ -f "$f" ] && cmp -s "$new/$f" "$f"; then
        continue
    fi
    replace "$f"
    echo "  $f$([ -d "$f" ] && echo /)"
done
echo "  (the replaced files are in $bk)"

# --- 4. configuration ----------------------------------------------------------------------------
# .update/ keeps the package's own configuration of the installed release: a value still equal to the
# package's old one follows the package; one you changed is yours (asked when the package changed it)
mkdir -p .update
if [ -d .update ] && [ -n "$(ls -A .update 2>/dev/null)" ]; then cp -pR .update "$bk/templates"; fi

ini_flat() { # section<TAB>key<TAB>value of an ini file (comments and blank lines left out)
    [ -f "$1" ] || return 0
    tr -d '\r' < "$1" | awk '
        /^[[:space:]]*[;#]/ || /^[[:space:]]*$/ { next }
        /^[[:space:]]*\[/ { s = $0; gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", s); next }
        /=/ { k = $0; sub(/[[:space:]]*=.*/, "", k); sub(/^[[:space:]]*/, "", k)
              v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v)
              print s "\t" k "\t" v }'
}
ini_get() { ini_flat "$1" | awk -F '\t' -v s="$2" -v k="$3" '$1 == s && $2 == k { v = $3; f = 1 } END { if (f) print "=" v }'; }
ini_set() { # ini_set file section key value: replaces the key, or adds it at the end of the section (made if missing)
    local tmp
    tmp=$(mktemp "./.update-ini-XXXXXX")
    awk -v s="$2" -v k="$3" -v v="$4" '
        function flush() { if (in_s && !done) { print k "=" v; done = 1 } }
        /^[[:space:]]*\[/ { t = $0; gsub(/^[[:space:]]*\[|\][[:space:]]*\r?$/, "", t); flush(); in_s = (t == s) }
        in_s && !/^[[:space:]]*[;#]/ && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { if (!done) print k "=" v; done = 1; next }
        { print }
        END { flush(); if (!done) { print ""; print "[" s "]"; print k "=" v } }
    ' "$1" > "$tmp"
    chmod 644 "$tmp"
    mv -- "$tmp" "$1"
}

merge_ini() { # merge_ini <the folder's file> <the package's new one>
    local cfg=$1 pkg=$2 old=.update/$1 s k v mine prev changed=0
    [ -f "$cfg" ] || return 0
    [ -f "$pkg" ] || return 0
    [ -f "$bk/files/$cfg" ] || { cp -p "$cfg" "$bk/files/$cfg"; echo "replaced $cfg" >> "$bk/MANIFEST"; }
    echo "  $cfg:"
    while IFS="$(printf '\t')" read -r s k v; do
        case "$s" in storage|snapshot|community_bootstrap) continue ;; esac
        case "$s/$k" in api/executor_command|api/executor_commit_min|api/executor_commit_max) continue ;; esac
        mine=$(ini_get "$cfg" "$s" "$k")
        prev=
        [ ! -f "$old" ] || prev=$(ini_get "$old" "$s" "$k")
        [ "$mine" != "=$v" ] || continue
        if [ -z "$mine" ]; then
            if [ -n "$prev" ]; then
                # it was in the package before and you removed it: left out
                continue
            fi
            ask "    [$s] $k=$v is new in this release: add it? (yes/no)" yes yes no
        elif [ -n "$prev" ] && [ "$mine" = "$prev" ]; then
            echo "    [$s] $k: ${prev#=} -> $v (the package's new default; you had not changed it)"
            answer=yes
        elif [ -n "$prev" ] && [ "$prev" = "=$v" ]; then
            continue
        else
            ask "    [$s] $k is ${mine#=} here, $v in the package: take the package's? (yes/no)" no yes no
        fi
        if [ "$answer" = yes ]; then ini_set "$cfg" "$s" "$k" "$v"; changed=1; fi
    done < <(ini_flat "$pkg")
    [ "$changed" = 1 ] || echo "    nothing to change"
}

merge_list() { # merge_list <file>: a list the package ships
    local f=$1 old=.update/$1
    [ -f "$new/$f" ] || return 0
    if [ -f "$f" ] && cmp -s "$f" "$new/$f"; then return 0; fi
    if [ ! -f "$f" ]; then
        replace "$f"; echo "  $f: added"; return 0
    fi
    if [ -f "$old" ] && cmp -s "$f" "$old"; then
        replace "$f"; echo "  $f: the package's new one (you had not changed it)"; return 0
    fi
    if [ "$f" = known_hosts.txt ]; then
        # the package's peers, and the ones you added (lines neither in the package's new list nor
        # in its previous one)
        local extra
        extra=$(tr -d '\r' < "$f" | grep -v '^[[:space:]]*$' | grep -vxF -f <(tr -d '\r' < "$new/$f") \
            | { if [ -f "$old" ]; then grep -vxF -f <(tr -d '\r' < "$old"); else cat; fi; } || true)
        cat "$new/$f" > "$new/$f.merged"
        [ -z "$extra" ] || printf '%s\n' "$extra" >> "$new/$f.merged"
        mv -- "$new/$f.merged" "$new/$f"
        replace "$f"
        echo "  $f: the package's list$([ -z "$extra" ] || echo ", and $(printf '%s\n' "$extra" | wc -l | tr -d ' ') line(s) of yours")"
        return 0
    fi
    echo "  $f differs from the package's:"
    diff "$f" "$new/$f" | sed -n '1,12s/^/      /p' || true
    local default=no
    [ -f "$old" ] || default=yes
    ask "    Take the package's $f (yours goes to the backup)? (yes/no)" "$default" yes no
    if [ "$answer" = yes ]; then replace "$f"; fi
}

echo
echo "4. Configuration"
for f in $lists; do merge_list "$f"; done
merge_ini config.ini "$new/config.ini"
merge_ini config.pruned.ini "$new/config.pruned.ini"
# the package's own files, for the next update
for f in config.ini config.pruned.ini $lists; do
    [ ! -f "$new/$f" ] || cp "$new/$f" ".update/$f"
done

# --- 5. clean start ------------------------------------------------------------------------------
# clean_paths <item>: what each item deletes (the chain data as CREDITS_RESET of the Docker image)
clean_paths() {
    case "$1" in
        chain)   echo "db caches qs roundstat.dat smartcontracts.dat snapshot.json snapshot.verified snapshot.mismatch snapshot.sources.json snapshot-tmp snapshot-download snapshot .storage reorg-episode.json fork-held.json resolve-approved.json" ;;
        peers)   echo "known_peers.json banlist.dat peer-status.json round-lag.json" ;;
        logs)    echo "log debug.log node-console.log" ;;
        backups) ls -d backup/*/ 2>/dev/null | sed 's#/$##' | grep -vxF "$bk" | tr '\n' ' ' ;;
    esac
}
clean_label() {
    case "$1" in
        chain)   echo "the chain data (db/, qs/, caches/...): the node starts over, from a snapshot or block 0" ;;
        peers)   echo "the peers the node learned (known_peers.json, banlist.dat...)" ;;
        logs)    echo "the logs (log/, debug.log)" ;;
        backups) echo "the backups of older updates (backup/)" ;;
    esac
}
size_of() { local p s; s=0; for p in "$@"; do [ ! -e "$p" ] || s=$((s + $(du -sk "$p" 2>/dev/null | awk '{ print $1 }'))); done; echo $((s / 1024)); }
items="chain peers logs backups"
chosen=" "
sizes=
if [ "$clean_given" = yes ]; then
    for c in $(echo "$clean_list" | tr ',' ' '); do
        case " $items " in *" $c "*) chosen="$chosen$c " ;; *) echo "--clean: unknown item $c (one of: $items)"; exit 2 ;; esac
    done
elif [ "$yes" = no ]; then
    echo
    echo "5. Clean start (optional): type a number to tick or untick it, Enter when done"
    for c in $items; do
        # shellcheck disable=SC2046
        sizes="$sizes $(size_of $(clean_paths $c))"
    done
    while :; do
        i=0
        for c in $items; do
            i=$((i + 1))
            mark=" "; case "$chosen" in *" $c "*) mark=x ;; esac
            echo "   [$mark] $i. $(clean_label $c) - $(echo $sizes | cut -d' ' -f$i) MB"
        done
        printf '   Tick (1-4, Enter when done): '
        read -r reply || reply=
        [ -n "$reply" ] || break
        i=0
        for c in $items; do
            i=$((i + 1))
            [ "$reply" = "$i" ] || continue
            case "$chosen" in *" $c "*) chosen=$(echo "$chosen" | sed "s/ $c / /") ;; *) chosen="$chosen$c " ;; esac
        done
    done
fi
if [ "$chosen" != " " ]; then
    paths=
    for c in $chosen; do paths="$paths $(clean_paths "$c")"; done
    echo "   To delete:$chosen($(size_of $paths) MB)"
    case "$chosen" in *" chain "*) echo "   The node's keys and the wallet stay; the chain data cannot be brought back by --rollback." ;; esac
    if [ "$clean_given" = yes ]; then answer=yes; else ask "   Delete them now? (yes/no)" no yes no; fi
    if [ "$answer" = yes ]; then
        for p in $paths; do
            [ -e "$p" ] || [ -L "$p" ] || continue
            rm -rf -- "$p" || { echo "Could not delete $p (permissions?): the update stops here, the new files are in place."; exit 3; }
        done
        echo "   Deleted."
    fi
fi

# --- 6. the set-up -------------------------------------------------------------------------------
# the set-up rewrites the wallet's profile of this node: kept for --rollback
if [ -f wallet.toml ]; then cp -p wallet.toml "$bk/files/wallet.toml"; echo "replaced wallet.toml" >> "$bk/MANIFEST"; fi
echo
echo "6. The set-up of the new release (Enter keeps each current answer)"
setup_ok=yes
if grep -q CREDITS_SETUP_UPDATE setup.sh 2>/dev/null; then
    if [ "$yes" = yes ]; then
        CREDITS_SETUP_UPDATE=1 ./setup.sh --defaults < /dev/null || setup_ok=no
    else
        CREDITS_SETUP_UPDATE=1 ./setup.sh || setup_ok=no
    fi
elif [ "$yes" = no ]; then
    # a release older than update.sh: its set-up asks about the wallet and the start as well
    echo "   This release's set-up also asks about the wallet (answer no to keep it as it is) and about"
    echo "   starting the node: answer no, the update starts it afterwards."
    ./setup.sh || setup_ok=no
else
    echo "   This release's set-up cannot run without questions: run ./setup.sh before starting the node."
    setup_ok=no
fi
if [ "$setup_ok" = no ]; then
    echo
    echo "The update is in place ($new_version) but the set-up did not finish: run ./setup.sh, then start the node."
    echo "(./update.sh --rollback goes back to $installed.)"
    exit 3
fi

# --- 7. start ------------------------------------------------------------------------------------
echo
echo "Updated to $(cat VERSION). The previous files are in $bk (./update.sh --rollback puts them back)."
cleanup; work=
start_node
