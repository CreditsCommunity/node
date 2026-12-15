#!/usr/bin/env bash
# Tests the image's entrypoint with a stub node: first-start setup, kept configuration and keys, the
# wallet on the PATH with its data on the volume, the token cache on request (CREDITS_TOKENS_CACHE),
# the snapshot download on request (--download-snapshot) and the [snapshot] settings, for pruned and
# full nodes, the refusal after a snapshot mismatch, storage changes, and a key encrypted by the node
# (the start stops, the decrypt-key command), the fork commands (resolve-fork, set-bc-top,
# dismiss-fork) and the FORK HELD healthcheck.
# Usage: test-entrypoint.sh <dir with mdb_copy and mdb_load>
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../.." && pwd)
tools=$(cd "$1" && pwd)
work=$(mktemp -d)
image=credits-node:entrypoint-test
cleanup() { docker rm -f $(docker ps -aq --filter label=credits-entrypoint-test) >/dev/null 2>&1 || true; rm -rf "$work" 2>/dev/null || sudo_rm "$work"; }
sudo_rm() { docker run --rm -v "$1:/w" ubuntu:24.04 rm -rf /w/* /w/.[!.]* 2>/dev/null; rm -rf "$1"; }
trap cleanup EXIT
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "ok: $*"; }

# a fake package: the real configuration, a stub node, no executor
pkg="$work/package"
mkdir -p "$pkg/ojdkbuild/java-11-openjdk-11.0.4/bin"
cp "$repo"/packaging/mainnet/{settings.properties,known_hosts.txt,default_confidants.txt,community_bootstrap.txt} "$pkg/"
cp "$repo/packaging/mainnet/config.ini" "$pkg/config.ini"
printf '\n[storage]\ncheckpoint_every=100000\nblock_db=lmdb\n' >> "$pkg/config.ini"
touch "$pkg/contract-executor.jar" "$pkg/sc-api-support.jar" "$pkg/contract-executor-core.jar"
# the executor's @argfile as make-package.sh writes it (jars named relative to the package folder)
printf 'MODULES="java.base java.sql java.net.http jdk.unsupported"\n' > "$pkg/ojdkbuild/java-11-openjdk-11.0.4/release"
"$repo/packaging/executor-args.sh" "$pkg/ojdkbuild/java-11-openjdk-11.0.4" > "$pkg/contract-executor.args"
cat > "$pkg/node" <<'STUB'
#!/bin/bash
# --decryptkey: records its arguments and reads the choice and the password as lines from stdin; with
# "stub pw" it keeps the encrypted file and writes /data/stub-plain as the key. It does not decrypt:
# this checks the entrypoint's arguments and input only. The node itself reads the same input ("p",
# newline, password, newline, from a pipe or a terminal): KeyFileCryptToPlain.PipedChoiceAndPassword*
# in tests/csnode covers the real reading and decryption.
if [[ " $* " == *" --decryptkey "* ]]; then
    echo "$@" > /data/stub-decrypt
    read -r choice || true; read -r pw || true
    if [ "$choice" != p ] || [ "$pw" != "stub pw" ]; then echo "Incorrect password (or corrupted file)"; exit 1; fi
    cp /data/keys/NodePrivate.txt /data/keys/NodePrivate.txt.encrypted-stub
    cp /data/stub-plain /data/keys/NodePrivate.txt
    echo "keys/NodePrivate.txt is now in clear"
    exit 0
fi
# stub node: --download-snapshot is recorded and exits STUB_DOWNLOAD_RC (0); otherwise it records its
# arguments, logs a start-up digest and a written sequence, stops on SIGTERM
if [[ " $* " == *" --download-snapshot "* ]]; then
    echo "$@" > /data/stub-download
    exit "${STUB_DOWNLOAD_RC:-0}"
fi
echo "$@" > /data/stub-args
if [ -f /data/stub-digest ]; then read -r seq hex < /data/stub-digest
elif [ -f /data/snapshot.json ]; then read -r seq hex < <(python3 -c 'import json; m=json.load(open("/data/snapshot.json")); print(m["seq"], m["state_digest"])')
else seq=1 hex=00; fi
mkdir -p /data/log
echo "[t] [info] STATE DIGEST #$seq $hex wallets 3" >> /data/log/log_0.txt
echo "[t] [info]  Last written sequence = $seq, neighbour nodes = 1" >> /data/log/log_0.txt
trap 'echo stopped >> /data/stub-events; exit 0' TERM
for _ in $(seq 1 "${STUB_SECONDS:-3}"); do sleep 1; done
STUB
chmod +x "$pkg/node"
# stub wallet: prints its data folder and arguments
printf '#!/bin/sh\necho "wallet home=$CREDITS_WALLET_HOME node_key=$CREDITS_WALLET_NODE_KEY args=$*"\n' > "$pkg/credits-wallet"
chmod +x "$pkg/credits-wallet"
"$here/build.sh" "$pkg" "$image" > "$work/build.log" 2>&1 || { tail -20 "$work/build.log"; fail "image build"; }

run() {  # run <data dir> [docker args...]: runs the container to its end, prints its output
    local data=$1; shift
    docker run --rm --label credits-entrypoint-test --user "$(id -u)" -v "$data:/data" "$@" "$image" 2>&1
}
newdata() { local d="$work/data-$1"; mkdir -p "$d"; echo "$d"; }

# 1. first start
d=$(newdata 1)
out=$(run "$d" -e CREDITS_SNAPSHOT=off)
for f in config.ini settings.properties known_hosts.txt default_confidants.txt community_bootstrap.txt keys/NodePublic.txt keys/NodePrivate.txt .storage; do
    [ -e "$d/$f" ] || fail "first start: $f missing"
done
[ "$(stat -c %a "$d/keys/NodePrivate.txt")" = 600 ] || fail "private key mode"
grep -q '^executor_command=/opt/credits/ojdkbuild/java-11-openjdk-11.0.4/bin/java -Xmx768m .* @/opt/credits/contract-executor.args$' "$d/config.ini" || fail "executor path"
args=$(docker run --rm --entrypoint cat "$image" /opt/credits/contract-executor.args)
grep -qx -- '-p /opt/credits/contract-executor-core.jar' <<<"$args" && grep -qx -- '-cp /opt/credits/contract-executor.jar' <<<"$args" \
    && grep -qx -- '--limit-modules java.base,java.sql,java.net.http' <<<"$args" || { echo "$args"; fail "the image's contract-executor.args"; }
grep -q '^executor_multi_instance=true' "$d/config.ini" || fail "multi instance"
grep -q '^prune_keep_blocks=1000' "$d/config.ini" && grep -q '^db_backend=lmdb' "$d/config.ini" || fail "pruned storage"
[ "$(grep -c '^\[storage\]' "$d/config.ini")" = 1 ] || fail "template [storage] not dropped"
grep -q '^block_db=lmdb' "$d/config.ini" && fail "template block_db kept"
grep -q -- '--public-key-file keys/NodePublic.txt --private-key-file keys/NodePrivate.txt' "$d/stub-args" || fail "key args"
grep -q 'mode=pruned backend=lmdb' "$d/.storage" || fail ".storage"
grep -q '^tokens_cache' "$d/config.ini" && fail "tokens_cache written without CREDITS_TOKENS_CACHE"
pass "first start"

# 1b. the wallet: on the PATH, its data on the volume; the token cache on request
out=$(docker run --rm --label credits-entrypoint-test --entrypoint credits-wallet "$image" status 2>&1)
[ "$out" = "wallet home=/data/wallet node_key=/data/keys/NodePrivate.txt args=status" ] || { echo "$out"; fail "credits-wallet on the PATH with CREDITS_WALLET_HOME=/data/wallet and the node's key"; }
d=$(newdata 1b)
run "$d" -e CREDITS_SNAPSHOT=off -e CREDITS_API=on -e CREDITS_TOKENS_CACHE=on >/dev/null
grep -q '^tokens_cache=true' "$d/config.ini" && grep -q '^port=9090' "$d/config.ini" || fail "CREDITS_TOKENS_CACHE=on, CREDITS_API=on"
set +e; out=$(run "$(newdata 1c)" -e CREDITS_TOKENS_CACHE=maybe); rc=$?; set -e
[ "$rc" = 2 ] || { echo "$out"; fail "CREDITS_TOKENS_CACHE=maybe accepted"; }
pass "the wallet on the PATH, CREDITS_TOKENS_CACHE"

# 1c. the community bootstrap fallback: on by the image's list without a variable (config.ini has no
# active section); CREDITS_COMMUNITY_BOOTSTRAP=off/on sets enabled at every start, keeping the other
# keys; the image's list replaces an older one at every start
d=$(newdata 1cb)
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
grep -q '^\[community_bootstrap\]' "$d/config.ini" && fail "a [community_bootstrap] section written without CREDITS_COMMUNITY_BOOTSTRAP"
cmp -s "$d/community_bootstrap.txt" "$repo/packaging/mainnet/community_bootstrap.txt" || fail "community_bootstrap.txt is not the image's"
echo "# an older list" > "$d/community_bootstrap.txt"
out=$(run "$d" -e CREDITS_SNAPSHOT=off -e CREDITS_COMMUNITY_BOOTSTRAP=off)
cmp -s "$d/community_bootstrap.txt" "$repo/packaging/mainnet/community_bootstrap.txt" || fail "community_bootstrap.txt not replaced by the image's"
grep -q 'community bootstrap fallback: off' <<<"$out" || { echo "$out"; fail "CREDITS_COMMUNITY_BOOTSTRAP=off not logged"; }
[ "$(sed -n '/^\[community_bootstrap\]/,/^\[/p' "$d/config.ini" | grep -c '^enabled=false')" = 1 ] || { cat "$d/config.ini"; fail "enabled=false"; }
# [storage] stays the last section
[ "$(grep '^\[' "$d/config.ini" | tail -1)" = "[storage]" ] || fail "[storage] not the last section"
sed -i '/^enabled=false/a stall_minutes=20' "$d/config.ini"
run "$d" -e CREDITS_SNAPSHOT=off -e CREDITS_COMMUNITY_BOOTSTRAP=on >/dev/null
[ "$(grep -c '^\[community_bootstrap\]' "$d/config.ini")" = 1 ] && grep -q '^enabled=true' "$d/config.ini" \
    && ! grep -q '^enabled=false' "$d/config.ini" && grep -q '^stall_minutes=20' "$d/config.ini" || { cat "$d/config.ini"; fail "CREDITS_COMMUNITY_BOOTSTRAP=on"; }
# without the variable, config.ini is left as it is
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
grep -q '^enabled=true' "$d/config.ini" || fail "enabled changed without CREDITS_COMMUNITY_BOOTSTRAP"
set +e; out=$(run "$(newdata 1cb2)" -e CREDITS_COMMUNITY_BOOTSTRAP=maybe); rc=$?; set -e
[ "$rc" = 2 ] || { echo "$out"; fail "CREDITS_COMMUNITY_BOOTSTRAP=maybe accepted"; }
pass "community bootstrap list and CREDITS_COMMUNITY_BOOTSTRAP"

# 2. second start keeps keys and a hand edit
key=$(cat "$d/keys/NodePublic.txt")
sed -i 's/^min_neighbours=.*/min_neighbours=7/; $a ; operator note' "$d/config.ini"
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
[ "$(cat "$d/keys/NodePublic.txt")" = "$key" ] || fail "keys changed"
grep -q '; operator note' "$d/config.ini" || fail "hand edit lost"
pass "second start keeps keys and config.ini"

# 2b. a config.ini of an image whose executor ran with -jar gets this image's @argfile, its memory
# options kept; a command that starts another executor is left alone
sed -i 's#^executor_command=.*#executor_command=/opt/credits/ojdkbuild/java-11-openjdk-11.0.4/bin/java -Xmx1g -XX:MaxMetaspaceSize=256m -jar /opt/credits/contract-executor.jar#' "$d/config.ini"
out=$(run "$d" -e CREDITS_SNAPSHOT=off)
grep -qx 'executor_command=/opt/credits/ojdkbuild/java-11-openjdk-11.0.4/bin/java -Xmx1g -XX:MaxMetaspaceSize=256m @/opt/credits/contract-executor.args' "$d/config.ini" \
    && grep -q 'executor_command updated' <<<"$out" && grep -q '; operator note' "$d/config.ini" || { grep executor_command "$d/config.ini"; fail "executor_command not migrated"; }
# an older image's executor_commit_max is raised to the build of this image's template, a higher one kept
want=$(sed -n 's/^executor_commit_max=//p' "$d/config.ini" | head -1)
sed -i "s/^executor_commit_max=.*/executor_commit_max=$((want - 1))/" "$d/config.ini"
out=$(run "$d" -e CREDITS_SNAPSHOT=off)
grep -qx "executor_commit_max=$want" "$d/config.ini" && grep -q 'executor_commit_max raised' <<<"$out" \
    || { grep executor_commit_max "$d/config.ini"; fail "executor_commit_max not raised to $want"; }
sed -i 's/^executor_commit_max=.*/executor_commit_max=99999/' "$d/config.ini"
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
grep -qx 'executor_commit_max=99999' "$d/config.ini" || fail "a higher executor_commit_max lowered"
sed -i "s/^executor_commit_max=.*/executor_commit_max=$want/" "$d/config.ini"
sed -i 's#^executor_command=.*#executor_command=/data/my-java -jar /data/other/contract-executor.jar#' "$d/config.ini"
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
grep -qx 'executor_command=/data/my-java -jar /data/other/contract-executor.jar' "$d/config.ini" || fail "another executor's command changed"
pass "executor_command follows the image's executor"

# 3. a pruned node's first start downloads the snapshot (github, the default), then starts
d=$(newdata 3)
out=$(run "$d")
grep -q -- '--download-snapshot https://github.com/CreditsCommunity/node/releases/download/pruned-snapshot/snapshot.json' "$d/stub-download" \
    || { echo "$out"; fail "no download on the first start"; }
grep -q 'snapshot restored' <<<"$out" || { echo "$out"; fail "download result not logged"; }
[ -f "$d/stub-args" ] || fail "node not started after the download"
grep -q -- '--download-snapshot' "$d/stub-args" && fail "the normal start downloads"
grep -q '^serve=on' "$d/config.ini" && grep -q '^fetch=auto' "$d/config.ini" || fail "[snapshot] serve=on, fetch=auto"
pass "first start downloads the snapshot, then starts"

# 4. a failed download: the node starts anyway (it tries its neighbours, then block 0)
d=$(newdata 4)
out=$(run "$d" -e STUB_DOWNLOAD_RC=2)
grep -q 'no snapshot downloaded (exit 2)' <<<"$out" || { echo "$out"; fail "failed download not reported"; }
[ -f "$d/stub-args" ] || fail "node not started after a failed download"
pass "a failed download still starts the node"

# 5. the next start with data does not download
rm -f "$d/stub-download"
mkdir -p "$d/db/x"; touch "$d/db/x/data"
run "$d" >/dev/null
[ -e "$d/stub-download" ] && fail "downloaded again on a node with data"
pass "no download once the node has data"

# 6. p2p: no download, fetch=auto; off: no download, fetch=off; an old latest.json address and the
# old value auto still work; serving off and min_sources on request
d=$(newdata 6p)
run "$d" -e CREDITS_SNAPSHOT=p2p -e CREDITS_SNAPSHOT_MIN_SOURCES=3 >/dev/null
[ -e "$d/stub-download" ] && fail "p2p downloads"
grep -q '^fetch=auto' "$d/config.ini" && grep -q '^min_sources=3' "$d/config.ini" || fail "p2p settings"
d=$(newdata 6o)
run "$d" -e CREDITS_SNAPSHOT=off -e CREDITS_SERVE_SNAPSHOT=off >/dev/null
[ -e "$d/stub-download" ] && fail "off downloads"
grep -q '^fetch=off' "$d/config.ini" && grep -q '^serve=off' "$d/config.ini" || fail "off settings"
d=$(newdata 6a)
run "$d" -e CREDITS_SNAPSHOT=auto -e CREDITS_SNAPSHOT_URL=https://example.org/rel/latest.json >/dev/null
grep -q -- '--download-snapshot https://example.org/rel/snapshot.json' "$d/stub-download" || fail "old latest.json address"
pass "p2p, off, serve and the old values"

# 6b. a full node on berkeleydb (on request) does not download and does not fetch: berkeleydb
# cannot hold a database that starts above block 0
d=$(newdata 6f)
run "$d" -e CREDITS_STORAGE=full -e CREDITS_DB_BACKEND=berkeleydb >/dev/null
[ -e "$d/stub-download" ] && fail "a full berkeleydb node downloads"
grep -q '^fetch=off' "$d/config.ini" || fail "a full berkeleydb node fetches"
grep -q '^db_backend=berkeleydb' "$d/config.ini" || fail "a full berkeleydb node: db_backend"
pass "a full berkeleydb node syncs from block 0"

# 6g. a full node on rocksdb (the full default, "default") or lmdb starts from the snapshot and
# backfills (backward sync); CREDITS_BACKFILL=off writes backfill=off
for b in default lmdb rocksdb; do
    d=$(newdata "6g-$b")
    if [ "$b" = default ]; then out=$(run "$d" -e CREDITS_STORAGE=full); b=rocksdb
    else out=$(run "$d" -e CREDITS_STORAGE=full -e CREDITS_DB_BACKEND=$b); fi
    grep -q "^db_backend=$b" "$d/config.ini" || fail "a full $b node: db_backend"
    grep -q -- '--download-snapshot' "$d/stub-download" 2>/dev/null || { echo "$out"; fail "a full $b node does not download"; }
    grep -q 'fetches the older blocks from its neighbours' <<<"$out" || { echo "$out"; fail "a full $b node: no backfill note"; }
    grep -q '^fetch=auto' "$d/config.ini" || fail "a full $b node does not fetch"
    grep -q '^backfill=' "$d/config.ini" && fail "a full $b node: backfill set without CREDITS_BACKFILL"
    grep -q '^prune_keep_blocks' "$d/config.ini" && fail "a full $b node is pruned"
    grep -q "mode=full backend=$b" "$d/.storage" || fail "a full $b node: record"
done
d=$(newdata 6g-off)
run "$d" -e CREDITS_STORAGE=full -e CREDITS_DB_BACKEND=lmdb -e CREDITS_BACKFILL=off >/dev/null
grep -q '^backfill=off' "$d/config.ini" || fail "CREDITS_BACKFILL=off not written"
pass "a full lmdb or rocksdb node starts from the snapshot and backfills"

# 6h. an existing full berkeleydb install keeps berkeleydb: a config.ini without db_backend (the
# node's own default) and, with config.ini removed, a berkeleydb database already in db/
d=$(newdata 6h)
run "$d" -e CREDITS_STORAGE=full -e CREDITS_DB_BACKEND=berkeleydb >/dev/null
sed -i '/^db_backend=/d' "$d/config.ini"
mkdir -p "$d/db"; touch "$d/db/blockchain.db" "$d/db/sequence.db"
rm -f "$d/stub-download"
set +e; out=$(run "$d" -e CREDITS_STORAGE=full); rc=$?; set -e
[ "$rc" = 0 ] || { echo "$out"; fail "an old full berkeleydb install: exit $rc"; }
grep -q 'mode=full backend=berkeleydb' "$d/.storage" || fail "an old full berkeleydb install: record"
grep -q 'warning: CREDITS_DB_BACKEND' <<<"$out" && fail "an old full berkeleydb install: backend warning"
rm -f "$d/config.ini" "$d/.storage"
set +e; out=$(run "$d" -e CREDITS_STORAGE=full); rc=$?; set -e
[ "$rc" = 0 ] || { echo "$out"; fail "a berkeleydb database without config.ini: exit $rc"; }
grep -q '^db_backend=berkeleydb' "$d/config.ini" || fail "a berkeleydb database without config.ini: db_backend"
[ -e "$d/stub-download" ] && fail "an old full berkeleydb install downloads"
pass "an existing full berkeleydb install keeps berkeleydb"

# 6c. a snapshot mismatch reported by the node: the next start is refused
d=$(newdata 6m)
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
touch "$d/snapshot.mismatch"
set +e; out=$(run "$d"); rc=$?; set -e
[ "$rc" = 4 ] || { echo "$out"; fail "start after a mismatch: exit $rc, expected 4"; }
pass "snapshot.mismatch refused"

# storage changes, on a node with data
withdata() { local d; d=$(newdata "$1"); run "$d" -e CREDITS_SNAPSHOT=off "${@:2}" >/dev/null; mkdir -p "$d/db/x"; touch "$d/db/x/data"; echo "$d"; }

# 7. full to pruned, same backend: starts with a note
d=$(withdata 7 -e CREDITS_STORAGE=full -e CREDITS_DB_BACKEND=lmdb)
printf 'prune_keep_blocks=1000\n' >> "$d/config.ini"
out=$(run "$d")
grep -q 'switching from full to pruned storage' <<<"$out" || { echo "$out"; fail "full to pruned"; }
grep -q 'mode=pruned backend=lmdb' "$d/.storage" || fail "full to pruned record"
pass "full to pruned allowed"

# 8. pruned to full: allowed, the node fetches the older blocks (backward sync)
d=$(withdata 8)
sed -i 's/^prune_keep_blocks=.*/prune_keep_blocks=0/' "$d/config.ini"
set +e; out=$(run "$d"); rc=$?; set -e
[ "$rc" = 0 ] && grep -q 'switching from pruned to full storage: the node keeps its blocks and fetches the older ones' <<<"$out" \
    || { echo "$out"; fail "pruned to full: exit $rc"; }
grep -q 'mode=full backend=lmdb' "$d/.storage" || fail "pruned to full record"
[ -e "$d/stub-download" ] && fail "pruned to full downloads"
pass "pruned to full allowed"

# 9. backend change: refused
d=$(withdata 9)
sed -i 's/^db_backend=.*/db_backend=rocksdb/' "$d/config.ini"
set +e; out=$(run "$d"); rc=$?; set -e
[ "$rc" = 3 ] && grep -q 'written by lmdb, config.ini asks for rocksdb' <<<"$out" || { echo "$out"; fail "backend change: exit $rc"; }

# 10. CREDITS_RESET=1 moves the data aside and starts over
out=$(run "$d" -e CREDITS_RESET=1 -e CREDITS_SNAPSHOT=off)
ls -d "$d"/old-* >/dev/null 2>&1 || { echo "$out"; fail "reset: no old- directory"; }
[ -e "$d/db/x/data" ] && fail "reset: db kept in place"
grep -q 'backend=rocksdb' "$d/.storage" || fail "reset: record"
pass "backend change refused, CREDITS_RESET=1 starts over"

# 11. .env differing from config.ini: a warning
out=$(run "$d" -e CREDITS_STORAGE=full -e CREDITS_SNAPSHOT=off)
grep -q 'warning: CREDITS_STORAGE=full, but config.ini runs a pruned node' <<<"$out" || { echo "$out"; fail ".env warning"; }
pass ".env differing from config.ini reported"

# 13. backend change without CREDITS_CONVERT_DB: refused, with the hint
d=$(withdata 13)
sed -i 's/^db_backend=.*/db_backend=rocksdb/' "$d/config.ini"
set +e; out=$(run "$d"); rc=$?; set -e
[ "$rc" = 3 ] && grep -q 'CREDITS_CONVERT_DB=yes' <<<"$out" || { echo "$out"; fail "backend change hint: exit $rc"; }
pass "backend change refused with the conversion hint"

# 14. backend change with CREDITS_CONVERT_DB=yes: the node gets --convert-db, .storage follows the config
d=$(withdata 14)
sed -i 's/^db_backend=.*/db_backend=rocksdb/' "$d/config.ini"
out=$(run "$d" -e CREDITS_CONVERT_DB=yes)
grep -q -- '--convert-db' "$d/stub-args" || { echo "$out"; fail "convert: no --convert-db"; }
grep -q 'mode=pruned backend=rocksdb' "$d/.storage" || fail "convert: record"
# a later start (the node refused or paused, .storage already rewritten) still passes the flag
run "$d" -e CREDITS_CONVERT_DB=yes >/dev/null
grep -q -- '--convert-db' "$d/stub-args" || fail "convert: no --convert-db at the next start"
# with CREDITS_CONVERT_DB=yes the node always gets the flag and decides itself; without it never
d=$(withdata 15)
run "$d" -e CREDITS_CONVERT_DB=yes >/dev/null
grep -q -- '--convert-db' "$d/stub-args" || fail "no --convert-db with CREDITS_CONVERT_DB=yes and no backend change"
run "$d" >/dev/null
grep -q -- '--convert-db' "$d/stub-args" && fail "--convert-db passed without CREDITS_CONVERT_DB"
pass "CREDITS_CONVERT_DB=yes always passes --convert-db, without it never"

# 16. db/.lock alone is no data: the download still runs
d=$(newdata 16)
mkdir -p "$d/db"
touch "$d/db/.lock"
run "$d" >/dev/null
[ -e "$d/stub-download" ] || fail "no download over db/.lock alone"
pass "db/.lock alone does not count as data"

# 17. a key encrypted by the node: the normal start stops with the way out instead of waiting for a
# password; decrypt-key runs the node's --decryptkey on keys/ with the terminal's input, then exits
d=$(newdata 17)
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
cp "$d/keys/NodePrivate.txt" "$d/stub-plain"
python3 -c 'import base58, os, sys; open(sys.argv[1], "w").write(base58.b58encode(os.urandom(88)).decode())' "$d/keys/NodePrivate.txt"
rm -f "$d/stub-args"
set +e; out=$(run "$d" -e CREDITS_SNAPSHOT=off); rc=$?; set -e
[ "$rc" = 3 ] && grep -q 'NOT STARTING: keys/NodePrivate.txt is encrypted with a password' <<<"$out" \
    && grep -q 'docker compose run --rm node decrypt-key' <<<"$out" || { echo "$out"; fail "an encrypted key: exit $rc"; }
[ -e "$d/stub-args" ] && fail "the node started with an encrypted key"
command_run() { local data=$1; shift; docker run --rm -i --label credits-entrypoint-test --user "$(id -u)" -v "$data:/data" "$image" "$@" 2>&1; }
set +e; out=$(printf 'p\nwrong\n' | command_run "$d" decrypt-key); rc=$?; set -e
[ "$rc" = 1 ] && grep -q 'Incorrect password' <<<"$out" || { echo "$out"; fail "decrypt-key with a wrong password: exit $rc"; }
out=$(printf 'p\nstub pw\n' | command_run "$d" decrypt-key) || { echo "$out"; fail "decrypt-key"; }
[ "$(cat "$d/stub-decrypt")" = "--decryptkey --db-path db --public-key-file keys/NodePublic.txt --private-key-file keys/NodePrivate.txt" ] \
    || fail "decrypt-key arguments: $(cat "$d/stub-decrypt")"
cmp -s "$d/keys/NodePrivate.txt" "$d/stub-plain" || fail "decrypt-key did not write the plain key"
[ -e "$d/keys/NodePrivate.txt.encrypted-stub" ] || fail "decrypt-key: no encrypted copy"
[ -e "$d/stub-args" ] && fail "decrypt-key started the node"
[ -e "$d/stub-download" ] && fail "decrypt-key downloaded"
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
[ -e "$d/stub-args" ] || fail "no start after decrypt-key"
set +e; out=$(command_run "$(newdata 17b)" decrypt-key); rc=$?; set -e
[ "$rc" = 2 ] && grep -q 'no /data/keys/NodePrivate.txt' <<<"$out" || { echo "$out"; fail "decrypt-key without keys: exit $rc"; }
set +e; out=$(command_run "$d" frobnicate); rc=$?; set -e
[ "$rc" = 2 ] && grep -q "unknown command 'frobnicate'" <<<"$out" || { echo "$out"; fail "unknown command: exit $rc"; }
pass "an encrypted key stops the start; decrypt-key makes it plain"

# 18. FORK HELD: resolve-fork and set-bc-top run the node once with the cut and exit, dismiss-fork
# leaves the trigger file for the node; the healthcheck is unhealthy while fork-held.json holds a fork
d=$(newdata 18)
run "$d" -e CREDITS_SNAPSHOT=off >/dev/null
mkdir -p "$d/db"
fork_run() { local data=$1; shift; docker run --rm --label credits-entrypoint-test --user "$(id -u)" -e STUB_SECONDS=0 -v "$data:/data" "$image" "$@" 2>&1; }
rm -f "$d/stub-args"
out=$(fork_run "$d" resolve-fork) || { echo "$out"; fail "resolve-fork"; }
grep -q -- '--resolve-fork' "$d/stub-args" && grep -q -- '--config-file config.ini' "$d/stub-args" || fail "resolve-fork arguments: $(cat "$d/stub-args")"
rm -f "$d/stub-args"
out=$(fork_run "$d" resolve-fork to-located) || { echo "$out"; fail "resolve-fork to-located"; }
grep -q -- '--resolve-fork --to-located' "$d/stub-args" || fail "resolve-fork to-located arguments: $(cat "$d/stub-args")"
set +e; out=$(fork_run "$d" resolve-fork 123); rc=$?; set -e
[ "$rc" = 2 ] && grep -q 'resolve-fork takes no argument but to-located' <<<"$out" || { echo "$out"; fail "resolve-fork with a stray argument: exit $rc"; }
rm -f "$d/stub-args"
out=$(fork_run "$d" set-bc-top 1234) || { echo "$out"; fail "set-bc-top"; }
grep -q -- '--set-bc-top 1234' "$d/stub-args" || fail "set-bc-top arguments: $(cat "$d/stub-args")"
set +e; out=$(fork_run "$d" set-bc-top); rc=$?; set -e
[ "$rc" = 2 ] && grep -q 'set-bc-top needs the sequence' <<<"$out" || { echo "$out"; fail "set-bc-top without a sequence: exit $rc"; }
out=$(fork_run "$d" dismiss-fork) || { echo "$out"; fail "dismiss-fork"; }
[ -e "$d/dismiss-fork" ] || fail "dismiss-fork left no trigger file"
health() { docker run --rm --label credits-entrypoint-test --user "$(id -u)" --entrypoint /opt/credits/healthcheck.sh -v "$1:/data" "$image" 2>&1; }
printf '{\n    "held": "true",\n    "since": "2026-11-19 10:00:00 UTC",\n    "fork_point": "4899"\n}\n' > "$d/fork-held.json"
set +e; out=$(health "$d"); rc=$?; set -e
[ "$rc" = 1 ] && grep -q 'FORK HELD since 2026-11-19 10:00:00 UTC' <<<"$out" && grep -q 'fork point #4899' <<<"$out" \
    && grep -q 'resolve-fork' <<<"$out" && grep -q 'dismiss-fork' <<<"$out" || { echo "$out"; fail "healthcheck with a fork held: exit $rc"; }
printf '{\n    "held": "false",\n    "fork_point": "4899"\n}\n' > "$d/fork-held.json"
out=$(health "$d") || { echo "$out"; fail "healthcheck with a dismissed fork"; }
# peer-status.json: printed, never unhealthy by itself, FORK HELD still is
cat > "$d/peer-status.json" <<'EOF2'
{
    "summary": "PEERS: 6 neighbours (0 official, 6 community); last 1000 rounds: trusted seats 0% official, 100% community; this node trusted in 41%",
    "official_gone": "true",
    "official_gone_reason": "no official neighbour for 12 min",
    "community_only": "true"
}
EOF2
out=$(health "$d") || { echo "$out"; fail "healthcheck with official nodes gone must stay healthy"; }
grep -q 'PEERS: 6 neighbours (0 official, 6 community)' <<<"$out" && grep -q 'OFFICIAL NODES GONE: no official neighbour for 12 min' <<<"$out" \
    && grep -q 'TRUSTED SEATS COMMUNITY-ONLY' <<<"$out" || { echo "$out"; fail "healthcheck does not print the peer status"; }
printf '{\n    "held": "true",\n    "since": "2026-11-19 10:00:00 UTC",\n    "fork_point": "4899"\n}\n' > "$d/fork-held.json"
set +e; out=$(health "$d"); rc=$?; set -e
[ "$rc" = 1 ] && grep -q 'FORK HELD since' <<<"$out" && grep -q 'PEERS:' <<<"$out" || { echo "$out"; fail "healthcheck with a fork held and peer status: exit $rc"; }
# round-lag.json: unhealthy while the lag persists, healthy when it only lags or is over
rm -f "$d/fork-held.json"
cat > "$d/round-lag.json" <<'EOF2'
{
    "lagging": "true",
    "persistent": "true",
    "since": "2026-11-24 03:54:38 UTC",
    "episodes": "23",
    "window_minutes": "10",
    "resets": "1",
    "resets_total": "1",
    "last_reset": "2026-11-24 04:04:40 UTC"
}
EOF2
set +e; out=$(health "$d"); rc=$?; set -e
[ "$rc" = 1 ] && grep -q 'ROUND LAG since 2026-11-24 03:54:38 UTC: 23 lag episodes in the last 10 min' <<<"$out" \
    && grep -q 'rebuilt its network sessions 1 time' <<<"$out" || { echo "$out"; fail "healthcheck with a persistent round lag: exit $rc"; }
printf '{\n    "lagging": "true",\n    "persistent": "false",\n    "episodes": "6",\n    "window_minutes": "10",\n    "resets": "0",\n    "resets_total": "0"\n}\n' > "$d/round-lag.json"
out=$(health "$d") || { echo "$out"; fail "healthcheck with a round lag that does not persist must stay healthy"; }
pass "resolve-fork (also to-located), set-bc-top and dismiss-fork; the healthcheck reports FORK HELD, a persistent ROUND LAG and the peer status"

echo "PASS: entrypoint"
