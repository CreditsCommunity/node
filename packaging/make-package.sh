#!/usr/bin/env bash
# Assemble a ready-to-run mainnet package of the community node, laid out like the official
# release (csnode/ with the node, the contract executor, its JDK and the configuration).
#
# Usage: make-package.sh <version> <node binary> <executor dir> <jdk dir> <out dir> [known_hosts]
#   executor dir: holds contract-executor.jar and sc-api-support.jar, and contract-executor-core.jar
#                 for executor releases that run as a Java module (then the package ships it with
#                 contract-executor.args, made for the package's JDK by executor-args.sh, and
#                 executor_command starts java with @contract-executor.args instead of -jar)
#   jdk dir:      the java-11-openjdk-11.0.4 directory the release ships (the executor runs and
#                 compiles contracts with it); on Windows and macOS a JDK 11 home for that system
#   PACKAGE_OS:   linux (default), windows (node.exe, a .zip) or macos (Apple Silicon); the JDK
#                 goes to ojdkbuild/java-11-openjdk-11.0.4 on Linux as in the official package,
#                 to jdk/ elsewhere, and executor_command points at it
#   known_hosts:  optional peer list to ship instead of packaging/mainnet/known_hosts.txt
#   WALLET_DIR:   required: the folder packaging/fetch-wallet.sh filled for this system
#                 (credits-wallet or credits-wallet.exe, wallet-guide.md, wallet-guide.it.md)
#
# One package for full and pruned storage: config.ini runs a full node (as the official release),
# config.pruned.ini the same with [storage] for pruned storage on LMDB. Compared with the official
# config.ini: [event_report] is commented out (it reports node events to a fixed address) and
# executor_commit_max accepts the community executor build.
set -euo pipefail

version=$1 node=$2 executor=$3 jdk=$4 out=$5 hosts=${6:-}
here=$(cd "$(dirname "$0")" && pwd)

os=${PACKAGE_OS:-linux}
wallet=${WALLET_DIR:?WALLET_DIR must name the folder packaging/fetch-wallet.sh filled}
case "$os" in
    linux)   exe=node;     javadir=ojdkbuild/java-11-openjdk-11.0.4; java=./ojdkbuild/java-11-openjdk-11.0.4/bin/java
             start=./node; archive="linux-x64${PACKAGE_PLATFORM:+-$PACKAGE_PLATFORM}.tar.gz" ;;
    macos)   exe=node;     javadir=jdk; java=./jdk/bin/java
             start=./node; archive=macos-arm64.tar.gz ;;
    windows) exe=node.exe; javadir=jdk; java='jdk\bin\java.exe'
             start=node.exe; archive=windows-x64.zip ;;
    *) echo "unknown PACKAGE_OS '$os'" >&2; exit 1 ;;
esac

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
dir="$stage/csnode"
mkdir -p "$dir/$(dirname "$javadir")"

install -m 755 "$node" "$dir/$exe"
install -m 644 "$executor/contract-executor.jar" "$executor/sc-api-support.jar" "$dir/"
# an executor that runs as a Java module: its core jar, and the java @argfile of its JVM options made
# from the module list of the JDK the package ships (the file names the jars relative to csnode/)
if [ -f "$executor/contract-executor-core.jar" ]; then
    install -m 644 "$executor/contract-executor-core.jar" "$dir/"
    "$here/executor-args.sh" "$jdk" > "$dir/contract-executor.args"
    launch="@contract-executor.args"
else
    launch="-jar contract-executor.jar"
