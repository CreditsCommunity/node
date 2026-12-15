#!/usr/bin/env bash
# First-start setup and launch of a community Credits node in a container.
#
# Everything persistent lives in the data directory (/data, ~/.credits on the host): config.ini,
# keys/, the block database, caches and checkpoints, logs. config.ini is written from the .env
# values on the first start only; afterwards it is the operator's file and the source of truth.
# A node with an empty data directory first downloads the latest published snapshot
# (CREDITS_SNAPSHOT=github, the default: node --download-snapshot); when that fails, the node itself
# looks for a snapshot among its p2p neighbours, then syncs from block 0. A full node on rocksdb (the
# full default) or lmdb does the same, then fetches the older blocks from its neighbours in the
# background (backward sync, CREDITS_BACKFILL); a full node on berkeleydb syncs from block 0.
# See packaging/docker/README.md for the variables.
set -euo pipefail

OPT=${CREDITS_OPT:-/opt/credits}
DATA=${CREDITS_DATA:-/data}
STORAGE=${CREDITS_STORAGE:-pruned}
case "$STORAGE" in pruned) default_backend=lmdb ;; full) default_backend=rocksdb ;;
    *) echo "[entrypoint] CREDITS_STORAGE must be pruned or full, not '$STORAGE'"; exit 2 ;; esac
BACKEND=${CREDITS_DB_BACKEND:-$default_backend}
SNAPSHOT=${CREDITS_SNAPSHOT:-github}
[ "$SNAPSHOT" != auto ] || SNAPSHOT=github   # the value of earlier releases
SNAPSHOT_URL=${CREDITS_SNAPSHOT_URL:-https://github.com/CreditsCommunity/node/releases/download/pruned-snapshot/snapshot.json}
# earlier releases pointed at the format-1 latest.json: the format-2 manifest sits next to it
SNAPSHOT_URL=${SNAPSHOT_URL%/latest.json}
[[ "$SNAPSHOT_URL" == *.json ]] || SNAPSHOT_URL=$SNAPSHOT_URL/snapshot.json
SERVE=${CREDITS_SERVE_SNAPSHOT:-on}
MIN_SOURCES=${CREDITS_SNAPSHOT_MIN_SOURCES:-}
P2P_PORT=${CREDITS_P2P_PORT:-9510}
API=${CREDITS_API:-off}
TOKENS_CACHE=${CREDITS_TOKENS_CACHE:-off}
EXECUTOR=${CREDITS_EXECUTOR:-on}
RESET=${CREDITS_RESET:-0}
BACKFILL=${CREDITS_BACKFILL:-on}
# the community bootstrap fallback: empty leaves config.ini as it is (on with the image's list unless
# config.ini says otherwise); on or off sets [community_bootstrap] enabled at every start
COMMUNITY_BOOTSTRAP=${CREDITS_COMMUNITY_BOOTSTRAP:-}
CONVERT_ARGS=()

log() { echo "[entrypoint] $*"; }
# refuse <message> [exit code]; the reset hint is no answer to an interrupted restore (5), which a
# plain restart retries, and following it would move the data aside for nothing
refuse() {
    log "NOT STARTING: $1"
    [ "${2:-3}" = 5 ] || log "To start over (the current data is moved to $DATA/old-<date>, not deleted), set CREDITS_RESET=1 once."
    exit "${2:-3}"
}
case "$BACKEND" in berkeleydb|lmdb|rocksdb) ;; *) log "CREDITS_DB_BACKEND must be berkeleydb, lmdb or rocksdb"; exit 2 ;; esac
case "$SNAPSHOT" in github|p2p|off) ;; *) log "CREDITS_SNAPSHOT must be github, p2p or off"; exit 2 ;; esac
for v in "$API" "$EXECUTOR" "$SERVE" "$BACKFILL" "$TOKENS_CACHE"; do case "$v" in on|off) ;; *) log "CREDITS_API, CREDITS_EXECUTOR, CREDITS_SERVE_SNAPSHOT, CREDITS_BACKFILL and CREDITS_TOKENS_CACHE must be on or off"; exit 2 ;; esac; done
case "$COMMUNITY_BOOTSTRAP" in ""|on|off) ;; *) log "CREDITS_COMMUNITY_BOOTSTRAP must be on or off"; exit 2 ;; esac
[ -z "$MIN_SOURCES" ] || [[ "$MIN_SOURCES" =~ ^[0-9]+$ ]] || { log "CREDITS_SNAPSHOT_MIN_SOURCES must be a number"; exit 2; }
[[ "$P2P_PORT" =~ ^[0-9]+$ ]] || { log "CREDITS_P2P_PORT must be a number"; exit 2; }

