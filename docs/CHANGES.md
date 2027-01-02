# Changes in the community node

Every pull request merged into this fork since it branched from
[CREDITSCOM/node](https://github.com/CREDITSCOM/node) at `4a95aaaf` (node 4.2.532), grouped by
the first community release that contains it. For what these changes mean when running a node, see
[differences.md](differences.md). Each release is published as
`community-v4.2.532-community.N`, with full and pruned packages and the Docker image
`ghcr.io/creditscommunity/credits-node`.

Add a line here with every merged pull request. When a release is cut, move the "Not released yet"
lines under the new release.

## In short

- **Storage.** You can choose the block database: BerkeleyDB (the official one), LMDB or RocksDB.
  An existing database converts to another backend in place, and an interrupted conversion
  resumes. See [storage.md](storage.md).
- **Pruned nodes.** A pruned node keeps only the latest blocks. It starts from a snapshot, and
  rebuilds its transaction index and block hashes without a slow start.
- **Safety fixes.** Remote crashes and out-of-bounds reads in network and block parsing are fixed,
  and so are races in the smart-contract solver. Quick-start checkpoints are checked against the
  chain, and governance state now survives a quick start.
- **Snapshots.** A node builds, verifies and restores signed snapshots itself, downloads the one
  published on GitHub on request, and shares snapshots with its p2p neighbours, so that a new node
  starts in minutes from several independent sources. See [snapshots.md](snapshots.md).
- **Windows and macOS.** Packages for Windows (x64) and macOS (Apple Silicon), with a mainnet check
  that the three systems agree on the state.
- **Full nodes from a snapshot.** A full node on LMDB or RocksDB starts from the snapshot in minutes
  and fetches the older blocks from its neighbours in the background (backward sync), each checked
  against the chain; consensus keeps priority. See [storage.md](storage.md).
- **Wallet state digest.** A digest of all wallet state, logged every 1000 blocks, lets different
  nodes and builds compare their state.
- **Wallet.** A terminal wallet, `credits-wallet`, ships in every package and in the Docker image;
  the set-up can use the node's own key as its account.
- **Continuous integration.**
  - unit tests;
  - private networks of 5 to 61 nodes, with smart contracts read and written;
  - a robustness suite: crashes, power cuts, full disks, network faults, mixed binaries, every
    storage backend, conversions;
  - upgrades from the official node, tested on mainnet data;
  - release packages and the Docker image.

## Not released yet

| PR | Change |
|---|---|
| #233 | ci: macOS jobs that never got a runner are rerun once at once and then about every two hours for a day, at most 8 attempts (before: twice, both within about an hour, while the shortage lasted). Rules in `ci/rerun-unacquired.sh` |
| #232 | Packaging: `update.sh` run by root takes a process for the folder's node only when it runs this folder's `node` program as root, as the folder's owner or in the node's own system service, and starts it again by itself only with plain options (`--config-file`, `--db-path`, files of root's in the folder). Before, in a folder owned by root, any user's process called `node` working there was stopped and its command line run again as root. A node started from another service (cron, say) no longer stops that service. Not in any release. |
| #231 | ci: `ci/snapshot/compare_wallets.py` reads the heads of all nodes at the same moment, after finding which answer. Read one after another, official nodes that did not answer made the later ones look some 40 blocks ahead, and the pruned snapshot was not published from 2026-12-25 to 2026-12-28. CI only |
| #230 | Packaging: `update.sh` (Linux, macOS) and `update.bat`/`update.ps1` (Windows) update a node folder in place: download and checksum, stop, replace the program files with a backup and `--rollback`, merge the configuration, optional clean start, set-up, restart. The set-ups also fit the executor range in `config.pruned.ini`. |

## community.20.5.2 — 2026-12-15

Release 20.5.2 makes the conversion of a large BerkeleyDB database practical: the old file is compacted only when the disk runs short, and the conversion pauses before it fills the disk (#228). Everything else is 20.5.1. Only operators converting a BerkeleyDB database (`--convert-db`) need it.

| PR | Change |
|---|---|
| release | community.20.5.2, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.5.2 |
| #228 | csdb: a berkeleydb conversion compacts only when the space runs short. A NAS converting a 736 GB BerkeleyDB database to rocksdb spent more than two hours in the compaction after its first batch, with no log line: one compaction is a pass over the whole file, and it ran after every batch (about 1,900 on mainnet). It now runs after a batch only when less than 32 GB is free on the volume of `db/` (logged before it starts); below 4 GB free the conversion pauses after the batch (resumable) instead of filling the disk. Tests for both. No consensus change |

## community.20.5.1 — 2026-12-15

Release 20.5.1 fixes the Docker image of 20.5: a container updated from an earlier image kept `executor_commit_max=1558` and refused the new executor (build 1567), so it ran no contract (#226). The node binary, the executor and the packages' `config.ini` are those of 20.5. Docker users on 20.5 should update the image or set `executor_commit_max=1567` in `config.ini`.

| PR | Change |
|---|---|
| release | community.20.5.1, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.5.1 |
| #226 | packaging: the Docker entrypoint raises `executor_commit_max` with the image's executor. A `config.ini` written by an earlier image kept 1558 while the 20.5 image ships build 1567: the entrypoint updated the launch line, but the node refused the executor (`Executor commit number: 1567 is out of range (1518 .. 1558)`) and ran no contract. When `executor_command` starts the image's own executor, the value is raised to the image's template; a higher one is kept. The entrypoint test covers both. No node change |

## community.20.5 — 2026-12-15

Release 20.5 is a point release of 20: the protocol and the announced minor version (20) are unchanged. It ships the contract executor executor-community-4 (build 1567), a hardened executor that starts as a Java module (#224): the packages, the guided set-up and the Docker image start it the new way, and contract results stay those of build 1518. Upgrading is recommended for every node that runs contracts. An existing install upgraded by hand needs the package's `contract-executor-core.jar`, `contract-executor.args` and `executor_command` (or the set-up run again); `executor_commit_max` must accept build 1567.

| PR | Change |
|---|---|
| release | community.20.5, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.5 |
| #219 | ci: zips are unpacked with `python -m zipfile` in platform-sync, mainnet-join, setup-test and testnet-platforms: the Windows runner image no longer has `unzip`, and the platform check of the community.20.4 release failed on it (run 49093327564). No node change |
| #220 | ci: a manual platform-sync run takes the packages of a Release run whose two packaging jobs succeeded, not only of a run that succeeded as a whole; the community.20.4 packages were checked that way after #219 (run 49097185847: Linux, Windows and macOS logged the same digests) and the Windows and macOS packages published. No node change |
| #222 | ci: `rerun-unacquired` also reruns the Platform consensus check when a sync job never got a runner (the scheduled check of 2026-12-13 failed so: macOS not acquired, then `Compare the digests` had no macOS digests); the comparison job is rerun with it. No node change |
| #224 | packaging, api, ci: the packages ship executor-community-4 (build 1567), which starts as the Java module `com.credits.contract.executor`: `executor_command` ends with `@contract-executor.args`, an @argfile next to the jars made for each package's JDK (`packaging/executor-args.sh`); the executor exits with code 4 when started otherwise (e.g. `java -jar`). The set-up downloads the core jar and makes the launch follow the jars in the folder (both ways); the Docker entrypoint writes the image's launch; the executor manager also finds a module launch (jps `ExecutorApp`) and reads only whole pids. The official `config.ini` (`-jar`, build 1518) works unchanged. CI: the test network and the harness launch module executors and can mix both; contract test networks with build 1518 on the odd nodes and build 1567 on the even ones, also with official even nodes, passed. No consensus change: contract results as build 1518 |

## community.20.4 — 2026-12-13

Release 20.4 is a point release of 20: the protocol and the announced minor version (20) are unchanged. A confidant whose next round package comes late now asks for it instead of waiting: on 2026-12-12 a mainnet node behind a NAT was gray-listed 5 times in 8 hours because the package reached it 5-9 s after the other confidants had started the round (#216). A node catching up from far behind no longer warns ROUND LAG and resets its network every hour (#213), and a refused round package no longer leaves the round moved or a stale cache entry behind (#210). Nothing changes consensus. Upgrading is recommended for trusted-capable nodes, above all behind a NAT.

| PR | Change |
|---|---|
| release | community.20.4, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.4 |
| #209 | ci: testnet: with the community bootstrap fallback on and no official node stopped, the fallback may start a network whose regular start never succeeded (49 mixed nodes: the late official confidants are neighbours of almost no one; it started after 20 minutes and every node, official ones included, followed, run 46193360916); a node that acts after it stored a block still fails the run. The `FAIL` lines of the community bootstrap checks were lost to `pipefail` (exit 2 with no message). No node change |
| #210 | csnode: a refused round package leaves no trace. The node moves its round to a round package's round before checking it; when it refused a copy not more trusted than the cached one or an older one, the official code left the round there: it now goes back. A package whose signatures do not verify at the head of the chain (every trusted node each round) stayed in the round package cache, where it could shadow the genuine package of its round, and could leave a confirmation behind: both are taken back, while the round stays where the official node leaves it (back within about two rounds); logged once per round. Kept as official, because a node catching up depends on them: a package with nothing to check it against still moves the round, and one whose signatures do not verify is still taken when the node is not at the head (now logged `taken unverified`). CI: test-build hook `CS_TEST_BAD_ROUND_SIGS` and robustness `net-bad-round-sigs`. No consensus change, no new option |
| #211 | p2p: the submodule follows p2p `master`, now the p2p trunk: CreditsCommunity/p2p#7 merged `community/p9` into it. It moves from `c8474a6` to `38f21ea`, whose code is the same (only the p2p docs and CI differ). No node change |
| #213 | csnode: no ROUND LAG while the node catches up from far behind. A rebuild node syncing from block 0 with 20.3 (17 million blocks behind) warned ROUND LAG about every hour and reset its network sessions each time, and Docker reported it unhealthy: during an initial sync every neighbour is ahead, so the quorum signal confirmed every lag episode. An episode is no longer confirmed by the quorum while the node is more than 100 blocks below its round or below a quorum of its neighbours (`cs::roundlag::catchingUp`); a node lagging a few rounds at the head is still detected. No consensus change |
| #214 | ci: platform jobs that never got a runner are rerun. macOS arm64 jobs often ended `cancelled` after 15 minutes with no runner and no steps, failing the run (6 nightly *Testnet (macOS, Windows)* runs since 2026-11-23); `rerun-unacquired.yml` reruns the failed jobs of that workflow and of *Build node (Windows, macOS)* when every failed job is of that kind, at most twice per run. No node change |
| #215 | ci: snapshot: no wallet is known to differ any more. The snapshot source node and the published snapshot were moved onto a state replayed from block 0 (checkpoint 189,800,000), which agrees with the official majority on every wallet, so `compare_wallets_baseline.tsv` is emptied: any difference now blocks the publication. No node change |
| #216 | csnode: a late round package is asked for. The writer's round package travels by the p2p subtree broadcast (at most 5 peers per k-bucket) and can miss a node; the node only waited (a round+1 message postponed, a request only at a lag of 2 rounds, a confidant asking the next writers after 6 s per place in the writing queue), so a confidant that got the package seconds late missed stages 1-2 and was gray-listed for 1000 rounds (a mainnet node behind a NAT: 5 times in 8 hours on 2026-12-12, the package 5-9 s late with clean TCP). The node now sends `RoundPackRequest`, which the official node answers: 150 ms after a round+1 message to its sender, 400 ms after its own stage 3 to the writer and the next confidant, and, for a node that is not a confidant, one average round (0.6-4 s) after the round start to two confidants; once per round, only if the package has not come (`round package R-<n> not received ... asking`). CI: robustness `net-late-round-package` (test-build hook `CS_TEST_LATE_ROUNDS`: round tables held back until asked): the node follows all rounds, 0.15-0.44 s behind on the held-back ones, never gray-listed, also with official even nodes; the official behaviour (`net-late-round-package-official`, `CS_TEST_NO_LATE_ASK`) follows a sixth of the rounds; `chaos-mixed-ask-*` (manual) run one kind of ask at a time. No consensus change, no new option |
| #217 | ci: the official node the CI networks run reads class names for its log lines as under GCC 9 (`ci/official/gcc13-type-names.patch`, the reflection part of abdd3918). Built here with GCC 13, every `csmeta`/`csname` log line read past the string and killed it: `chaos-mixed` with official even nodes lost an official node in 6 of 10 runs, always in an error line of `Node::getCharacteristic` or `Node::receivingSignatures`. The mainnet official binaries are built with GCC 8.4 and 9.4, where these lines are fine. No node change |

## community.20.3 — 2026-11-28

Release 20.3 is a point release of 20: the protocol and the announced minor version (20) are unchanged. It fixes what cut a mainnet node off on 2026-11-27. A second node behind the same public IP announced the same port as the first one: the official peers' connections meant for the second node reached the first, which took them and lost its own connections to the official nodes; for 17 hours it received a quarter of the rounds and kept its head only by SYNC. Now such a connection is refused, and both nodes log what is wrong (#207). The ROUND LAG safety net of 20.1 did not trigger in that state, because the neighbours' announcements were too stale; it now also confirms a lag by the node's own chain (#206). The community bootstrap fallback (#188) is now on in the community packages and the Docker image, with a 20-minute wait and the list of the 6 mainnet nodes that announce the community version; a folder without the list file, such as an official one, keeps it off (#205). Nothing changes consensus while blocks come. Upgrading is recommended, above all for nodes behind a NAT.

| PR | Change |
|---|---|
| release | community.20.3, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.3 |
| #205 | csnode, packaging: the community bootstrap fallback (#188) on in the community packages and the Docker image: the node reads the keys from `community_bootstrap.txt` when `config.ini` sets no `confidants=` (no file: off, so an official folder is unchanged), `[community_bootstrap] enabled=false` turns it off, `stall_minutes` defaults to 20 (was 30), and the start-up log says whether it is armed, with the number of keys and the wait. The packages ship the list of the 6 mainnet nodes that announce the community version (each with at least 500k stake); the set-up asks, Docker copies the image's list at every start and takes `CREDITS_COMMUNITY_BOOTSTRAP=on\|off`. CI: `COMMUNITY_BOOTSTRAP=default` and the `official-stop-default`, `community-bootstrap-quiet-default`, `community-bootstrap-quiet-cut` and `official-partition-default` robustness scenarios |
| #206 | csnode: the ROUND LAG safety net also confirms a lag by the node's own chain. On 2026-11-27 a mainnet node received a quarter of the rounds and kept its head by SYNC for 17 hours; its neighbours' announcements were too stale for the quorum of #198 (0-3 of 16 ahead), so it never reset. Now, with at least 5 lag episodes, the lag also counts when over the last 10 minutes the chain advanced (60+ blocks), the node stayed within 100 blocks of its round (no catch-up from far behind), more than half of its blocks came by SYNC and it started a round for fewer than half. Round numbers in headers still confirm nothing by themselves; limits (backoff, 2 an hour, no reset while FORK HELD) unchanged; the log and `round-lag.json` name the signal. CI: `net-round-lag-partial` (test-build hooks `CS_TEST_DROP_ROUNDS`: a share of the round tables and of the neighbours' pongs lost until the next reset; `CS_TEST_STAGE_BROADCAST`: stage messages broadcast as between unconnected mainnet confidants): reset by the own-chain signal, then all rounds followed, while the quorum-only detection never confirms (`net-round-lag-partial-blind`); `net-round-lag-healthy` (with and without the stage broadcast) and `net-inflated-rounds` with short settings: no ROUND LAG, no reset. No consensus change, no new option |
| #207 | p2p: a connection meant for another node (a second node announcing this node's address, same public IP and port) is refused, not taken, so it no longer cuts the node off from its official peers; both nodes log what is wrong, the misconfigured one after checking every 10 min who answers at the address its peers record (CreditsCommunity/p2p#6); robustness `net-same-port-behind-nat` |

## community.20.2 — 2026-11-28

Release 20.2 is a point release of 20: the protocol and the announced minor version (20) are unchanged. After a network partition the two sides of the network now find each other again. Before, every node evicted the peers of the other side from its p2p routing table about 30 seconds into the cut and never contacted them again, so after the cut both sides kept running apart, each on its own chain, without noticing. Now a node remembers the peers it lost after they had answered it and pings them again with backoff, contacts the boot nodes missing from its table every 10 minutes, and asks routing-table peers that are not yet neighbours for their version again every minute. In the test network the two sides see each other again 1 to 2 minutes after the cut is lifted. Which chain to follow is decided by the rules already in place: official nodes follow the longer chain, and a community node on the shorter side holds the fork (FORK HELD) until its operator decides. The release also ships the list of known peers verified on 2026-11-27 (#202). Nothing changes consensus, and there is no new option. Upgrading is recommended.

| PR | Change |
|---|---|
| release | community.20.2, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.2 |
| #202 | packaging: `packaging/mainnet/known_hosts.txt` updated with the 18 peers verified on 2026-11-27 by the weekly `known-hosts` job (every one answered every block request); 5 peers no longer seen leave the list |
| #203 | ci: the pruned snapshot is published again when monitor.credits.com refuses the CI runners. Since 2026-11-27 the monitor has answered 403 to them, and the balance check took it as a fault: two scheduled runs published nothing although the node had reached the head. 401, 403 and 429 now count like a monitor that is down: the snapshot is published without the balance comparison, and the release notes say so. The comparison of every wallet with the official nodes still runs. No node change |
| #201 | ci: the weekly `known-hosts` job lists the peers again. From 2026-10-30 every run listed 0 peers and failed although the node had synced from them: the snapshot survey starts the node again in the same folder and replaced `log/log_0.txt` and `known_hosts.txt` before `collect.py` read them. They are now set aside during the survey (its own log goes to `log-survey/`). The pull request step updates only an open pull request of this repository's `auto/known-hosts` branch: it had edited the merged #36. No node change |
| #200 | p2p, net, ci: the two sides of a network partition find each other again. The p2p routing table evicts a peer after three unanswered pings (about 30 s); after a longer cut every node of the other side was evicted and never sent a datagram again (lookups ask only the side still in the table, boot nodes are looked up again only when the table is empty), so both sides stayed apart on their own chains without noticing (robustness `official-partition`: 4 own-side neighbours on every node, two chains to the end). p2p bumped to CreditsCommunity/p2p#5: a peer evicted after it had answered our pings is kept and pinged again at its recorded endpoint (30 s, 60, 120, then every 180 s, for 24 h; at most 64, 4 endpoints per id, 16 pings per 8 s); a returning peer brings a lookup that reaches its side; boot nodes missing from the table are pinged every 10 minutes. Ids are unauthenticated (an official ping answer has no nonce or signature): a ping answer counts only from the endpoint pinged within 8 s, lost peers are kept per endpoint, a returning peer never displaces an entry of the routing table (an id held at another endpoint keeps it out until the pinger evicts that entry, as in the official code). The hosts file written at stop also keeps the lost peers. net: every 60 s, below the neighbour limit, the k-bucket peers that are neither neighbours nor in the compatible pool are asked for their version again (at most 16, no lookup): a version request lost in a cut or on a one-way link was never repeated. CI: the partition scenarios assert that every node has a neighbour of the other side within `REDISCOVER_MINUTES` (5) after the cut is lifted; `official-partition` checks option A of #189 (official nodes on one side, community nodes on the other hold the fork) instead of one chain; new `net-partition-split` (community-only, n6-n7 against n1-n5 for 6 minutes). No consensus change, no new option |

## community.20.1 — 2026-11-24

Release 20.1 is a point release of 20: the protocol and the announced minor version (20) are unchanged. It lets nodes behind a NAT (for example a home NAS with port 9510 forwarded by hand, no UPnP) recover after a network outage. Before, peers recorded the TCP port of the node's outgoing connection, an ephemeral NAT port where nothing listens. After an outage they could not dial it back and dropped what they had to relay, so the node could stay rounds behind and get its key gray-listed until restarted. This is seen on mainnet and probably caused the lag of a community node on 2026-11-24. The p2p layer (submodule bumped to acfccf8) now records the announced port and no longer drops healthy connections when one closes, and a node behind a NAT keeps its connections open with pings to its routing-table peers. A new safety net, `ROUND LAG`, acts when a lag of 10 minutes is confirmed by several neighbours: the node warns and rebuilds its network connections, with backoff and never while FORK HELD, and the Docker healthcheck reports unhealthy while it lasts; the `detect round lag` line is logged once per round. Nothing changes consensus. Upgrading is recommended for nodes behind a NAT.

| PR | Change |
|---|---|
| release | community.20.1, a point release of 20: `MINOR_NODE_VERSION` stays 20, the package and the tag carry 4.2.532-community.20.1 |
| #198 | net, csnode: a node behind a NAT stays reachable after a network outage, and a round lag that persists is reported and acted on. Prompted by a mainnet NAS node 2-10 rounds behind for 5 hours after an outage on 2026-11-24 until restarted, probably for the reason below (seen on mainnet: that node, behind a NAT without UPnP, failed to dial another NAT'd community node 229 times in 8 hours at the port recorded from its connection; its p2p log does not cover the start of the lag). p2p bumped to 111f8ca (CreditsCommunity/p2p#4): the routing table keeps the TCP port a peer announces instead of the source port of the connection it opened (an ephemeral port nothing listens on, official since 2020: once that connection closed the peer could not dial the node again and dropped what it sent it, round packages included; seen on mainnet and in the test network), a dropped connection erases only itself, `net::Host::Reset` (pending dials abandoned). A node behind a NAT pings the k-bucket peers of its routing table every 2 s (at most 32 non-neighbours a time, about 160 peers covered; no queue for unknown ids, no lookup), so that official peers, which still record the source port, reach it through its own connection. `ROUND LAG` safety net: rounds in which the node saw messages two or more rounds ahead count only when a quorum of distinct neighbours announced blocks ahead of its own; 5 of them in 10 minutes, for 10 minutes, give a `ROUND LAG` warning, a network reset as a restart would (at once, then after 15 min, doubling up to 4 h, at most 2 an hour) and `ROUND LAG over` when it ends; `round-lag.json` makes the Docker healthcheck unhealthy while it persists; no reset while FORK HELD; `detect round lag` once per round. CI: robustness `net-outage-rejoin`, `net-outage-new-address`, `net-inflated-rounds`, `net-round-lag-reset` (the network reset on a live network; test-network builds only read `CS_TEST_ROUNDLAG` and `CS_TEST_RESET_AT_SEQ`) and `net-outage-rejoin-public` (manual). No consensus change, no new option |

## community.20 — 2026-11-23

Release 20 changes how the fee of a transaction that a contract emits (a payout) is charged. #196 restores the original sequential rule: the fee goes to the initiator of the contract's execution that precedes the payout in the block, counting only executions the block declares successful. It applies on both the live and the sync path. This is consensus-relevant for balances: official nodes that follow the network live have applied a different rule since official 4.2.419 (2019), so on a block with two or more successful executions of the same contract by different callers, followed by payouts, community nodes and live official nodes compute different balances for those callers. This has not happened since 2021. The node logs `EMITTED FEE RULE` for such blocks; see "Known risk: fees of contract payouts" in `docs/differences.md`. The published snapshots are not affected. #195 adds a full wallet comparison against official nodes before each snapshot is published.

| PR | Change |
|---|---|
| #196 | solver: the fee of a contract payout is always charged by the original sequential rule: to the initiator of the contract's highest execution among its new_states before the payout in the block that the block declares successful (non-zero hash or non-empty value), whether or not the node reproduced it, never below the contract's execution before the block (that execution when none precedes the payout). Replaces the latest-execution rule of #94. The mainnet majority holds the sequential values for the whole history: the two rules charge 1,299 payouts differently, in 1,064 blocks of 2019–2020, which community.12–.19 charged by the latest rule on any node that processed them (a sync from block 0 or a slow start: 109 wallets); no such block since 2021. Known risk: every official node that follows the rounds live applies the latest rule (official 4.2.419 and later), so if such a block occurs again, community nodes and live official nodes hold different balances for its callers, by whole fees, until the official nodes re-sync it (a reward split or a transaction near a wallet's balance can be judged differently); the node logs one `EMITTED FEE RULE:` warning per such block naming the block, contract, payouts, wallets and fees, with no change to what it computes or signs (docs/differences.md, "Known risk: fees of contract payouts"). Nodes that follow the rounds live, sync or replay compute the same; a rollback refunds the charged execution (recorded in memory for a charge that is not a new_state of the block; after a restart or a cut, `ref_execute`). Consensus-relevant |
| #195 | ci: full wallet comparison with the official nodes. `ci/snapshot/compare_wallets.py` (standard library only) reads every wallet of a node and of at least 3 official mainnet nodes, re-reads the differing ones until they stop moving, and compares the node with the official majority; each difference is classified by its delta (a multiple of an emitted-transaction fee, or other) and official splits are recorded. The wallets where the snapshot lineage is known to differ (25, plus 3 official splits) are in `compare_wallets_baseline.tsv`: reported, only a new or changed difference fails. The snapshot workflow runs it before publishing; `wallet-compare.yml` checks it on an official node on a change, weekly and by hand (see `docs/snapshots.md`). CI only |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 20 |

## community.19 — 2026-11-22

Release 19 makes the node safer in a network split and shows who keeps the network going. Behaviour-relevant: #189 bounds automatic chain reorganisations (`[params] max_auto_rollback`, default 100); when the node would unwind more, it keeps its chain and reports FORK HELD until the operator decides (`--resolve-fork` / `--set-bc-top`, or `dismiss-fork`), with #192 and #193 as follow-ups that make the fork point search and the cut reliable; #188 adds the community bootstrap fallback, an expert option that is off by default; #191 adds the `PEERS` log line and `peer-status.json`. Nothing changes the consensus rules or the block format. The rest is CI and documentation.

| PR | Change |
|---|---|
| #193 | csnode: two fixes to the FORK HELD operator flow of #189/#192. The fork point search asks a short list of neighbours in turn instead of only the peer of the refused block, which may sit on the node's own side (it relayed the block) and then locates nothing: official-version peers and peers announcing more blocks first, then those that sent a refused block; the next one after a timeout, a useless answer or a point that does not verify, within the same rate limits; the point is still exact only when the peer's next block verifies against the node's own confidants. After `--resolve-fork` cuts at an exact point, the node prefers the chosen branch once: until it is past the next height it stores there only the chosen block (the verified block of the search, or the recorded competing block), refuses any other block there and in the cache above it, does not cache a block of the abandoned branch while the preference lasts (built on the abandoned block, or on a block of that branch confirmed by its parent's confidants) and drops those cached before once, nothing else, and asks first, in random order, a few peers that likely have it (one that brings no block within 20 s, or answers without moving the head, is dropped from them; with none left, the usual random choice); before, neighbours still on the abandoned branch synced it straight back on top of the cut. The preference ends when the chosen block is stored; after 30 minutes without it (logged as an error) only the abandoned block stays refused until the operator cuts again. Kept in `resolve-approved.json`; it only refuses blocks. Local only |
| #192 | csnode: FORK HELD follow-ups to #189. A cut at start-up (`--resolve-fork`, `--set-bc-top`) also removes the block hashes above the new top and sets aside (`qs/<n>.bad`) the quick-start checkpoints above it; on a pruned node, or one still fetching its older blocks, a cut with no checkpoint left at or below the new top is refused, since such a node cannot slow-start; so the first start after it no longer stops (exit 255) on the shutdown checkpoint saved at the old head. While FORK HELD with only an upper bound of the fork point, the node finds the last common block itself: it asks the peer of the refused block for a few of its blocks below the bound (usual block requests, one every 6 s at most, down to 20 × `max_auto_rollback` blocks), compares hashes; when the peer's next block verifies against the confidants of the node's own block there (signatures and confirmations, as for a synced block), the point is recorded as exact in `fork-held.json` and `--resolve-fork` cuts there in one run. An unverified point (a bootstrap block, a wrong answer) or a fork deeper than the search is only a hint: `--resolve-fork` cuts at the upper bound, and at the hint only with `--resolve-fork --to-located` (Docker `resolve-fork to-located`); it prints the bound, the located point, its status and the blocks it removes before cutting. Read-only: nothing is stored, unwound or approved. Local only |
| #191 | csnode: who keeps the network going, in the log and the status. A `PEERS` line once at the start and every 10 minutes: the neighbours by announced version (official 4.2.532 when the minor version is 0, community above, unknown when not announced), the official/community share of the trusted seats of the last 1000 stored blocks, and how often this node was trusted. `OFFICIAL NODES GONE` (no official neighbour for 10 minutes, or no official confidant among the trusted of the last 200 rounds), `OFFICIAL NODES BACK`, and a `TRUSTED SEATS COMMUNITY-ONLY` warning, each once on the change and then at most every 10 minutes. `peer-status.json` next to the database (atomic, fsynced), printed by the Docker healthcheck without making it unhealthy; the FORK HELD detail line says whether the refused peer is an official or a community node. Log and status only: nothing sent, signed or validated differently, no new option |
| #188 | csnode: community bootstrap fallback, an expert option off by default (`[community_bootstrap] confidants=`, `stall_minutes=`): after a long stall without blocks, rounds or regular bootstraps, nodes with the list may restart the network with a table of initial and listed keys signed by its starter; official nodes then sync the blocks. After a partition the community side reports FORK HELD (#189) and its operator chooses `--resolve-fork` / `--set-bc-top` (official chain) or `dismiss-fork` (community chain). CI: `official-stop-*`, `official-partition*` and `community-bootstrap-quiet` robustness scenarios (consensus-adjacent, reviewed before merge). A set at the highest block whose listed keys are no majority of the list falls back to the regular table of its initial confidants, so the option never holds back a regular restart. FORK HELD (#189): a new episode's first refused block is logged at once. CI: the snapshot stress check takes the median one-minute block rate, and `snapshot-p2p-stress-loss` allows a 20 % rate fall and a 50 % round p95 rise (its loss reaches a joiner only after the joins; 10 % failed on noise, a 30 % slowdown still fails) |
| #190 | ci: the snapshot workflow's monitor check sends its own User-Agent; the monitor answers 403 to urllib's default one, which failed the snapshot runs |
| #189 | csnode: bound automatic chain reorganisations. The node stops unwinding its own confirmed blocks once it would roll back more than `[params] max_auto_rollback` (default 100) below the head it had when the rollback began, on every automatic removal path; the reference is kept in `reorg-episode.json`, so a restart does not reset it. A competing block triggers a rollback only if it is vouched for locally: confirmations by a majority of the node's own last confidants, or, for a bootstrap block, its own signatures plus confidants of a round table the node accepted. When it refuses, the node keeps its chain and reports **FORK HELD** until the operator decides: a marker on every round line, a detail line once a minute, `fork-held.json` next to the database and an unhealthy Docker healthcheck. The operator either keeps this chain (a `dismiss-fork` file, picked up by the running node: that branch stays refused and is not reported again) or follows the other one (`node --resolve-fork` cuts the chain at the recorded fork point if the block there is still the recorded one; `--set-bc-top <sequence>` by hand; Docker commands `resolve-fork`, `set-bc-top`, `dismiss-fork`). A block not vouched for is refused at once but reported only if the head then stays put (no flapping); unreadable guard files fail safe; the files go when the database is replaced. `allow_deep_rollback` / `CS_ALLOW_DEEP_ROLLBACK` stays as the last resort and turns itself off after one completed episode. The start-up integrity repair is not bounded. Local only; block content is unchanged (see `docs/differences.md`, "Consensus fixes", and "If your node reports FORK HELD" in `docs/quick-start.md`). Also csdb: the storage read cache forgets a block removed from the top of the chain, so a block saved at the same sequence afterwards is the one read back (before, a node that unwound stored blocks could keep reading the removed block and stop a few blocks above the fork point) |
| #187 | docs: `AGENTS.md` and `CLAUDE.md` for coding agents: build, tests, CI, conventions and the mainnet constraints (documentation only) |
| #186 | ci: the comments of `ci/testnet/contracts.py` say why contract-to-contract calls fail: executor 1518 fails every `invokeExternalContract`; the node does not refuse `@UsingContract` methods (comments only) |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 19 |

## community.18.2 — 2026-11-10

Release 18.2 is a point release of 18: the protocol and the announced minor version (18) are unchanged. It applies one known state correction on mainnet: the balance of wallet `7hWM6wvs` lacks one contract-state fee, which made community nodes the stage-3 minority in every round where that wallet is a confidant. It also carries the CI and documentation changes merged since 18.1.

| PR | Change |
|---|---|
| release | community.18.2, a point release of 18: `MINOR_NODE_VERSION` stays 18, the package and the tag carry 4.2.532-community.18.2 |
| #184 | state correction: `csnode/statecorrection`, a table of known state differences (one entry: `7hWM6wvs`, +0.008740234375 CS, mainnet only, from block 176,760,929, with optional counterpart adjustments); applied at a block where the wallet is a trusted confidant, only if the stored reward split differs from the one this node's stakes give and is reproduced exactly with the delta, so a correct state is never changed and a correction is never applied twice |
| #183 | ci: the macOS job of `mainnet-join.yml` runs on macos-15 |
| #181 | docs: the design documents of snapshot serving over p2p and of backward sync (`docs/specs`), each with a note on what was implemented and where the code differs |
| #182 | ci: `mainnet-join.yml`, the Linux, Windows and macOS packages each start on mainnet with an empty database, fetch their snapshot over p2p from a named source and must log the same state digests (run with a `mainnet-join-*` tag or manually) |
| #180 | tests: the `PollUntil` deadline test tolerates a slow runner (test only) |

## community.18.1 — 2026-11-09

Release 18.1 is a point release of 18: the protocol and the version a node announces to its peers are unchanged (the announced minor version stays 18, which cannot express 18.1). It fixes one consensus problem. A node no longer signs a second, different stage-1 message in the same round when a fuller round package replaces the first one. That double signing made the confidants build different blocks, so the node was left in the stage-3 minority and gray-listed. A replacement on the writer side and inside a bootstrap round still signs twice; that is a follow-up.

The Windows and macOS packages of community.18 were not published (no macOS runner was available), so 18.1 is the first release of the 18 line for those systems.

| PR | Change |
|---|---|
| release | community.18.1, a point release of 18: `MINOR_NODE_VERSION` stays 18, the package and the tag carry 4.2.532-community.18.1 |
| #178 | solver: when a confidant enters stage 1 again in the same round after a fuller round package replaced the first one, it sends the stage 1 it already signed again instead of signing a second one with a new timestamp; it signs a new one when the characteristic hash changed, the stored timestamp is not after the last block's, is more than 30 s old or cannot be read; a writer-side replacement and a replacement inside a bootstrap round still sign a second stage 1, as before; new info lines `stage1 resent unchanged` and `stage1 signed again ... reason`, and the package replacement is logged at info level (`docs/consensus-diagnostics.md`, section 5) |

## community.18 — 2026-11-09

Release 18 makes a first start easier and gives a full node a better default. It adds a short quick-start guide (Docker and native Linux, Windows and macOS). A new full node now uses rocksdb, in the guided set-up and in Docker; pruned nodes stay on lmdb and existing installs keep their database. Docker takes its CPU and memory limits from `CREDITS_CPUS` and `CREDITS_MEMORY`. The guide explains how to use an existing node key, and `--decryptkey` (in Docker, `decrypt-key`) turns a password-protected key file into a plain one. The log gains more stage-3 diagnostics (`stage3 timestamp`, `stage3 network block`), written only when a check fails.

| PR | Change |
|---|---|
| #172 | docs: `docs/quick-start.md`, a short quick-start guide (Docker and native Linux, Windows and macOS; pruned on lmdb or full on rocksdb from the snapshot, snapshot serving on; requirements, ports, first checks, the wallet, upgrading with the database kept, common problems), linked from the top of the README |
| #173 | packaging: a new full node defaults to rocksdb (it starts from a snapshot) in Docker and in the guided set-up (setup.sh, setup.ps1); pruned stays on lmdb; existing installs keep their backend (the database in `db/`, the `db_backend` of `config.ini`, berkeleydb for a full `[storage]` without one; the entrypoint also detects the database of a data folder whose `config.ini` was removed); `docker-compose.yml` takes its limits from `CREDITS_CPUS` (1.5) and `CREDITS_MEMORY` (4g) in `.env` (a full node: 4 and 8g); texts aligned: a full node on rocksdb about 250 to 300 GB, backfill about 2 to 3 days, glibc 2.38 for `linux-x64` (2.31 for `-glibc2.31`) in the README, the image `ghcr.io/creditscommunity/credits-node`, the `config.pruned.ini` comment on the snapshot start; quick-start, storage.md and the Docker README updated; ci: setup-test and the Docker entrypoint test check the rocksdb default and that a full berkeleydb install is kept |
| #174 | docs: quick-start: using an existing node key, plain or encrypted, in Docker or native (a section with copy-paste steps; an encrypted key converted once to plain with the node's own `--dumpkeys`, for Docker and systemd) |
| #175 | node: `--decryptkey` turns a key file encrypted with a password by the node into the plain key after asking the old password (the encrypted file kept as `NodePrivate.txt.encrypted-<date>`, the public key checked, no configuration, network or database); Docker: `docker compose run --rm node decrypt-key`, and a normal start with an encrypted key stops with that hint instead of waiting for a password; quick-start section 10 uses it instead of the `--dumpkeys` procedure of #174 |
| #176 | solver: stage-3 diagnostics (logging only, failure path): a `stage3 timestamp` line with the last block timestamp, every stage-1 timestamp and its fate (in, outlier, masked, not after last, empty, invalid), N, mean, dispersion and the chosen value; `stage3 inputs` also shows the confirmation mask bits, a hash of the round-confirmation signatures, the real-trusted mask, version, round cost and bootstrap flag; a `stage3 network block` line prints the block the network stored for a sequence whose stage 3 failed here, with the fields that differ; docs/consensus-diagnostics.md sections 1a and 1b |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 18 |

## community.17 — 2026-11-05

| PR | Change |
|---|---|
| #157 | client: at start the console and the log show a banner, the CREDITS logo with "community" under it, the release from `VERSION`, the protocol, the build commit, the storage, snapshot serving and the backfill; `[params] banner=off` keeps the text lines only (the start used to log nothing about the version) |
| #158 | clean-up: obsolete folders removed, none built or used: `js-client/` (2018 JavaScript test page), `example/` (a config for the signal server that no longer exists), `CMakeSettings.msvs2019-vcpkg.json`, `cmake/Modules/FindGMock.cmake`, `dbsql/` (the optional PostgreSQL round log, with the `DBSQL` option and the `[dbsql]` config section), `solver/tests/`, `csdb/unittests/`, `csdb/benchmark/`, `benchmark/`; the Linux package ships a systemd unit (`credits-node.service`, from `packaging/systemd/`) |
| #159 | samples: example API clients in Python, Go, Java, Rust, C# and JavaScript (`samples/clients/`): status, balance, last blocks, a wallet's transactions and a signed CS transfer, the Thrift code generated at build time from the IDL (compiler 0.19.0), checked offline by the workflow `samples.yml` (signature bytes, and transfers to a fake node that verifies them); the 2020 C++ sample `samples/api-client` and `SKIP_SAMPLES` are removed |
| #160 | packaging: the Docker health check read the last written block from the older of the two newest log files after a log rotation, so a node at the head was reported unhealthy; it now reads the newest file last |
| #161 | samples: smart-contract examples (`samples/contracts/`: Counter, the test token CTT, the payable TipJar, a Faucet that reads its own balance, with a README on writing, deploying and calling contracts, getters, fees and payable) and the commands `deploy`, `call`, `get` and `methods` in every sample client (arguments in the declared types), checked offline against the fake node (`samples.yml`); ci: `testnet.yml` input `sample_contracts` deploys and calls the examples with the Python and Java clients on the private network and checks the token API (`ci/testnet/sample_contracts.sh`) |
| #162 | api: `GetNodeInfo` of the diagnostic API returns `networkUuid` (the chain identifier from block 1, the same on every node of a network: mainnet `11024959585341937636`, sent as the i64 `-7421784488367613980`) and `communityVersion` (the first line of `VERSION`), two optional fields, so that a wallet can tell mainnet from a test network; the Thrift definitions now come from the fork CreditsCommunity/thrift-interface-definitions (branch `community/network-id`; local clones need `git submodule sync` once); ci: the testnet runs check both fields on every node through the diag port (`ci/testnet/diag_info.py`), and the official node under comparison builds with its own IDL commit |
| #163 | ci: the testnet script stops at the start when a pruned node is in the run and `TARGET_SEQ` is below 2100: a pruned node prunes first at the checkpoint of block 2000, so a lower target only failed after the whole run with "never pruned its storage" |
| #164 | api: `ContractAllMethodsGet` now returns the annotations the executor reports for each method and argument (`@Getter`, `@UsingContract`, `@ContractAddress`, `@ContractMethod`, in the IDL fields `MethodDescription.annotations` and `MethodArgument.annotations` that were always left empty), so a client can tell a getter; ci: `contracts.py` checks the `@Getter` methods of `samples/contracts/Counter.java` |
| #165 | api: a CS payment to a payable contract was recorded as a contract deployed by the payer, and `SmartContractsListGet` / `SmartContractAddressesListGet` failed on every page holding one ("No more data to read"); only a transaction carrying an invocation now counts as a deploy in that list (API only, `SmartContracts::is_deploy` and consensus unchanged); ci: `contracts.py` pays `samples/contracts/TipJar.java` and checks the lists and the payments in `TransactionsGet` |
| #166 | packaging: every package (Linux x64 and glibc 2.31, Windows, macOS) ships `credits-wallet`, the community terminal wallet of [CreditsCommunity/wallet](https://github.com/CreditsCommunity/wallet) named in `packaging/wallet-tag`, downloaded over HTTPS from its public release and accepted only with the SHA-256 pinned in `packaging/wallet-sha256` (`packaging/fetch-wallet.sh`; the two files are checked against each other and bumped together; the release notes list the hashes), with its user guide (`wallet-guide.md`, `wallet-guide.it.md`); the Docker image has it on the `PATH` with its data in `/data/wallet` and the node's key (`CREDITS_WALLET_NODE_KEY=/data/keys/NodePrivate.txt`) as its account `node`, and `CREDITS_TOKENS_CACHE=on` turns the token cache on; the set-up makes the node's own key the wallet's account `node` by default (`node_key = "NodePrivate.txt"` in `wallet.toml` when that is the answer, `"off"` otherwise, a value set by hand kept; the full path in the wallet's own `config.toml`: used in place, never copied or encrypted, the key made 0600 (owner and SYSTEM on Windows), with the warning that it is in clear on the server and savings belong in a separate account), and when the node has no key yet makes it now from a 24-word phrase with `credits-wallet account node-key new` (in the node's format, for its first start); a separate account (new or imported) is the other choice; an answer `no` is no longer taken for `node`, and when the folder has no key `node` must be typed in full; never writes as root in a folder another user owns (it runs again as that user; this also covers `config.ini` and its backups, which root wrote there before) nor through a symlinked `wallet.toml`, makes the account as the user who called sudo (none as plain root), asks whether to keep the token cache (`[api] tokens_cache`), and writes `wallet.toml`, the wallet profile of the node (API port, mainnet, diag port; it never turns the diag port on); a published release refuses a pre-release wallet; ci: the set-up test runs the wallet against the synced node (the node's key as the account, refused while the node runs) and, on a pseudo-terminal, uses the node's key, creates an account, and makes the key of a folder without one, which the node then starts with; `setup.ps1` is parsed on every runner |
| #167 | solver: stage-3 diagnostics at info level, logging only: what this node signed (`stage3 inputs`: sequence, previous hash, timestamp, reward, hashes of the transactions and fees, the three signed hashes), why a peer's stage 3 failed (another block/round hash or a key/message mismatch), the agree/disagree split among the confidants, the keys a round package gray-lists (`OWN KEY` when ours is one), the counts on "not enough active confidants", and the block on "signatures of the block are insufficient" (now a warning); see [consensus-diagnostics.md](consensus-diagnostics.md) |
| #168 | solver: the `stage3 inputs` line of #167 is logged at info level only when a stage-3 check fails (once per iteration, before the first `stage3 check failed`), at debug level every round, so a healthy node logs none of the stage-3 diagnostics |
| #169 | config: the node writes `NodePrivate.txt` (generated, encrypted or re-encrypted) and the `--dumpkeys` JSON with mode 0600 on POSIX (`open` with 0600 and `fchmod`, which also narrows an existing wider file) instead of `std::ofstream`, which left them 0644 (readable by every user) under the usual umask; `NodePublic.txt` and Windows unchanged |
| #170 | config: safer handling of the encrypted key file (atomic re-encryption, no empty file on failure, clear errors); the file format is unchanged and stays compatible with the official node. Re-encryption (`--encryptkey`, the change of password at start, a new key at first start) writes `NodePrivate.txt.tmp`, flushes it and renames it over the key file (MoveFileEx on Windows), so a crash or a full disk leaves the previous file and the log reports the failure instead of success; a failed encryption never writes an empty key file; a key file of an unexpected length stops the node with "Bad private key file in ... (N bytes)" instead of asking for a password; a failed key derivation is an error instead of a crash; a file used as password is wiped from memory after use |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 17; ships credits-wallet 0.1.0 and contract executor community-3 (build 1558) |

The terminal wallet `credits-wallet` is in every package and in the Docker image, pinned by hash
(#166); the set-up offers it, with the node's own key as the account and the choice of the token
cache. The diagnostic API tells the network identity (#162). Stage-3 diagnostics help to find why
a node disagrees with its peers (#167, #168). Contract API fixes (#164, #165) and the executor
community-3, which reports compile errors. The node key file is written with mode 0600 (#169), and
the encrypted key file is handled more safely, with the format unchanged (#170). Also the start-up
banner (#157), the clean-up of obsolete folders (#158), the sample clients and contracts (#159,
#161) and the Docker health check (#160).

## community.16 — 2026-11-03

| PR | Change |
|---|---|
| #151 | csnode: every backfill progress line (each 100,000 blocks) is followed by the average cost of a block per phase (verify, store, confirmations), the transactions per block and the share of the processor thread the backfill took |
| #152 | csnode: the backfill checks the signatures of the fetched blocks, and the round confirmations of the stored ones, on verifier threads (`backfill_verify_threads`, default min(4, cores − 1), `0` = as before); the thread that runs consensus only links and stores the blocks, about 0.5 ms a block instead of 2.5 ms on mainnet |
| #153 | docs: the README links the guided set-up (`packaging/setup/`, `csnode/setup.sh` / `setup.bat` in every package) |
| #154 | packaging: the guided set-up knows the backfill: a full node on lmdb or rocksdb starts from a snapshot by default and is asked whether to fetch the older blocks in the background (`backfill=on/off`, kept when not asked, `backfill_*` keys set by hand kept); a pruned folder can switch to full and fetches the blocks it removed (the set-up used to say a full node from a snapshot holds only the snapshot's blocks and defaulted full nodes to a sync from block 0) |
| #155 | the project moved to the GitHub organisation [CreditsCommunity](https://github.com/CreditsCommunity) (node, p2p, contract-executor, thrift-api-client; the old EnzinoBB addresses redirect): the default snapshot address, the p2p submodule, the workflows, the set-up's executor download, the packages' README and the Docker files use the new addresses; the Docker image is `ghcr.io/creditscommunity/credits-node`, and the release also pushes `ghcr.io/enzinobb/credits-node` for the nodes that still pull it |
| #156 | docs: the README's broken links (news page, the Boost download from Bintray, the social icons) and outdated information (build steps with Boost 1.70 and GCC 8 cloning the official repository, Windows-only system requirements with 600 GB to 3 TB of disk) are replaced: how to run a node from the packages, indicative requirements for pruned and full nodes on Linux, Windows and macOS, the Linux build CI runs, how to contribute |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 16; the first release from the CreditsCommunity organisation |

Backfill (#151, #152). The signatures of the fetched blocks are checked on verifier threads: on the
mainnet test node the backfill went from about 380 to about 980 blocks/s while the share of the
processor thread it takes fell from 98 % to about 40 %. The guided set-up asks about it (#154).

## community.15 — 2026-11-01

| PR | Change |
|---|---|
| #119 | ci: the release checks the Windows and macOS packages on mainnet before publishing them (a node of each system restores the published snapshot, syncs to the head, logs the same state digests as Linux and stops cleanly), and the same check runs weekly on the latest published release |
| #120 | ci: a private network of 7 nodes (with the restart of one at block 300) runs on macOS and on Windows every night and on demand (`testnet-platforms.yml`): the nodes reach the same state digests as on Linux and a stopped node quick-starts again; Linux-only scenarios (network faults, slow nodes, full disks) stay on Linux |
| #121 | p2p: the node runs its fork of the p2p library ([EnzinoBB/p2p](https://github.com/EnzinoBB/p2p), from the official commit `8fb3c516`): a registration announcing more than 64 bytes or a later packet header announcing more than 256 MiB closes the connection before any allocation (one error line a minute per address and limit), and packet data is read in 1 MiB chunks so memory follows the bytes received; peers' host data (version, snapshot capability) is refreshed from their answers to our pings, so a node restarted with `serve=on` is found without leaving the routing tables first; a received datagram is passed with its own length; `~Host` stops the routing table (threads joined, UDP socket closed, routing-table notifications waited for) after its io thread and clears the `Network` reference, which `~Transport` no longer does. ci: robustness `net-huge-frame`; `snapshot-p2p-wait` back in the suite; mixed runs build the official node with its own p2p commit |
| #122 | csdb: backward sync, step 1: `Storage::pool_save_backfill` stores a block directly below a stored one on every backend (BerkeleyDB, LMDB, RocksDB), without touching the head; not called yet, no change for a running node |
| #123 | csnode: backward sync, step 2: `BlockChain::storeBackfilledBlock` stores a verified block below the first one (index, block hashes, non-empty block map, storage) without applying it to the caches, and the transaction index links it under each wallet's lowest indexed block, so that histories grow downwards while the node runs; start-up repairs after a crash, only on a node that backfilled; not called yet, no change for a running node |
| #124 | lmdbxx: two races in the cache databases (transaction index, block hashes) between the processor thread and API threads: integer keys and values are converted to text in a buffer of each call instead of one shared buffer (a lookup could name another block, a write store another number; Linux and Windows), and the map grows only while no transaction is open (a reader could be left on the old mapping and crash) |
| #125 | csnode: backward sync, step 3: a full node whose storage starts above block 0 (from a snapshot, or switched from pruned to full) fetches the older blocks from its neighbours with BlockRequest while it is synced, checks each against the hash chain and its signatures, and stores them downwards without applying them; usable by the API at once. **By default a full node started from a snapshot fetches the whole history to disk** (mainnet: about two days at 1000 blocks/s, about 400 GB with lmdb/berkeleydb, 130 GB with rocksdb); `[storage] backfill=off` avoids it. Up to 8 × `backfill_batch` blocks wait in memory; at most `backfill_store_per_turn` (50) blocks are stored per turn of the consensus thread; paced per peer under special order 35; once block 1 is stored the node enforces the chain identifier (uuid) on its neighbours; a pruned node fetches only down to the bottom of its pruned window. Keys `backfill`, `backfill_batch`, `backfill_rate`, `backfill_store_per_turn` (docs/storage.md) |
| #126 | api: after a quick start at the last stored block, contract calls through the API returned "Transaction in progress" and never their result; the node now marks its stored blocks as read when it runs |
| #127 | ci: token tests: `ci/contracts/executor_harness.py` compares contract executors on token contracts without a node, and `TOKENS=1` runs `ci/testnet/tokens.py` (v1 and v0 tokens, balances and states on every node, the token API; `TOKENS_VIA` through another node) on the private network |
| #128 | api: the token cache (`[api] tokens_cache=true`, any build) follows v1/v2 tokens (BigDecimal amounts, standards 3 and 4) and only successful calls. It reads balances from the contract for the wallets a call involves, refreshes them in the background at start, and is rebuilt from the chain when the checkpoint holds none. `approve()` without arguments no longer reads out of bounds. `TokensListGet` filters before paging, and the token lists sort without exceptions or invalid orderings. `TokenTransfersListGet` reports the signer as the sender. See [tokens.md](tokens.md) |
| #129 | ci: backward sync scenarios: a full node joining from a pruned snapshot fetches blocks 0..699 and must hold every block and the wallet histories of n1 (also midway: the newest part of them), across SIGKILLs (one right after a flush, one with a block stored but not indexed), a power cut of the whole network, two peers serving altered blocks, special order 35, and official nodes serving the history (`backfill-*` rows of `robustness.yml`); test-build hooks `testnet-tamper-replies`, `testnet-backfill-crash-unindexed` |
| #130 | packaging: in Docker a full node on lmdb or rocksdb starts from the snapshot (download, then p2p) and fetches the older blocks in the background; a full berkeleydb node still syncs from block 0; switching from pruned to full is allowed; `CREDITS_BACKFILL=off`; docs: "A full node from a snapshot" without Docker (docs/storage.md), Docker README, package README, release notes |
| #131 | packaging: a guided set-up in every package (`setup.sh`, `setup.bat`): pruned or full, database, how the first start gets the chain, snapshot sharing, and the contract executor (community or official: it shows the build in the folder, can download either, checked, and sets `executor_commit_min/max` so that the node starts it; an upgrade by copying only the node binary keeps the old executor) |
| #132 | api: `TransactionFlow` refuses a contract call that no method of the contract matches (unknown method, wrong argument count, or a Variant that cannot match the declared type, such as a token amount as `v_string` for a `BigDecimal`), which would fail on every node with its fee paid; ci: `testnet.yml` inputs `tokens`/`tokens_via`, the executor harness compares only the answers |
| #133 | ci: backward sync on BerkeleyDB: a pruned BerkeleyDB node switched to full fetches the blocks it pruned into its deleted Recno records (`backfill-berkeleydb`, `STORAGE_SWITCH_NODE`); unit test on `DatabaseBerkeleyDB` |
| #134 | api: token API leftovers: a failed transfer no longer takes a place in the pages of `TokenTransfersGet`/`TokenWalletTransfersGet`; `TokenTransferGet` answers only for a transfer of that token (it listed any transaction and added entries to the operations map); token counters above 2^31 report the largest i32 instead of wrapping; the token cache is saved, loaded and hashed under its lock (the background refresh could change it during a checkpoint) |
| #135 | samples: a token template (`samples/contracts/Token.java`: checked amounts and decimals, balances at the token's scale, ERC-20 `approve()`, sale through `payable()`), run by the executor harness, and a Python client that calls a contract with the argument types it declares (`samples/python/token_client.py`) |
| #136 | csnode: forward sync reads the responders' SyncroMsg before it has applied special order 35 itself, and does not ask a responder with an anti-duplicate log for a range that responder would refuse as a duplicate; it asks another neighbour instead (a node syncing from block 0 among mostly pruned peers could otherwise wait for ever for its first blocks) |
| #137 | packaging: the packages ship the contract executor community-2 (build 1555) instead of community-1 (1543): tokens of the v2 standard are reported to the API as tokens, contract code that runs outside a method's time limit is stopped, and a method is stopped once its node has closed the connection; every contract result as with the official build 1518; `make-package.sh` sets `executor_commit_max` to the build |
| #138 | ci: macOS jobs run on `macos-15` (GitHub retires the macOS 14 images on 2026-11-02 and fails them during brownouts until then), with binaries built for macOS 14 and later, and time out after their measured duration plus a margin (build 60, platform sync 40, private network 60 minutes instead of 240, 90, 150) |
| #139 | ci: the backfill crash steps (kill, power cut...) wait until the node stored a block since its last start, so that every restart resumes lower; in `fund.py` a transfer rejected by consensus right after an earlier transfer of the same sender ended with an unknown outcome (a partition longer than the 60 s wait) counts with the pending answers, not as a fault (net-partition) |
| #140 | csnode: a backfill turn also ends after 50 ms (`backfill_turn_budget_ms`) (on mainnet a turn of 50 blocks took up to 1.7 s, longer than a round, on a node that may be a confidant); a turn over 200 ms is logged with its blocks, transactions and the time spent verifying, storing and checking confirmations, and the progress line counts them; the storage flush every 10,000 blocks is timed in its log line; fix: a rejected block's peer key was read after its buffer entry was freed |
| #141 | ci: the pruned snapshot is published when the public monitor does not answer (it answered HTTP 500 from 2026-10-30): the balance comparison is skipped with a warning and the release notes list each snapshot published without it; a mismatch still blocks publication |
| #142 | node: a `NodeStopRequest` from the network no longer stops the node (its signature was not checked since upstream `af4de3f8`, so it was not authenticated); it is counted and logged; a node too old for the network still stops by the special order of the version change |
| #143 | node: a `Utility` message (ban or unban a node key) is obeyed only with the blockchain key's signature, an exact length and a round at most 100 rounds old (its signature was not checked since upstream `af4de3f8`, so it was not authenticated) |
| #144 | csnode: stream reads bounded by the data: `IDataStream` checks a length without overflow, a vector reserves no more than the bytes left and stops at the first missing element, a smart stage-one message whose fee count exceeds its size or that lacks its hash is refused, the API checks a string field's length before reading it |
| #145 | csnode: backward sync asks for no more blocks than its buffer holds (a request could overrun it by one batch); blocks a reply brings when the buffer is full are asked for again at once and no longer count against the peer that sent them (with slow stores, on mainnet after a restart, peers that had answered were left out for an hour and the backfill fell to ~30 blocks/s) |
| #146 | csnode: the backfill turn budget depends on the node's role: 50 ms while it is a confidant (`backfill_turn_budget_ms`), 90 ms otherwise (`backfill_idle_turn_budget_ms`); on mainnet a node outside the trusted set backfills at about 450 blocks/s instead of about 250 |
| #147 | csnode: while the node is a confidant, the backfill storage flush (median 358 ms, up to 2.4 s on mainnet, on the processor thread) waits until the node is out of the trusted set, 10 minutes at most; blocks not flushed are fetched again after a crash |
| #148 | csnode: the periodic backfill flush runs on a thread of its own instead of the processor thread (on mainnet it took up to 5.6 s, with the storing of blocks waiting); one at a time, the final flush waits for the one under way, and the node stops the thread before its storage closes |
| #150 | p2p: the submodule points again at the community fork `09252ec` (`community/p9`): the merge of #137 had recorded the official `8fb3c516` by mistake, without the limits of #121 (robustness `net-huge-frame` caught it before the release) |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 15; the packages ship the contract executor community-2 (build 1555) |

Backward sync (#122–#125, #129, #130, #133, #136, #139, #140, #145–#148). A full node on LMDB or
RocksDB starts from the snapshot and fetches the whole history in the background; on mainnet about
400 blocks/s while the node is not a confidant, about five days for the 186 million blocks.
Security (#142–#144): see the rows above; they were reported privately to the Credits team first.

## community.14 — 2026-10-27

| PR | Change |
|---|---|
| #113 | packaging: one package per build for full and pruned storage (`config.ini` full, `config.pruned.ini` pruned on LMDB), half the release size; the workflows that take the latest package accept both layouts |
| #114 | the node builds and passes its tests on Windows (MSVC, x64) and macOS (Apple Silicon): POSIX-only code behind `lib/system/platform.hpp`, the database lock now also on Windows, a new `build-platforms.yml` workflow; the release workflow also makes a Windows `.zip` and a macOS package (with Eclipse Temurin 11), kept as artifacts until a mainnet state-digest check on each system |
| #115 | Windows and macOS nodes load the checkpoints and snapshots of Linux and sync mainnet with the same state digests: the binary checkpoint header records `long` as 8 bytes on every system (`cs::ArchiveOutput`, read back by `cs::ArchiveInput`), checkpoint text files are read and written in binary mode, macOS Boost is built as C++17; `Transport` releases the routing table with the p2p host, fixing a use-after-free at exit (a crash on macOS); a platform consensus check in CI |
| #116 | snapshot: `node --survey-snapshots [seconds]` asks the neighbours for the snapshots they serve without opening the chain and prints what they declared; the weekly known-hosts job turns it into `snapshots.md` and `snapshot_sources.txt` (shipped in the packages when present) |
| #117 | client: `--download-snapshot`, `--import-snapshot` and `--export-snapshot` start the logger with the configured levels; they printed every debug and trace record of the import to the console (about 684,000 lines for one `--download-snapshot`, the Docker first start included) |
| — | release: the version announced to peers (`MINOR_NODE_VERSION`) is 14; the packages and the Docker image carry a `VERSION` file with the release's version, which the node puts in the snapshots it builds |

Windows and macOS (#113–#115). The release has a package for Windows (x64, a `.zip`) and for macOS
(Apple Silicon) next to the Linux ones, each with its own JDK (Eclipse Temurin 11); the Linux
package is one for full and pruned storage now (`config.ini`, `config.pruned.ini`), half the size
of the two it replaces. A Windows or macOS node loads the checkpoints and snapshots a Linux node
wrote and the other way round, and syncs mainnet with the same state digests: three nodes, one on
each system, restored the published snapshot and logged identical digests for 91 blocks, at 26,000
to 51,000 blocks per minute from the snapshot to the head. On Linux the checkpoint and snapshot
files are byte for byte what they were. A use-after-free at exit (the routing table outliving the
p2p host) is fixed; it crashed the macOS node at every stop and was undefined behaviour on the
other systems.

Snapshots (#116, #117). `node --survey-snapshots` shows which neighbours serve which snapshot,
and a weekly job publishes it with a list of serving nodes. `--download-snapshot` and the other
snapshot commands no longer print every debug record of the import to the console.

## community.13 — 2026-10-26

| PR | Change |
|---|---|
| #99 | config: the `[snapshot]` section takes the keys of p2p snapshot sharing (`serve`, `serve_rate_kbps`, `serve_max_peers`, `snapshot_blocks` from 1, `fetch`, `fetch_wait`, `fetch_fallback`, `min_sources` 2, `sources` as node keys, `sources_file`, `fetch_rate_kbps`); the HTTP service keys are gone and an unknown key is logged and ignored; nothing reads them yet |
| #100 | net: four p2p messages for snapshot manifests and pieces (types 40-43) with bounded decoders; this build answers requests as not serving and sends none |
| #101 | net: `host_data` announces snapshot serving (bit 24, `[snapshot] serve=on` at start) and the community version (bits 32-47, `MINOR_NODE_VERSION`, now 13); `known_peers.json` at a clean stop lists the known peers with what they announce |
| #102 | snapshot: a node with `[snapshot] serve=on` builds the snapshot of each periodic checkpoint and serves it to its p2p neighbours, within `serve_rate_kbps` (KB/s), `serve_max_peers` and per-peer limits, at half budget while trusted; snapshots use 512 KiB chunks and no contracts file |
| #103 | ci: the official 4.2.532 node takes part in the test networks (`node_alt_ref=official`, `scale.yml` `official=1` or tag suffix `-o`, and the second nightly `testnet.yml` run), built with only the two hooks a test network needs (`ci/official/testnet-hooks.patch`); official nodes are checked by block hash, and scenarios needing a feature only this fork has are refused or skipped. First runs: mixed consensus works (13 nodes, official and community confidants); an official node that syncs a balance-reading contract ends on another state, and one killed while saving a checkpoint does not restart |
| #104 | snapshot: the p2p fetcher (not started yet): finds the neighbours that serve snapshots, agrees on one (a configured `sources=` key first, then the most independent sources by /24 or /48, the highest block only as a tie-break), downloads its pieces from several sources with every piece and file checked against the signed manifest, an adaptive piece timeout for slow links, limits per network prefix against made-up keys, and the fallback to syncing from block 0 after `fetch_wait` (or a bounded total time) |
| #105 | snapshot: a node that starts on an empty LMDB or RocksDB database with `[snapshot] fetch=auto` fetches a snapshot from its p2p neighbours before opening the chain (bootstrap mode: only the snapshot replies are processed), imports it and quick-starts from it, or syncs from block 0 after `fetch_wait`; the restored state is checked against `snapshot.json` at start (`snapshot.verified`, or `snapshot.mismatch` and exit code 4); an interrupted import is cleaned up at the next start; `snapshot.sources.json` lists the sources; CI networks set `fetch=off`, and two robustness rows join over p2p |
| #106 | ci, docs: p2p snapshot failure and attack scenarios (a source that starts serving late, sources trusted by key or listed in a file, the joiner killed during its fetch and its import, a forged state digest and corrupt pieces from test-build hooks, a join while contracts run); docs/snapshots.md for operators |
| #107 | client: `--download-snapshot [url]` downloads a published format-2 snapshot with `curl` (no shell, http(s) only, resumable), checks every file against the signed manifest and restores it; scenarios `snapshot-download` and `snapshot-download-corrupt` |
| #108 | ci(snapshot): the 12-hour snapshot workflow also publishes format 2 (the node's `--export-snapshot` of its latest periodic checkpoint: `snapshot.json` and its files as `s<seq>-<name>`, the 3 newest sequences), checked file by file before upload; format 1 stays for one release; `publish=false` for a test run |
| #109 | docker: `CREDITS_SNAPSHOT=github|p2p|off` (default github; the old `auto` still works): a pruned node's first start runs `node --download-snapshot` explicitly, then starts whatever the result (the node then tries its neighbours, then block 0); `[snapshot] serve=on` by default (`CREDITS_SERVE_SNAPSHOT`), `CREDITS_SNAPSHOT_MIN_SOURCES`; the restore script and the digest wait of the entrypoint are gone (the node verifies the snapshot itself); an old `latest.json` address points to the format-2 `snapshot.json` next to it |
| #110 | ci: stress scenarios for the confidants that serve snapshots (four nodes joining at once, a kill during the fetch and the import, a 2 Mbit/s link or 5 % loss on a serving confidant and a joiner, contracts running): the block rate and the round times while serving are compared with the same window before the joins (`STRESS_WINDOW`, at most 10 % / 20 % worse); `JOIN_EXTRA`, `NET_FAULT=rate` |

Snapshots shared between nodes (#99–#110): a community node with `serve=on` builds a snapshot of
each periodic checkpoint and serves it to its p2p neighbours; a new node with an empty LMDB or
RocksDB database fetches one from several independent neighbours that agree on it, checks every
piece against the signed manifest, imports it and joins, and falls back to syncing from block 0
without agreement (`fetch_wait`, 10 minutes). `--download-snapshot` restores the snapshot published
on GitHub, now also in format 2 (#107, #108); the Docker image calls it on a pruned node's first
start and serves snapshots by default (#109). Serving does not slow the consensus down measurably:
the stress runs (#110) kept the block rate within 3–9 % and the round time within 3 % with four
nodes joining at once, a killed join, packet loss and a slow confidant. New p2p messages are
ignored by official nodes; the CI now runs official 4.2.532 nodes in its test networks (#103).
Until community nodes serving snapshots exist on mainnet, a new LMDB or RocksDB node started with
the default `fetch=auto` waits `fetch_wait` before syncing from block 0; the packaged and Docker
first starts download the GitHub snapshot instead.

## community.12 — 2026-10-24

| PR | Change |
|---|---|
| #87 | csnode: every checkpoint saves the digest of the state it holds (wallets, their count, consensus settings) as `state_digest.bin` and logs it; a quick start recomputes it and moves aside a checkpoint whose caches do not match |
| #88 | client: `[snapshot]` section of `config.ini` for snapshots served by community nodes (no behaviour yet) |
| #90 | csnode: `BlockVerifier` for blocks that come from outside the consensus (hash, signatures against the block's confidants, round confirmations), for the snapshot import and backward sync |
| #89 | csnode, client: snapshot format 2 built by the node from its own checkpoint and blocks on any backend (lz4, per-chunk SHA-256, manifest signed with the node key); `--export-snapshot <dir>` |
| #92 | csnode, client: snapshot importer and `--import-snapshot`: a format-2 snapshot is checked file by file and block by block (signatures, round confirmations, hash chain to the declared head, checkpoint digest) and written into a new LMDB or RocksDB database; the CI snapshot test uses export and import; digest_offline waits for the node to stop |
| #93 | ci(testnet): a Dice contract that reads its own balance, played by two players (also twice in one block); scenario `contracts-dice-join`, where a node syncing through the plays must end with the live nodes' balances and contract state |
| #94 | solver: an emitted transaction's fee is charged to the contract's latest successful execution in its block, as the live nodes charge it; a syncing node whose re-execution of a contract failed charged it to an earlier caller. Consensus-relevant: balances of such callers change by a fee compared with an official node that syncs the same blocks |
| #95 | solver: each contract records the call and hash of the state the chain declares; once live, a node asks the confidants for the states it holds stale (paced, with backoff) and takes only the declared one; a state whose block is not stored is no longer taken unverified |
| #96 | solver, client: `[params] sync_contract_execution` (default true): false skips the re-execution of contract calls while syncing, every state is fetched from the confidants; set explicitly in the packaged `config.ini` |

Contract states while syncing (#93–#96): a syncing node no longer disagrees with the network on the
balances of callers of contracts whose re-execution is not reproducible (such as dice games), and
gets the states of such contracts from the confidants, verified against the hash the chain declares.
#94 is consensus-relevant: it charges contract payouts as the nodes that executed the contract do.
Snapshots (#87–#92): checkpoints carry the digest of their state, and the node builds and restores
signed snapshots itself (`--export-snapshot`, `--import-snapshot`) on any backend; serving them
between nodes comes next.

## community.11 — 2026-10-24

| PR | Change |
|---|---|
| #82 | csnode: a node still syncing logs a missing round table of the network's current round as a warning (the block comes with the sync); an error only when it is not behind |
| #83 | packaging, solver: `compatible_version=true` in the mainnet `config.ini` (the binary's default; the official file's `false` stops a syncing node for good at a block whose transaction its replayed balances reject); a warning when a contract state declared by a block is not available while replaying |
| #84 | ci(snapshot): `digest_offline.sh` reads the start-up digest from the run's console output (on a node with long-lived logs, log rotation made it wait for its whole timeout and fail) |

A mainnet node syncing with the packaged `config.ini` could stop for good at a valid block: replaying
some contracts is not reproducible (official behaviour), and its balances then reject the block's
transaction. The packaged config now uses the binary's default (#83), and the node warns when a
replayed contract state is lost. #82 and #84 are logging and snapshot-tooling fixes. No consensus
change.

## community.10 — 2026-10-23

| PR | Change |
|---|---|
| #67 | csdb, ci, docs: conversion follow-ups from the review of #65 (contract-records message, keep a copy of `db/` before converting from berkeleydb, sturdier db-convert scenario) |
| #70 | csnode: bootstrap tables of 9 to 25 confidants are accepted (the official node silently drops them, so a network of 9 or more initial confidants never starts); the same choice as the official node up to 8 |
| #71 | csnode: a bootstrap round table is taken only for a round next to the node's own, and, unless signed with the blockchain key, only once the node's own round has stalled; the block-removal request it set (never effective) is gone |
| #68 | ci(testnet): resource sampling (host and per-process memory and CPU, block rate) in every private-network run; a `nodes` input for testnet and robustness |
| #69 | ci: smart contracts in the robustness suite (crashes, a power cut, packet loss, a pruned node killed and joining, a database conversion) |
| #72 | ci: contract reads on every node and a contract load phase; networks of up to 61 nodes with 5 to 25 initial confidants, stake-based election and nodes below the minimum stake; a scale workflow |
| #73 | api: the executor version check asks every second up to `executor_check_version_delay` instead of once after it (the node starts as soon as its executor answers); with `executor_multi_instance` a stopping node no longer kills the other nodes' executors |
| #74 | api: contract getters and the deployer's contract list take the deploy the smart contracts keep (a pruned node no longer has its block, and answered getters with an empty success); a getter with nothing to execute, or no executor, now fails |
| #75 | ci(testnet): the contract load window starts after funding its writers, block rates from the first block (found in the slowdown analysis of the scale runs) |
| #76 | ci(testnet): round_elapse_time 20 s by default (10 s pre-empted slow rounds with a bootstrap); a run that ends stuck in a bootstrap round fails; bootstrap-livelock exercises an official stage-1 hash race (intermittent; run by name) |
| #79 | csnode, ci: a node that keeps its own block while the round goes on with another block of the same sequence logs a warning (a fork from a stage-3 retry race, official behaviour); a test network run with such a fork fails |
| #80 | csnode: a trusted node whose block of the last round differs from the writer's only in the real trusted set takes the writer's block when a majority of the round's trusted signed it (verified against its own confidants) and the other set cannot form a round; fees and reward move to the new set; the official "more signatures" replacement, whose consistency check could never pass, now works (the rebuilt block carries the reward and the bootstrap flag). Consensus-relevant |

#70, #71 and #80 change what a node does in consensus edge cases (bootstrap with more than 8
confidants, bootstrap tables checked against the node's own state, two blocks of one round); see
[differences.md](differences.md). #73 and #74 fix the contract executor start and contract reads on
pruned nodes. The rest is CI: smart contracts in the robustness suite, networks of up to 61 nodes,
stake-based election and nodes below the minimum stake, a scale workflow, fork detection.

## community.9 — 2026-10-22

| PR | Change |
|---|---|
| #57 | csdb: the RocksDB block writer owns its batch, and a full disk neither hangs nor stops the node |
| #58 | csnode: pruning holds `dbLock_` while it loads and removes blocks |
| #59 | csnode: a saved deferred block leaves the deferred slot; a block that fails to apply stops the node (`Node::stopOnError`) |
| #60 | csnode: checkpoints ahead of the blocks are set aside (quarantined in `qs/<v>.bad`); replaced hashes leave hashdb |
| #61 | csnode: a pruned node answers NoSuchBlocks for blocks it pruned |
| #62 | csnode, csdb: pruned history walk, legacy index watermark, small databases detected, 0-based `seq_no`, a failed LMDB open stays closed |
| #63 | csdb: the conversion estimate counts RocksDB compression; BerkeleyDB writes fail cleanly, and recovery errors stop the node |
| #64 | packaging: atomic snapshot restore (`.restore-incomplete`), fresh digest lines, logs read in time order, no snapshot of a running node |
| #65 | csdb, client: once every block is converted, a conversion finishes without an old database that does not open; the BerkeleyDB source is checkpointed after each compaction; the db-convert scenario covers deterministic kill points |
| #66 | docs: this file, [differences.md](differences.md), the README and the conversion disk space brought up to date |

PRs #57–#64 fix the findings of an independent review of the whole fork. #65 fixes the
db-convert failure that a robustness run found on master afterwards.

## community.8 — 2026-10-19

| PR | Change |
|---|---|
| #55 | ci: the monitor history check walks the oldest pages; no bytecode committed |
| #56 | csnode: the block hashes databases are rebuilt when they fail; no snapshot is taken from a damaged LMDB environment |

## community.7 — 2026-10-19

| PR | Change |
|---|---|
| #54 | csnode: every node rebuilds its transaction index after a quick start, instead of falling back to a slow start |

## community.6 — 2026-10-19

| PR | Change |
|---|---|
| #49 | csdb: detect the block database format and convert it to another backend, resumably |
| #50 | client: check the block database at start-up and convert it with `--convert-db` / `--convert-only` |
| #51 | docker, packaging: convert the block database with `CREDITS_CONVERT_DB=yes` |
| #52 | ci, docs: block database conversion on the private network and on mainnet data; storage documentation |
| #53 | csnode: a pruned node rebuilds its transaction index from its blocks, instead of falling back to a slow start |

## community.5 — 2026-10-17

| PR | Change |
|---|---|
| #44 | csnode: take over the official node's transaction index watermark |
| #45 | csnode: ignore unsolicited one-block replies to the disabled necessary-block request |
| #46 | api: `TransactionsListGet` skips pruned or unreadable blocks |
| #47 | csdb: sync the BerkeleyDB log before a checkpoint is saved |
| #48 | ci(robustness): every block database, full and pruned, in one network |

## community.4 — 2026-10-16

| PR | Change |
|---|---|
| #41 | Docker image and pruned-node snapshots |
| #42 | release: packages for Ubuntu 20.04 and later (glibc 2.31) |
| #43 | ci: upgrade an official node folder to the community node and back |

## community.3 — 2026-10-15

| PR | Change |
|---|---|
| #20 | api, csnode: serve contract deploys restored by a quick start |
| #21 | ci(testnet): smart contracts with the mainnet executor across the restart test |
| #37 | RocksDB block database, three fork fixes, robustness suite |
| #38 | ci(testnet): smart contracts with the mainnet executor and mixed executors |
| #39 | ci: mixed node binaries, network faults, slow nodes and random datagrams on the private network |
| #40 | ci(testnet): wait for a transfer still in progress before its sender sends again |

## community.2 — 2026-10-13

| PR | Change |
|---|---|
| #35 | ci(known-hosts): a working weekly run on Actions, with a verified seed list |
| #36 | packaging: update known hosts |

## community.1 — 2026-10-13

The first community release: everything from the fork point up to the release packages.

**Continuous integration and test network**

| PR | Change |
|---|---|
| #1 | CI: build and test with GitHub Actions; fix two stale csnode tests |
| #3 | tests: fix the `Process.HighLoadUsage` hang (a lost wake-up in the test) |
| #15 | ci: private 7-node test network with state-digest comparison |
| #16 | ci(testnet): disk-full scenario and manual run parameters |
| #19 | ci(testnet): governance orders, delegations and quick-start replay checks |
| #23 | ci(testnet): pruned-storage scenarios |
| #34 | ci: community release packages (full and pruned) and a weekly verified known_hosts list |

**Crashes and memory safety**

| PR | Change |
|---|---|
| #2 | lib: `LockFreeChanger` reads its `shared_ptr` atomically (a data race and crash) |
| #4 | csnode: validate `CompressedRegion` before decompressing it (a remote crash during sync) |
| #5 | csdb: reject pools whose hashing length points past their data (an out-of-bounds read) |
| #6 | net: reject empty packets before reading their flags (a remote crash) |
| #7 | csdb: bound `Pool::reserve()` by the bytes left to parse (a huge allocation) |
| #24 | lib: read class and type names for logs without nameof's fixed offsets |

**Consensus, governance and quick start**

| PR | Change |
|---|---|
| #8 | csnode: fix the swapped mining and staking flags on restore; warn about dropped rewards |
| #9 | csnode: don't keep an uncertain block's rewards when the trusted mask differs |
| #10 | csnode: check quick-start checkpoints against the chain before loading them |
| #11 | csnode: make the revert of a timed delegation mirror its apply |
| #12 | csnode: give BlockChain's consensus-settings members defined defaults |
| #14 | Wallet state digest (ECMH over ristretto255), logged every 1000 blocks |
| #17 | csnode: keep pending consensus-settings changes across a quick start |
| #18 | csnode: replay the other special orders after a quick start |

**Pruned storage and LMDB**

| PR | Change |
|---|---|
| #22 | csnode, csdb: pruned storage |
| #25 | csdb: compaction of pruned storage can no longer terminate the node |
| #26 | csdb: LMDB block database for pruned storage |
| #27 | csdb, csnode: prune a whole step in one LMDB transaction |

**Smart contracts**

| PR | Change |
|---|---|
| #28 | solver: unlock only stale contract locks, without reading past the end |
| #29 | api: replace the executor client on any transport error |
| #30 | solver: notice a lost executor connection before dispatching a call |
| #31 | solver: resolve a contract call's inputs under the lock before the worker runs it |
| #32 | solver: accept a contract state from a peer only in answer to a request |
| #33 | csnode: keep smart stage-1 messages that arrive before their consensus starts |

PR #13 (flush the deferred block before applying the next one) was closed without merging. Its
concern was later addressed by #59.