fi
# the terminal wallet of CreditsCommunity/wallet (packaging/wallet-tag) and its user guide
wexe=credits-wallet
[ "$os" != windows ] || wexe=credits-wallet.exe
install -m 755 "$wallet/$wexe" "$dir/$wexe"
install -m 644 "$wallet/wallet-guide.md" "$wallet/wallet-guide.it.md" "$dir/"
cp -a "$jdk" "$dir/$javadir"
install -m 644 "$here/mainnet/settings.properties" "$here/mainnet/default_confidants.txt" "$dir/"
# the node reads VERSION for the "node" field of the snapshots it builds; a package extracted over an
# older folder corrects it
printf '%s\n' "$version" > "$dir/VERSION"
install -m 644 "${hosts:-$here/mainnet/known_hosts.txt}" "$dir/known_hosts.txt"
# the serving nodes the weekly survey found (ci/known-hosts/snapshot_sources.py), when it has found any
[ ! -f "$here/mainnet/snapshot_sources.txt" ] || install -m 644 "$here/mainnet/snapshot_sources.txt" "$dir/snapshot_sources.txt"
# the community bootstrap fallback's list: the node arms the fallback with it unless config.ini says
# otherwise ([community_bootstrap] enabled=false or confidants=); a folder without it keeps it off
install -m 644 "$here/mainnet/community_bootstrap.txt" "$dir/community_bootstrap.txt"

# the guided set-up (setup.sh, or setup.bat with setup.ps1 on Windows): writes [snapshot] and [storage]
if [ "$os" = windows ]; then
    install -m 644 "$here/setup/setup.bat" "$here/setup/setup.ps1" "$here/setup/update.bat" "$here/setup/update.ps1" "$dir/"
    setup=setup.bat
    update=update.bat
    setup_files="setup.bat, setup.ps1"
else
    install -m 755 "$here/setup/setup.sh" "$here/setup/update.sh" "$dir/"
    setup=./setup.sh
    update=./update.sh
    setup_files=setup.sh
    # a systemd unit to run the node as a service on Linux (instructions inside)
    [ "$os" != linux ] || install -m 644 "$here/systemd/credits-node.service" "$dir/"
fi

# the node accepts an executor only within [executor_commit_min, executor_commit_max], and the
# executor reports its git commit count, which our fixes raised above the release's 1518
commits=$(unzip -p "$executor/contract-executor.jar" git.properties | sed -n 's/^git.total.commit.count=//p' | tr -d '\r')
[ -n "$commits" ] || { echo "no git.total.commit.count in contract-executor.jar" >&2; exit 1; }