cd "$DATA"
# commands (docker compose run --rm node <command>); none: the node's normal start
case "${1:-}" in
    "") ;;
    decrypt-key)
        # the node's --decryptkey: asks the password of keys/NodePrivate.txt (encrypted by the node),
        # writes the plain key in its place, keeps the encrypted file next to it, exits; no network,
        # configuration or database
        [ -f keys/NodePrivate.txt ] || { log "no $DATA/keys/NodePrivate.txt: copy NodePrivate.txt and NodePublic.txt into the keys folder (~/.credits/keys on the host), owned by uid 1000, then run decrypt-key again"; exit 2; }
        exec "$OPT/node" --decryptkey --db-path db --public-key-file keys/NodePublic.txt --private-key-file keys/NodePrivate.txt ;;
    resolve-fork|set-bc-top)
        # a node that reports FORK HELD, the other chain being the right one (check with other nodes or
        # the monitor first): resolve-fork cuts the chain at the fork point the node recorded in
        # fork-held.json (only if the block there is still the recorded one), set-bc-top <sequence> at a
        # block given by hand; the node then exits and syncs from there at the next start. Stop the
        # container first: docker compose stop && docker compose run --rm node resolve-fork
        [ -f config.ini ] && [ -d db ] || { log "no config.ini or db in $DATA: nothing to cut"; exit 2; }
        if [ "$1" = resolve-fork ]; then
            node_args=(--resolve-fork)
            # resolve-fork to-located: the located (unverified) last common block, see fork-held.json
            case "${2:-}" in
                "") ;;
                to-located|--to-located) node_args+=(--to-located) ;;
                *) log "resolve-fork takes no argument but to-located: docker compose run --rm node resolve-fork [to-located]"; exit 2 ;;
            esac
        else
            [[ "${2:-}" =~ ^[0-9]+$ ]] || { log "set-bc-top needs the sequence of the last block to keep: docker compose run --rm node set-bc-top <sequence>"; exit 2; }
            node_args=(--set-bc-top "$2")
        fi
        mkdir -p log
        rc=0
        "$OPT/node" --db-path db --config-file config.ini --public-key-file keys/NodePublic.txt \
            --private-key-file keys/NodePrivate.txt "${node_args[@]}" || rc=$?
        [ "$rc" = 0 ] && log "done: start the node again with docker compose up -d" || log "$1 failed (exit $rc): nothing to do or nothing removed, see the lines above"
        exit "$rc" ;;
    dismiss-fork)
        # a node that reports FORK HELD, this node's chain being the right one: the node keeps refusing
        # that branch and stops reporting it. A running node picks the file up within a few seconds
        # (docker compose exec node touch /data/dismiss-fork does the same); a stopped one at its start
        touch dismiss-fork
        log "dismiss-fork left in $DATA: the node dismisses the held fork within a few seconds, or at its next start"
        exit 0 ;;
    *) log "unknown command '$1': the commands are decrypt-key, resolve-fork, set-bc-top <sequence> and dismiss-fork (docker compose run --rm node <command>)"; exit 2 ;;
