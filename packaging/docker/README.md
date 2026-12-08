# Credits node in Docker

```sh
mkdir credits && cd credits
curl -fsSLO https://raw.githubusercontent.com/CreditsCommunity/node/master/packaging/docker/docker-compose.yml
curl -fsSL -o .env https://raw.githubusercontent.com/CreditsCommunity/node/master/packaging/docker/.env.example
docker compose up -d && docker compose logs -f
```

A pruned node (the default) starts from a snapshot instead of syncing from block 0 for days. On its first start, with `CREDITS_SNAPSHOT=github` (the default), the container runs `node --download-snapshot`: it downloads the latest snapshot published on GitHub, checks every file against its signed manifest and restores it. When that fails, the node looks for a snapshot among its p2p neighbours (the community nodes that serve one) and, after `fetch_wait` (10 minutes) without one, syncs from block 0. `CREDITS_SNAPSHOT=p2p` skips the GitHub download, `off` syncs from block 0. The node checks a restored snapshot's state digest at its first start and stops if it differs.

A full node (`CREDITS_STORAGE=full`) on rocksdb, its default, or on lmdb (`CREDITS_DB_BACKEND=lmdb`) starts from the snapshot the same way. Then it fetches the older blocks from its neighbours in the background, down to block 0 (backward sync). It takes part in the network meanwhile, and the API serves each block and history as it arrives. On mainnet that is about 186 million blocks: about 2 to 3 days (more on a slow disk or few cores), and the disk of a full node, about 250 to 300 GB with rocksdb or 400 GB or more with lmdb. `CREDITS_BACKFILL=off` keeps only the snapshot's blocks. A full node on berkeleydb (`CREDITS_DB_BACKEND=berkeleydb`, the official node's format) syncs from block 0, as the official node does: a berkeleydb database cannot start above block 0. Until community.17 the full default was berkeleydb; an existing `config.ini` keeps the backend it names. The container's limits in `docker-compose.yml` (`CREDITS_CPUS`, default 1.5, and `CREDITS_MEMORY`, default `4g`, in `.env`) fit a pruned node: for a full node set `CREDITS_CPUS=4` and `CREDITS_MEMORY=8g`. See `docs/storage.md`, "Backward sync".

The node also serves its own snapshots to its neighbours (`CREDITS_SERVE_SNAPSHOT=on`, the default; at most 2 MB/s, half while it is a confidant). See `docs/snapshots.md`.

The community bootstrap fallback is on: if every official node stops at once, after 20 minutes without a block (and no neighbour ahead) more than half of the community nodes listed in the image's `community_bootstrap.txt` may restart the network, and the official nodes take those blocks when they return. The log says `COMMUNITY BOOTSTRAP: fallback armed` at the start. The container copies the image's list to `~/.credits/community_bootstrap.txt` at every start, so each release brings its own list. `CREDITS_COMMUNITY_BOOTSTRAP=off` turns it off (it sets `[community_bootstrap] enabled=false` in `config.ini` at every start, `on` sets `true`); unset, `config.ini` decides. Your own list goes in `config.ini` (`confidants=`). See "Community bootstrap fallback" in `docs/differences.md`.

## Data: `~/.credits`

| Path | What |
| --- | --- |
| `config.ini` | Written from `.env` on the first start, then yours to edit. It wins over `.env` afterwards, which logs a warning if the two differ. |
| `keys/` | The node's identity. **Back it up.** The keys never go into `.env`, the logs or a snapshot. |
| `db/`, `caches/`, `qs/`, `*.dat` | Blocks, caches and checkpoints. |
| `log/` | Node logs (10 × 50 MB) and executor logs (kept 7 days). |
| `wallet/` | The wallet's key files (encrypted), configuration and lists. **Back it up**, with the 24-word phrases on paper. |
| `snapshot.json`, `snapshot.verified` | The snapshot this node started from, and its digest check at the first start. |
| `snapshot.mismatch` | The restored state did not match the snapshot: the node does not start until it is removed (set `CREDITS_RESET=1` once to start over). |
| `snapshot/` | The snapshots this node builds and serves to its neighbours. |
| `community_bootstrap.txt` | The community bootstrap fallback's list, the image's (replaced at every start). |
| `snapshot-download/` | A download in progress; the next first start resumes it. |