# the java path from the environment: awk -v would read the backslashes of the Windows path; the
# JVM's memory options of the template are kept, the launch (-jar or the @argfile) follows the executor
JAVA_CMD=$java awk -v commits="$commits" -v launch="$launch" '
    /^\[/ { section = $0 }
    section == "[event_report]" && !/^;/ && NF { print ";" $0; next }
    /^executor_commit_max=/ { print "executor_commit_max=" commits; next }
    /^executor_command=/ {
        n = split(substr($0, index($0, " ") + 1), a, " "); opts = ""
        for (k = 1; k <= n; k++) {
            if (a[k] == "-jar") { k++; continue }
            if (substr(a[k], 1, 1) == "@") continue
            opts = opts " " a[k]
        }
        print "executor_command=" ENVIRON["JAVA_CMD"] opts " " launch; next
    }
    { print }
' "$here/mainnet/config.ini" > "$dir/config.ini"
grep -qF "executor_command=$java -Xmx" "$dir/config.ini" || { echo "executor_command not rewritten" >&2; exit 1; }
grep -q "^executor_command=.* $launch\$" "$dir/config.ini" || { echo "executor_command does not end with $launch" >&2; exit 1; }
if [ "$launch" != "-jar contract-executor.jar" ]; then
    grep -q '^-m com.credits.contract.executor/' "$dir/contract-executor.args" || { echo "contract-executor.args incomplete" >&2; exit 1; }
    # on Linux the package's own java checks that the module list resolves (a missing or extra module
    # stops the JVM before it starts)
    if [ "$os" = linux ] && [ -x "$dir/$javadir/bin/java" ]; then
        mods=$(sed -n 's/^--limit-modules //p' "$dir/contract-executor.args")
        "$dir/$javadir/bin/java" --limit-modules "$mods" --add-modules ALL-DEFAULT --list-modules > /dev/null \
            || { echo "the module list of contract-executor.args does not resolve on $jdk" >&2; exit 1; }
    fi
fi

cp "$dir/config.ini" "$dir/config.pruned.ini"
cat >> "$dir/config.pruned.ini" <<'INI'

[storage]
; pruned storage: only recent blocks are kept (from the last checkpoint but one), in an LMDB
; database that reuses freed space. On an empty database the node starts from a snapshot: the
; published one with --download-snapshot, otherwise one from its neighbours ([snapshot] fetch=auto,
; the default); it syncs from block 0 only when no snapshot comes within fetch_wait (10 minutes)
checkpoint_every=100000
checkpoint_keep=2
prune_keep_blocks=1000
block_db=lmdb
INI

core_files= module_note=
if [ -f "$dir/contract-executor-core.jar" ]; then
    core_files=", contract-executor-core.jar, contract-executor.args"
    module_note="
  The community executor runs as a Java module with a fixed set of JVM options: with
  contract-executor-core.jar in the folder, executor_command starts java with @contract-executor.args
  (the options, made for the folder's JDK) instead of -jar contract-executor.jar, and the executor
  does not start with -jar. The set-up writes executor_command and contract-executor.args to match
  the jars in the folder (the official build 1518 keeps -jar contract-executor.jar)."
fi
cat > "$dir/README-COMMUNITY.txt" <<EOF
Credits node, community build $version

Built from https://github.com/CreditsCommunity/node and https://github.com/CreditsCommunity/contract-executor.
Node protocol version 532, compatible with the mainnet release 4.2.532.
Runs on: ${PACKAGE_RUNS_ON:-Linux x86-64 with glibc 2.38 or later (Ubuntu 24.04, Debian 13 and later)}.

Differences from the official package:
- config.ini: [event_report] is commented out; executor_commit_max=$commits accepts the
  community executor (build $commits instead of 1518).
- config.pruned.ini: the same with [storage] for pruned storage on LMDB (only recent blocks).
- The executor listens on 127.0.0.1 only (contract.executor.host in settings.properties
  changes it). Keep port 9080 closed to other hosts anyway.
- The node itself: same protocol and database format by default, new opt-in storage options,
  fixes and a state digest in the log. What changes from the official node:
  https://github.com/CreditsCommunity/node/blob/master/docs/differences.md
- community_bootstrap.txt: the keys of the mainnet nodes that run the community node. With it the
  node arms the community bootstrap fallback: if every official node stops and no block comes for
  20 minutes, more than half of these nodes (and at least 4) may restart the network (the log says
  "COMMUNITY BOOTSTRAP: fallback armed" at the start). The set-up asks; [community_bootstrap]
  enabled=false in config.ini turns it off. A folder without the file (an official one) keeps it off.

Changing the block database (db_backend)
- The node recognises the format of an existing db/ folder. If config.ini asks for another one, it
  offers to convert it (from a terminal), or stops and explains how (without a terminal). Run
  ./node --convert-only to convert and exit, or ./node --convert-db to convert and start.
  Stop the node before converting. The conversion goes batch by batch and needs about 1 GB
  free beyond the database when converting from berkeleydb; about the size of the database
  again when converting from lmdb (its files do not shrink until the conversion ends); up to 4
  times the size of the database when converting from rocksdb, which compresses its blocks. The
  node checks the free space first. If interrupted it resumes at the next start. Checkpoints
  and the transaction index are kept, so the node quick-starts afterwards. The official node
  only reads berkeleydb: convert back before running it on this folder. In Docker, use
  CREDITS_CONVERT_DB=yes. Every [storage] setting and the conversion in detail: https://github.com/CreditsCommunity/node/blob/master/docs/storage.md

First time: cd csnode && $setup
  asks a few questions (pruned or full, database, snapshot, sharing, contract executor, wallet and
  token cache; Enter keeps each default), writes config.ini (the previous one is kept as
  config.ini.bak-<date>), can create or import a wallet account, and starts the node.

Wallet: $wexe, the terminal wallet of https://github.com/CreditsCommunity/wallet
  (release ${WALLET_TAG:-$(tr -d '[:space:]' < "$here/wallet-tag")}). It keeps your keys on this machine, encrypted, signs every
  transaction itself and sends it through this node's API (127.0.0.1:9090); it opens no port.
  Start it with: cd csnode && $( [ "$os" = windows ] && echo "$wexe" || echo "./$wexe" )        (the terminal interface; "help" lists the commands)
  The user guide is wallet-guide.md (in Italian: wallet-guide.it.md). The set-up writes wallet.toml,
  the wallet profile of this node (mainnet, its API and diag ports). On mainnet every transfer is
  real: write the 24-word recovery phrase on paper, never share it, and use other accounts on test
  networks. The diag port (9088) and the API port (9090) listen on every interface: keep them
  closed to other hosts.

Updating: cd csnode && $update
  downloads the latest release for this system and checks it, stops the node (or its service),
  replaces the program files (the replaced ones are kept in backup/), brings the release's
  configuration changes into config.ini and asks about the ones that differ from yours, offers a
  clean start (tick what to delete: chain data, peers, logs, old backups), runs the set-up (Enter
  keeps every answer) and starts the node again. $update --check only looks for a new release;
  $update --rollback puts the previous release back. The node's keys and the wallet are never touched.

Upgrading by hand (an official folder too): stop the node, copy $exe, contract-executor.jar,
  sc-api-support.jar$core_files, community_bootstrap.txt, $setup_files, $wexe and the wallet guides
  from this package into it, then run $setup there. Copying only
  $exe keeps the old executor. The node starts an executor only if its build is within
  executor_commit_min..executor_commit_max of config.ini: with the official config.ini (1518..1518)
  it stops the community executor (build $commits) and runs no smart contract. The set-up shows the
  build in the folder, asks whether to run the community executor or the official one (it can
  download either: the community one from https://github.com/CreditsCommunity/contract-executor/releases,
  the official one from the CREDITSCOM release), keeps the replaced jars aside and sets the range in
  config.ini. Both executors give the same contract results: either is compatible with the network.$module_note

Start: cd csnode && $start                                  (full storage, as the official node)
  or:  cd csnode && $start --config-file config.pruned.ini     (pruned storage)
A pruned node can start from the published snapshot: $start --config-file config.pruned.ini --download-snapshot
A full node can too, on lmdb or rocksdb: set db_backend=lmdb (or rocksdb) in the [storage] section
  of config.ini, run $start --download-snapshot, then start it. It fetches the older blocks from its
  neighbours in the background down to block 0 (backward sync: about two to three days and 400 GB or more with lmdb,
  250 to 300 GB with rocksdb, on mainnet; [storage] backfill=off keeps only the snapshot's blocks). A
  pruned node switched to full (prune_keep_blocks=0) fetches the blocks it pruned the same way.
  https://github.com/CreditsCommunity/node/blob/master/docs/storage.md#a-full-node-from-a-snapshot
EOF
case "$os" in
    macos) cat >> "$dir/README-COMMUNITY.txt" <<'EOF'

macOS: the node and the JDK are not signed. After extracting, clear the download quarantine once:
  xattr -dr com.apple.quarantine csnode
The JDK in jdk/ is Eclipse Temurin 11 for Apple Silicon (the official release ships ojdkbuild 11.0.4
for Linux only).
EOF
    ;;
    windows) cat >> "$dir/README-COMMUNITY.txt" <<'EOF'

Windows: run node.exe from a terminal (cmd or PowerShell) inside the csnode folder. The JDK in jdk\
is Eclipse Temurin 11 for Windows x64 (the official release ships ojdkbuild 11.0.4 for Linux only).
--download-snapshot needs curl, which Windows 10 and later include.
EOF
    ;;
esac

mkdir -p "$out"
out=$(cd "$out" && pwd)
# PACKAGE_PLATFORM names a Linux build for another baseline, e.g. glibc2.31 for Ubuntu 20.04 and later
name="credits-node-$version-$archive"
if [ "$os" = windows ]; then
    (cd "$stage" && zip -qrX "$out/$name" csnode)
else
    tar -C "$stage" --owner=0 --group=0 --sort=name -czf "$out/$name" csnode
fi
echo "$out/$name"