esac
# a data directory with a database but no config.ini (removed by hand): without CREDITS_DB_BACKEND,
# config.ini is written for the backend already there, not for the default
if [ -z "${CREDITS_DB_BACKEND:-}" ] && [ ! -f config.ini ] && [ -d db ] && [ "$RESET" != 1 ]; then
    if [ -f .storage ]; then BACKEND=$(sed -nE 's/.*backend=([a-z]+).*/\1/p' .storage)
    elif [ -f db/blockchain.db ] || [ -f db/sequence.db ]; then BACKEND=berkeleydb
    elif [ -f db/lmdb/data.mdb ]; then BACKEND=lmdb
    elif [ -f db/CURRENT ]; then BACKEND=rocksdb
    fi
    case "$BACKEND" in berkeleydb|lmdb|rocksdb) ;; *) BACKEND=$default_backend ;; esac
fi
# left by the restore script of earlier releases; the node cleans up its own interrupted imports
rm -rf .restore-tmp .digest-before
if [ -e .restore-incomplete ]; then
    log "an interrupted snapshot restore of an earlier release left part of a snapshot: removing it"
    rm -rf db caches qs roundstat.dat smartcontracts.dat snapshot.json snapshot.verified \
        reorg-episode.json fork-held.json resolve-approved.json
    rm -f .restore-incomplete
fi

# how java starts the image's executor: as a Java module with the options of contract-executor.args
# (made at the image's build with absolute paths) when the image has one, otherwise with -jar
executor_launch() {
    if [ -f "$OPT/contract-executor.args" ]; then echo "@$OPT/contract-executor.args"; else echo "-jar $OPT/contract-executor.jar"; fi
}

# an executor_command that starts the image's own executor follows the image: a config.ini written
# by an image with the other launch (-jar or the @argfile) gets the one of this image, its JVM options
# kept. A command that starts any other executor is left alone
migrate_executor_command() {
    local launch cur new
    launch=$(executor_launch)
    cur=$(sed -n 's/^executor_command=//p' config.ini | head -1)
    case " $cur " in
        *" -jar $OPT/contract-executor.jar "*|*" @$OPT/contract-executor.args "*) ;;
        *) return 0 ;;
    esac
    new=$(printf '%s\n' "$cur" | awk -v launch="$launch" -v opt="$OPT" '{
        out = ""
        for (k = 1; k <= NF; k++) {
            if ($k == "-jar" && $(k + 1) == opt "/contract-executor.jar") { out = out " " launch; k++; continue }
            if ($k == "@" opt "/contract-executor.args") { out = out " " launch; continue }
            out = out " " $k
        }
        print substr(out, 2)
    }')
    follow_executor_build
    [ "$new" != "$cur" ] || return 0
    awk -v cmd="$new" '/^executor_command=/ && !done { print "executor_command=" cmd; done = 1; next } { print }' config.ini > config.ini.new
    mv config.ini.new config.ini
    log "config.ini: executor_command updated for this image's executor ($launch)"
}

# the node starts an executor only within [executor_commit_min, executor_commit_max]: a config.ini
# that runs the image's own executor accepts at least the build the image ships (the value of the
# image's template). A higher value an operator set is kept
follow_executor_build() {
    local want cur
    want=$(sed -n 's/^executor_commit_max=//p' "$OPT/config.ini.template" | head -1 | tr -d '\r')
    cur=$(sed -n 's/^executor_commit_max=//p' config.ini | head -1 | tr -d '\r')
    [ -n "$want" ] && [ -n "$cur" ] || return 0
    [ "$cur" -lt "$want" ] 2>/dev/null || return 0
    awk -v v="$want" '/^executor_commit_max=/ && !done { print "executor_commit_max=" v; done = 1; next } { print }' config.ini > config.ini.new
    mv config.ini.new config.ini
    log "config.ini: executor_commit_max raised from $cur to $want for this image's executor"
}