The container runs as uid 1000: the directory must be writable by it (`sudo chown -R 1000 ~/.credits`), or set `user:` in the compose file to your own uid. Keep `user:` a non-root uid: the node, its keys and the wallet's key store must not run or be written as root.

## The wallet

The image has the terminal wallet, `credits-wallet`, on the `PATH`. Its keys and configuration go
to `/data/wallet` (`~/.credits/wallet` on the host): back that folder up with `keys/`. The wallet
talks to the node's API, so set `CREDITS_API=on`; `CREDITS_TOKENS_CACHE=on` lets it list every
token an account holds (both are written to `config.ini` on the first start only: later, edit
`port` and `tokens_cache` in its `[api]` section). Then:

```sh
docker compose exec node credits-wallet            # the terminal interface
docker compose exec node credits-wallet status
```

The node's own key, `keys/NodePrivate.txt`, is the wallet's account `node` (marked NODE KEY, the
default): the address of the node's rewards and of the delegations to it. The wallet reads it in
place (`CREDITS_WALLET_NODE_KEY`), without copying or encrypting it: it is in clear on the volume,
as the node needs it, so keep on it only what the node needs and savings in a separate account
(`credits-wallet account new NAME`). The wallet uses the key only if it and `keys/` belong to the
container's user (uid 1000) and nobody else can write to them: with a bind mount, `sudo chown -R
1000 ~/.credits` (above), and keep `keys/NodePrivate.txt` at mode 600.

On mainnet every transfer is real. The user guide is `/opt/credits/wallet-guide.md` in the image,
and [docs/guide.md](https://github.com/CreditsCommunity/wallet/blob/main/docs/guide.md) of the wallet.

## An existing node key

To run with the identity of a node you already have, stop the container, save the keys it made,
copy your two files into `keys/` (owned by uid 1000, mode 600) and start again; the container makes
new keys only when `keys/NodePublic.txt` is missing. Never run two nodes with one key: stop every
node that uses it first, an official one or one on another machine too. Keep an offline copy of the
original files.

A key encrypted with a password by the node (`--encryptkey`) cannot be used as it is: the node would
ask the password at every start, and nobody can type it in a container. The container then stops
with `NOT STARTING: keys/NodePrivate.txt is encrypted`, and with `restart: unless-stopped` it keeps
restarting with that message until you stop it. Turn it into the plain key once:

```sh
docker compose stop
sudo cp -a ~/.credits/keys ~/.credits/keys.generated-$(date +%F)   # the keys the container made
sudo cp old/NodePrivate.txt old/NodePublic.txt ~/.credits/keys/
sudo chown 1000:1000 ~/.credits/keys/NodePrivate.txt ~/.credits/keys/NodePublic.txt
sudo chmod 600 ~/.credits/keys/NodePrivate.txt ~/.credits/keys/NodePublic.txt
docker compose run --rm node decrypt-key        # press p, then type the old password
docker compose up -d
```

`decrypt-key` runs the node's `--decryptkey` on `keys/`: no network, configuration or database. It
checks that the key matches `NodePublic.txt`, writes the plain key in place (mode 600), keeps the
encrypted file as `keys/NodePrivate.txt.encrypted-<date>-<time>` and prints the address. A wrong
password asks again. The password can also be piped:
`printf 'p\n%s\n' "$PW" | docker compose run --rm -T node decrypt-key`. Opening the key takes about
1 GB of free memory for a few seconds: `CREDITS_MEMORY` must be at least about `1.2g` (default `4g`).
A plain key is as exposed as the machine it is on.

## FORK HELD

When the node refuses a competing chain (a rollback deeper than `max_auto_rollback`, 100 blocks by
default, or blocks not confirmed by the confidants it trusts), it keeps its chain, writes
`fork-held.json` to the data directory, shows `| FORK HELD` on every round line with a detail line
once a minute, and the healthcheck reports the container unhealthy with the two choices. Check with
other nodes or the monitor first, then:

```sh
# this node's chain is the right one: it keeps refusing that branch and stops reporting it
docker compose exec node touch /data/dismiss-fork     # stopped container: docker compose run --rm node dismiss-fork
# the other chain is the right one: cut at the recorded fork point, then follow the other chain
docker compose stop && docker compose run --rm node resolve-fork && docker compose up -d
# or cut by hand at a block of your choice (the last one to keep)
docker compose stop && docker compose run --rm node set-bc-top <sequence> && docker compose up -d
```

`resolve-fork` removes nothing when there is no record, the fork was dismissed, or the block at the
recorded fork point is no longer the recorded one. When the node knows only an upper bound of the
fork point, it finds the last common block itself within a minute or two. If it can verify the
point (the detail line says `the last common block, verified`), `resolve-fork` cuts there, and
after the cut the node takes at the next height only the other chain's block it verified, so that
neighbours still on the abandoned branch do not sync it back (30 minutes at most). If it
cannot (`NOT verified`), `resolve-fork` cuts at the upper bound. After checking the located block
with other nodes, `docker compose run --rm node resolve-fork to-located` cuts at it instead, without
asking. With a key encrypted by the node, `resolve-fork`
and `set-bc-top` start the node, which asks the key's password in the terminal (`docker compose run`
is interactive). See "If your node reports FORK HELD" in `docs/quick-start.md`.

The files `reorg-episode.json`, `fork-held.json` and `resolve-approved.json` in `~/.credits` describe
the database in `db/`: `CREDITS_RESET=1` and a snapshot restore remove them; if you delete `db/` by
hand, delete them too.

While a fork is held the container is reported unhealthy. Plain Docker Compose with `restart:
unless-stopped` (this file) does not restart it for that, which is what you want: a restart changes
nothing. Docker Swarm, Kubernetes liveness probes or an autoheal container would restart it in a
loop: there, do not act on this healthcheck, or watch `fork-held.json` instead.

## ROUND LAG

A node that keeps missing round packages (`NODE> detect round lag` in many rounds, blocks caught up
by SYNC, its key gray-listed whenever it is trusted; confirmed by a quorum of its neighbours or by its
own chain, most blocks by SYNC; never while it catches up from more than 100 blocks behind, as in an
initial sync) warns `ROUND LAG` once it has lasted 10 minutes
and rebuilds its network sessions by itself, as a restart would (every connection closed, peers
looked up again), then 15 minutes later at the earliest, less and less often, at most 2 an hour. While it lasts, `round-lag.json` in the data directory
has `"persistent": "true"` and the healthcheck reports the container unhealthy; `ROUND LAG over`
in the log and the healthcheck back to healthy mean it caught up. If it goes on:
`docker compose restart`, and check the network of the host.

## Changing the storage

| Change | Result |
| --- | --- |
| Full to pruned, same database | Allowed: old blocks are removed at the next checkpoints. |
| Pruned to full | Allowed: the node keeps its blocks and fetches the pruned ones from its neighbours in the background (backward sync). |
| A different database (`db_backend`) | Refused, unless `CREDITS_CONVERT_DB=yes` is set (see below). |

To start over, set `CREDITS_RESET=1` once. The old data is moved to `~/.credits/old-<date>`, not deleted.

### Changing the block database

To move an existing database to another backend, set `db_backend` in `config.ini` to the new one and set `CREDITS_CONVERT_DB=yes` in `.env`. Stop the node before converting. The node converts the database in place at the next start; it needs about 1 GB free beyond the database when converting from berkeleydb; about the size of the database again when converting from lmdb (its files do not shrink until the conversion ends); up to 4 times the size of the database when converting from rocksdb, which compresses its blocks. The node checks the free space first and names what it needs. It resumes if interrupted. Before converting from berkeleydb, keep a copy of `~/.credits/db`, taken with the node stopped right before the conversion (it takes as much space as `db/`; another disk is fine): a crash during a BerkeleyDB compaction can leave the old database unopenable while blocks are still to convert, and the copy is then the way back (see `docs/storage.md`, Interruptions). Remove `CREDITS_CONVERT_DB` afterwards.

## Upgrades

```sh
docker compose pull && docker compose up -d
```

The data, `config.ini` and the keys stay.