# config.ini from the package's template: no [storage] section from the template, ports, absolute
# executor paths, one executor per container
write_config() {
    local api_port=0 apiexec=0 command=""
    [ "$API" = on ] && api_port=9090
    if [ "$EXECUTOR" = on ]; then
        apiexec=9070
        command="$OPT/ojdkbuild/java-11-openjdk-11.0.4/bin/java -Xmx768m -XX:MaxMetaspaceSize=256m $(executor_launch)"
    fi
    # tokens_cache: the API's token methods (the wallet lists every token held), CREDITS_TOKENS_CACHE
    local tokens=""
    [ "$TOKENS_CACHE" = off ] || tokens=true
    awk -v p2p="$P2P_PORT" -v api="$api_port" -v apiexec="$apiexec" -v cmd="$command" -v tokens="$tokens" '
        /^\[/ { section = $0 }
        section == "[storage]" || section == "[snapshot]" { next }
        section == "[host_input]" && /^port=/ { print "port=" p2p; next }
        section == "[api]" && /^tokens_cache=/ { next }
        section == "[api]" && /^port=/ { print "port=" api; if (tokens != "") print "tokens_cache=" tokens; next }
        section == "[api]" && /^apiexec_port=/ { print "apiexec_port=" apiexec; next }
        section == "[api]" && /^executor_command=/ { print "executor_command=" cmd; next }
        section == "[api]" && /^executor_multi_instance=/ { print "executor_multi_instance=true"; next }
        { print }
    ' "$OPT/config.ini.template" > config.ini.new
    # snapshots, before [storage] (which stays the last section): served to the neighbours
    # (CREDITS_SERVE_SNAPSHOT); fetched from them at a first start unless CREDITS_SNAPSHOT=off, or on
    # berkeleydb, which cannot hold a database that starts above block 0 (it syncs from block 0)
    local fetch=auto
    { [ "$SNAPSHOT" = off ] || [ "$BACKEND" = berkeleydb ]; } && fetch=off
    printf '\n[snapshot]\nserve=%s\nfetch=%s\n' "$SERVE" "$fetch" >> config.ini.new
    [ -z "$MIN_SOURCES" ] || printf 'min_sources=%s\n' "$MIN_SOURCES" >> config.ini.new
    if [ "$STORAGE" = pruned ]; then
        printf '\n[storage]\n; pruned storage: only recent blocks are kept, from the last checkpoint but one\ncheckpoint_every=100000\ncheckpoint_keep=2\nprune_keep_blocks=1000\ndb_backend=%s\n' "$BACKEND" >> config.ini.new
    else
        printf '\n[storage]\ndb_backend=%s\n' "$BACKEND" >> config.ini.new
        # a full node from a snapshot fetches the older blocks from its neighbours (backward sync)
        [ "$BACKFILL" = on ] || printf 'backfill=off\n' >> config.ini.new
    fi
    mv config.ini.new config.ini
    log "config.ini written: $STORAGE storage on $BACKEND, p2p port $P2P_PORT, API $API, executor $EXECUTOR, token cache $TOKENS_CACHE, snapshots: serve $SERVE, fetch $fetch"
}

# set_community_bootstrap <true|false>: enabled= in [community_bootstrap] of config.ini
set_community_bootstrap() {
    awk -v v="$1" '
        function add() { print "[community_bootstrap]"; print "enabled=" v; print ""; done = 1 }
        /^[[:space:]]*\[/ {
            if (in_s && !done) { print "enabled=" v; done = 1 }
            in_s = ($0 ~ /^[[:space:]]*\[community_bootstrap\]/)
            if (!done && !has && $0 ~ /^[[:space:]]*\[storage\]/) add()
        }
        in_s && /^[[:space:]]*enabled[[:space:]]*=/ { if (!done) print "enabled=" v; done = 1; next }
        { print }
        END { if (!done) { if (!in_s) { print ""; print "[community_bootstrap]" } print "enabled=" v } }
    ' has="$(grep -c '^[[:space:]]*\[community_bootstrap\]' config.ini || true)" config.ini > config.ini.new && mv config.ini.new config.ini
}

# what config.ini asks for: "<pruned|full> <backend>"
config_storage() {
    awk -F= '
        /^\[/ { section = $0; next }
        section == "[storage]" && $1 == "prune_keep_blocks" { keep = $2 + 0 }
        section == "[storage]" && ($1 == "db_backend" || ($1 == "block_db" && backend == "")) { backend = $2 }
        END {
            if (backend == "" || backend == "berkeley") backend = "berkeleydb"
            if (backend == "rocks") backend = "rocksdb"
            print (keep > 0 ? "pruned" : "full"), backend
        }' config.ini
}

# db/.lock alone is no data: the node locks an existing db/ before it opens the database
has_data() { [ -d db ] && [ -n "$(ls -A db 2>/dev/null | grep -vxF .lock)" ]; }

first_start=0
download=0
[ -f config.ini ] || { write_config; first_start=1; }
migrate_executor_command
read -r cfg_mode cfg_backend < <(config_storage)
if [ "$first_start" = 0 ]; then
    [ "$STORAGE" = "$cfg_mode" ] || log "warning: CREDITS_STORAGE=$STORAGE, but config.ini runs a $cfg_mode node; config.ini is used"
    [ -z "${CREDITS_DB_BACKEND:-}" ] || [ "$BACKEND" = "$cfg_backend" ] \
        || log "warning: CREDITS_DB_BACKEND=$BACKEND, but config.ini uses $cfg_backend; config.ini is used"
fi

if [ "$RESET" = 1 ] && { has_data || [ -e caches ] || [ -e qs ]; }; then
    old=old-$(date -u +%Y%m%d-%H%M%S)
    mkdir "$old"
    for p in db caches qs roundstat.dat smartcontracts.dat snapshot.json snapshot.verified snapshot.mismatch snapshot.sources.json \
             snapshot-tmp snapshot-download snapshot .storage reorg-episode.json fork-held.json resolve-approved.json; do
        [ ! -e "$p" ] || mv "$p" "$old/"
    done
    log "CREDITS_RESET=1: the previous state is in $DATA/$old; remove CREDITS_RESET from .env"
fi

[ ! -f snapshot.mismatch ] || refuse "the state restored from a snapshot did not match the snapshot's digest" 4

if has_data; then
    if [ -f .storage ]; then
        read -r rec_mode rec_backend < <(sed -E 's/mode=([a-z]+) backend=([a-z]+)/\1 \2/' .storage)
        if [ "$rec_backend" != "$cfg_backend" ]; then
            if [ "${CREDITS_CONVERT_DB:-}" = yes ]; then
                log "converting the block database from $rec_backend to $cfg_backend (CREDITS_CONVERT_DB=yes)"
            else
                refuse "the data was written by $rec_backend, config.ini asks for $cfg_backend: set CREDITS_CONVERT_DB=yes to convert it, or set CREDITS_DB_BACKEND=$rec_backend (and db_backend in config.ini)" 3
            fi
        fi
        if [ "$rec_mode" = pruned ] && [ "$cfg_mode" = full ]; then
            log "switching from pruned to full storage: the node keeps its blocks and fetches the older ones in the background (backfill)"
        fi
        if [ "$rec_mode" = full ] && [ "$cfg_mode" = pruned ]; then
            log "switching from full to pruned storage: old blocks are removed at the next checkpoints"
        fi
    fi
elif [ "$SNAPSHOT" = github ]; then
    if [ "$cfg_backend" = berkeleydb ]; then
        log "a BerkeleyDB node cannot start from a snapshot: syncing from block 0"
    else
        download=1   # below, once the keys exist
        [ "$cfg_mode" = pruned ] \
            || log "a full node starts from the snapshot, then fetches the older blocks from its neighbours in the background (on mainnet about 2 to 3 days, and about 250 to 300 GB with rocksdb, 400 GB or more with lmdb; CREDITS_BACKFILL=off keeps the snapshot's blocks only)"
    fi
fi
echo "mode=$cfg_mode backend=$cfg_backend" > .storage
# the node decides from db/ itself (nothing to do when the formats match): passed on every start, so
# a conversion refused or paused by the node is retried after .storage already follows config.ini
[ "${CREDITS_CONVERT_DB:-}" != yes ] || CONVERT_ARGS=(--convert-db)

for f in settings.properties known_hosts.txt default_confidants.txt; do
    [ -e "$f" ] || cp "$OPT/$f" "$f"
done
# the image's version, on every start: the node puts it in the snapshots it builds
[ ! -e "$OPT/VERSION" ] || cp -f "$OPT/VERSION" VERSION
# the community bootstrap fallback's list, on every start: each image brings the list of its release
# (an operator's own list goes in config.ini, [community_bootstrap] confidants=)
[ ! -e "$OPT/community_bootstrap.txt" ] || cp -f "$OPT/community_bootstrap.txt" community_bootstrap.txt
# CREDITS_COMMUNITY_BOOTSTRAP=on|off: [community_bootstrap] enabled in config.ini (the section goes
# before [storage], which stays the last one, when missing); the other keys of the section are kept
if [ -n "$COMMUNITY_BOOTSTRAP" ]; then
    cb_value=true
    [ "$COMMUNITY_BOOTSTRAP" = on ] || cb_value=false
    set_community_bootstrap "$cb_value"
    log "community bootstrap fallback: $COMMUNITY_BOOTSTRAP (CREDITS_COMMUNITY_BOOTSTRAP, [community_bootstrap] enabled=$cb_value)"
fi
# the serving nodes of the weekly survey, when the package has them
[ ! -e "$OPT/snapshot_sources.txt" ] || [ -e snapshot_sources.txt ] || cp "$OPT/snapshot_sources.txt" snapshot_sources.txt
if [ ! -f keys/NodePublic.txt ]; then
    log "new node keys, public key $(python3 "$OPT/keygen.py" keys); back up $DATA/keys"
fi
# a key encrypted by the node (88 bytes, 64 in clear) would make the node wait for a password that
# nobody can type in a container: stop with the way out instead
key_bytes() { python3 -c 'import sys, base58; t = open(sys.argv[1]).readline().strip(); print(len(base58.b58decode(t)) if t else 0)' "$1" 2>/dev/null || echo 0; }
if [ "$(key_bytes keys/NodePrivate.txt)" = 88 ]; then
    log "NOT STARTING: keys/NodePrivate.txt is encrypted with a password, which the node would ask at every start and a container cannot type."
    log "Turn it into the plain key once (it asks the password and keeps the encrypted file next to it):"
    log "    docker compose stop && docker compose run --rm node decrypt-key && docker compose up -d"
    exit 3
fi
mkdir -p log
if [ "$download" = 1 ]; then
    # explicit, on request of this image: the node's normal start never downloads from GitHub
    log "downloading the latest snapshot from $SNAPSHOT_URL"
    download_rc=0
    "$OPT/node" --db-path db --config-file config.ini --public-key-file keys/NodePublic.txt --private-key-file keys/NodePrivate.txt \
        --download-snapshot "$SNAPSHOT_URL" || download_rc=$?
    if [ "$download_rc" = 0 ]; then
        log "snapshot restored"
    else
        log "no snapshot downloaded (exit $download_rc): the node looks for one among its neighbours, then syncs from block 0"
    fi
fi
find log -maxdepth 1 -name 'executor-log-*.txt' -mtime +7 -delete 2>/dev/null || true

# the node checks a restored snapshot itself at its first start: snapshot.verified, or
# snapshot.mismatch and exit code 4 (refused above at the next start)
exec "$OPT/node" --db-path db --config-file config.ini \
    --public-key-file keys/NodePublic.txt --private-key-file keys/NodePrivate.txt \
    "${CONVERT_ARGS[@]}"
