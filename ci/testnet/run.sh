#!/usr/bin/env bash
# Run a private Credits network of N nodes on this machine and check that it works.
#
# Usage: run.sh <path-to-node-binary>
# Env:   NODES (default 7; keep the initial confidants, TRUSTED_NODES, odd: an even set of ready ones
#        drops one at bootstrap)
#        TARGET_SEQ (default 1100: past the first STATE DIGEST at block 1000)
#        TIMEOUT_MIN (default 45)  RESTART_AT (default 300, 0 disables the restart test)
#        WORK (default ./testnet-run)
#        TRUSTED_NODES (default NODES): only the first TRUSTED_NODES nodes are initial confidants
#        (INITIAL_NODES, comma separated: these nodes instead)
#        (odd, 5 to 25); the others, up to 61 nodes in all, are ordinary nodes
#        ROUND_ELAPSE_MS (default 20000): round_elapse_time of every node
#        SAMPLE_SECONDS (default 60, 0 = off): sampler.py records host and per-process memory and CPU
#        of the nodes and executors in resources.tsv, and prints a summary at the end
#        FUND (default 0; needs a -DCREDITS_TESTNET=ON binary): genesis funds go to a generated master
#        key, which funds every node through node 1's API (port 9090) once the chain reaches FUND_AT
#        (default 30) and then keeps random transfers flowing for LOAD_SECONDS (default 300)
#        DPOS_AT / REWARD_ROUND (default 0 = off, needs FUND=1): the master key, which is also the
#        starter key, moves StartingDPOS and turns block rewards on (special orders 9 and 37)
#        SYNCRO_ROUND (default 0 = off, needs FUND=1): special order 35 makes the sync answers count
#        from that round (Consensus::syncroChangeRound), as on a network that issued it
#        JOIN_FULL=1: the node of JOIN_PRUNED_AT syncs from block 0 as a full node instead
#        LOW_STAKE_NODES (default 0, needs FUND=1): the last that many nodes get 1'000 CS, below the
#        minimum stake; after StartingDPOS (DPOS_AT) none of them may be trusted
#        MIN_STAKE (default 0 = off, needs FUND=1): special order 22 sets the minimum stake; with the
#        restart test, the restarted node must apply it again after its quick start
#        DELEGATE (default 0, needs FUND=1): nodes delegate to each other, with and without a time
#        limit (DELEGATION_SECONDS, default 240), and some delegations are withdrawn later
#        CONTRACTS (default 0, needs FUND=1 and EXECUTOR_JAR, the contract-executor jar): every node
#        runs its own executor; contracts.py deploys a counter contract and calls it before and after
#        the restart test, which waits for the first calls; all nodes must end with the same state.
#        A power cut (CRASH_ALL_AT) also waits for the first calls. The calls after go once the
#        restarted nodes, and the network after a power cut, are 30 blocks past it, and the lowest
#        node reached CONTRACTS_AFTER_AT (default 0); the states are compared once every node,
#        a joining one too, reached TARGET_SEQ. contracts.py sends everything through n1: a
#        contract scenario never kills, partitions or slows n1
#        SYNC_CONTRACT_EXECUTION=0: every node runs with sync_contract_execution=false (no contract
#        re-execution while reading the blockchain; states fetched from the confidants once live)
#        TOKENS=1 (with CONTRACTS): tokens.py also deploys a v1 and a v0 token from the wallet of the
#        last node once fund.py's load is over, runs transfers, approvals, payable and a sale through
#        n1, and checks the balances on every node, the states, and the token API of n1 (an API
#        mismatch is reported; TOKENS_STRICT_API=1 fails the run on it); TOKENS_VIA=N sends them
#        through node N instead (e.g. the node of the restart test, once it restarted)
#        SAMPLE_CONTRACTS=1 (with CONTRACTS): once fund.py's load is over, sample_contracts.sh deploys and
#        uses the examples of samples/contracts (Counter, TestToken, TipJar, Faucet) from the wallet of
#        node NODES - 1 through n1, with the Python sample client and, when SAMPLE_JAVA_CLIENT is set
#        (the command that runs the Java sample, e.g. "java -jar .../credits-client.jar"), with the Java
#        one; the nodes keep the token cache, and the token API must report the test token
#        CONTRACT_DICE=1 (with CONTRACTS): also a Dice contract that reads its own balance, played three
#        times before the restart test, then by two players at once until both plays land in one block
#        as new state, payout, new state, payout (official nodes following the rounds live charge the
#        first payout's fee to the second player there, community nodes to the first); a node that syncs
#        through the plays re-executes them. With JOIN_PRUNED_AT the joining node starts only once that
#        block exists, so it syncs it; every node of this build must log EMITTED FEE RULE for the block,
#        and contracts.py compares the players' balances on every node
#        CONTRACT_LOAD_SECONDS (default 0, with CONTRACTS): after the calls, a load phase of that many
#        seconds: CONTRACT_WRITE_RATE (default 1) Counter.next writes a second from every node's
#        account through its own API, and CONTRACT_READ_RATE (default 5) Counter.get reads (getters,
#        no transaction) a second over every node; latencies in contracts-stats.json
#        EXECUTOR_JAR_ALT (optional, with CONTRACTS): the even nodes run this executor jar instead, on the
#        same JDK, so any result that differs from the release executor's fails the contract consensus;
#        EXECUTOR_ALT_NODES (comma separated, default the even nodes): the nodes that run it instead.
#        An executor jar with contract-executor-core.jar next to it runs as a Java module: java starts
#        with an @argfile of its JVM options (packaging/executor-args.sh, for EXECUTOR_JDK), otherwise
#        with -jar. EXECUTOR_JAVA_OPTS / EXECUTOR_JAVA_OPTS_ALT: more JVM options for the nodes running
#        EXECUTOR_JAR / EXECUTOR_JAR_ALT (space separated)
#        BIN_ALT (optional): the even nodes run this node binary instead, so a block or contract result
#        that differs from BIN's shows up as a diverging state
#        BIN_ALT_OFFICIAL=1: BIN_ALT is the official node (ci/official/testnet-hooks.patch, and
#        gcc13-type-names.patch so that its log lines do not crash it under GCC 13), which logs
#        no state digest: every node opens its API and the even nodes must hold the same blocks as n1
#        (hash at every 100th sequence up to the lowest head); the digests are compared among the others.
#        The official node runs BerkeleyDB whatever DB_BACKEND says, and a scenario that needs on an
#        even node a feature only this fork has (pruning, snapshots, conversion, damage and failure
#        injection, NODE_STORAGE other than berkeleydb, SYNC_CONTRACT_EXECUTION=0) is refused at once.
#        A fork of an official node shows only as a block hash that differs (it logs no fork line), and
#        an official node restarted after DPOS_AT goes back to StartingDPOS 10000 (it does not keep
#        order 9 across a quick start): official behaviour, so restarts after DPOS_AT are refused for
#        even nodes
#        RESTART_NODES (default: the last initial confidant): the nodes the restart test stops and restarts together
#        JOIN_EXTRA (default 0, with JOIN_FETCH=p2p): that many more joining nodes, started with the first
#        one and configured like it; each must start from a snapshot (or fall back as JOIN_EXPECT says)
#        and reach the target. STRESS_WINDOW (seconds, default 0 = off): the block rate and the round
#        times of n1 in that many seconds before the joins and after they started are compared; the
#        rate of a window is the median of its one-minute rates, so one slow minute does not decide.
#        The run fails when the rate falls by more than STRESS_RATE_DROP % (default 10) or the 95th
#        percentile of the round time rises by more than STRESS_ROUND_RISE % (default 20)
#        NET_FAULT (default off): loss, corrupt, delay, reorder (with 5% duplicates), duplicate, partition,
#        or rate (NET_FAULT_RATE, default 2mbit, for the faulty nodes' traffic together), applied with
#        tc netem to the p2p traffic sent and received by NET_FAULT_NODES (comma separated) from
#        sequence NET_FAULT_AT (default 150) for NET_FAULT_SECONDS (default 0 = until the end), at
#        NET_FAULT_PCT percent (default 10; partition drops everything); those nodes must keep up
#        SLOW_NODES (comma separated, default none): those nodes get SLOW_CPU percent of one CPU (default 20)
#        GARBAGE_AT (default 0 = off): from that sequence garbage.py sends GARBAGE_RATE (default 200)
#        random datagrams a second to the nodes' p2p ports for GARBAGE_SECONDS (default 300)
#        HUGE_FRAME_AT (default 0 = off): from that sequence huge_frame.py opens connections to the p2p
#        TCP port of every node of this build (the odd ones when the even nodes run BIN_ALT, which may
#        have no frame limit) and sends packet headers above the limits (2^40 and 65 bytes before a
#        registration, 2^40 and 256 MiB + 1 after one: closed at once, a limit line logged) and just
#        below them without data (64 bytes, 256 MiB - 1: held until the 10 s idle timeout); each node
#        must keep running with its memory flat (Linux: at most +64 MiB per step) and stay in consensus
#        PRUNE_NODE (default 0 = off): that node runs with pruned storage on LMDB (a checkpoint every
#        1'000 blocks, prune_keep_blocks=300, block_db=lmdb); it must remove old blocks, survive the restart test if it is
#        the restarted node, and end with the same state digest (any pruned node needs TARGET_SEQ >= 2100)
#        NODE_STORAGE (optional): the storage of every node in order, comma separated, each
#        <berkeleydb|lmdb|rocksdb>[:pruned] (pruned: a checkpoint every 1'000 blocks and every minute,
#        prune_keep_blocks=300); the entry after the last initial node is the joining node's. It takes
#        precedence over DB_BACKEND, and every pruned node must prune
#        SNAPSHOT_AT (default 0 = off, needs PRUNE_NODE): at that sequence the pruned node is stopped,
#        started once without peers to log the digest of its head, packaged with
#        --export-snapshot (format 2) and started again; one more node (NODES + 1) restores the
#        snapshot with --import-snapshot into its own backend and joins; with SNAPSHOT_CORRUPT=1 the
#        blocks file is truncated first, so the restore must fail and that node syncs from block 0.
#        SNAPSHOT_FORMAT=1: packaging/docker/snapshot-make.sh and snapshot-restore.sh instead
#        SNAPSHOT_SERVE_NODES (optional, comma separated): those nodes run with [snapshot] serve=on
#        and a checkpoint every 1'000 blocks; each must build the snapshot of a checkpoint and serve
#        it; at the end one other node of this build is stopped and its known_peers.json must list
#        each of them with the snapshot capability, and no other node with it. Every node gets
#        [snapshot] fetch=off (a network that starts from block 0 has no snapshot to fetch), except
#        the joining node with JOIN_FETCH=p2p
#        JOIN_FETCH=p2p (needs JOIN_PRUNED_AT): the joining node starts on an empty database with
#        [snapshot] fetch=auto and gets its snapshot from the serving nodes over p2p: min_sources
#        JOIN_MIN_SOURCES (default 3), fetch_wait JOIN_WAIT (default 300), fetch_fallback
#        JOIN_FALLBACK (default sync). Every node then listens on its own loopback /24 (127.0.<i>.1,
#        NODE_NETS=1), so that the sources count as independent. It must agree, fetch, import, verify
#        the digest of the snapshot at its quick start and reach the target
#        JOIN_EXPECT=fallback: too few sources on purpose; the joiner gives up after fetch_wait and
#        syncs from block 0. JOIN_FETCH_RATE: the joiner's fetch_rate_kbps (KB/s), to slow a fetch down
#        SNAPSHOT_LATE_SERVE_NODES (comma separated, odd): checkpoints as a serving node but serve=off;
#        JOIN_LATE_SERVE_AFTER (default 90) s after the joiner started they are stopped for 40 s (so
#        that the peers' routing tables forget them) and started again with serve=on
#        JOIN_SOURCES=keys: the joiner trusts the serving nodes by key ([snapshot] sources=) and every
#        node stays on 127.0.0.1 (one /24: only keys can make up min_sources); JOIN_SOURCES=file: the
#        serving and late nodes are listed in the joiner's snapshot_sources.txt instead (not trusted)
#        JOIN_KILL_DURING_FETCH=1: the joiner is killed once when it logs "fetching block" and once
#        when it logs "importing block", and started again each time; it must clean up and join
#        FORGE_NODE / CORRUPT_NODE (odd, a CREDITS_TESTNET build): that serving node declares a forged
#        state digest / flips a byte of every third piece it serves
#        STORAGE_SWITCH_AT (default 0 = off, needs PRUNE_NODE=6 and DB_BACKEND=lmdb): at that sequence
#        node 5 is restarted as a pruned node and node 6 as a full one; with STORAGE_SWITCH_NODE=<i>
#        (another pruned node, e.g. a berkeleydb one of NODE_STORAGE) only that node goes from pruned to
#        full; the node switched to full then fetches the blocks it
#        pruned from its peers (backward sync). BACKFILL_RATE / BACKFILL_BATCH / BACKFILL_PER_TURN set
#        its [storage] backfill_rate / backfill_batch / backfill_store_per_turn. BACKFILL_MEASURE=1:
#        n1's and n6's block rate and round times from n6's first request (a trusted node: n6 is an
#        initial confidant) to 60 s later, against the two minutes after the backfill: the block
#        rate may fall by 20 %, the round time p95 rise by 50 % (at least 10 rounds in each window),
#        and n6's longest turn of storing must stay under 250 ms; BACKFILL_MEASURE=report only prints
#        Backward sync of the first node of BACKFILL_NODES (n6 after the storage switch, or the full
#        joiner of a snapshot, JOIN_FULL=1): the BACKFILL_* keys above apply to it in both cases.
#        BACKFILL_COMPARE_ALL=1: every block 0..head compared with n1 over the API (not every 100th).
#        BACKFILL_HISTORY=1: the wallet histories of every node key and the master key, read on n1 and
#        on that node over the API: while it backfills, its list must be the newest part of n1's (never
#        another transaction) and the wallet counts equal; at the end, the lists equal.
#        BACKFILL_CRASH=<steps> (comma separated, in order, each while it fetches): kill (SIGKILL),
#        flushed (SIGKILL right after a "BACKFILL: flushed" line), unindexed (a CREDITS_TESTNET build
#        stores one block without its index entries and stops, ./testnet-backfill-crash-unindexed: the
#        next start must index it again), powercut (every node SIGKILLed and the network restarted);
#        each restart resumes below its lowest block, and nothing may be missing at the end.
#        BACKFILL_TAMPER=<node>:<kind>,... (a CREDITS_TESTNET build): once that node joins, those nodes
#        serve blocks below 1000 altered (./testnet-tamper-replies; kind signature or content): it must
#        refuse them ("rejected (signatures", "rejected (hash)"), leave those peers out and finish.
#        JOIN_COMMUNITY=1: the joining node runs this build even if it is even (BIN_ALT, official)
#        CONVERT_AT (default 0 = off, needs DB_BACKEND=berkeleydb): at that sequence n4 is converted to
#        lmdb with --convert-only and restarted, and n6 is converted to rocksdb with --convert-db, killed
#        after its second batch and again with every block converted (testnet-convert-kill), its
#        BerkeleyDB files damaged, and started again: it must resume midway, then finish without them
#        INDEX_LOSS_AT (default 0 = off): at that sequence node INDEX_LOSS_NODE (default PRUNE_NODE) is
#        stopped, its transaction index (caches/indexdb) is removed and it is started again; a pruned
#        node waits until it has pruned. It must quick-start and rebuild the index from the blocks it
#        stores (a pruned node cannot slow-start without its old blocks; a full one no longer has to)
#        HASHDB_DAMAGE_AT (default 0 = off): at that sequence node HASHDB_DAMAGE_NODE (default 3) is
#        stopped and its block hashes database caches/hashdb is damaged, HASHDB_DAMAGE=zero (default:
#        pages in the middle of data.mdb overwritten with zeros, checked with mdb_dump) or remove (the
#        folder removed); it is started again, and once more 150 blocks later if it has not rebuilt the
#        databases yet. It must rebuild them from its blocks and log no database failure afterwards
#        JOIN_PRUNED_AT (default 0 = off): one more node, outside the initial trusted set and without
#        funds or checkpoints, starts when the network reaches that sequence; it syncs from block 0
#        with pruned storage like PRUNE_NODE and must end with the same state digest (JOIN_FETCH=p2p:
#        it starts from a snapshot fetched from its neighbours instead)
#        DB_BACKEND (default empty = the node's default, berkeleydb): db_backend of every node, or
#        "mixed" for berkeleydb, lmdb and rocksdb in turn; pruned nodes use lmdb unless it names one
#        CRASH_NODE (default 0 = off): that node is killed with SIGKILL CRASH_TIMES times (default 6)
#        from sequence CRASH_FROM (default 150) and restarted each time; it saves a checkpoint every
#        minute, and every other kill lands right after one; it must end with the same state digests
#        TERM_KILL_NODE (default 0 = off): that node is stopped as docker stop does when the node is
#        slow to stop: SIGTERM, then SIGKILL while it shuts down, TERM_KILL_TIMES times (default 4)
#        from sequence TERM_KILL_FROM (default 150). Odd kills land while the block storage closes
#        (right after STOP REQUESTED), even ones while the quick-start caches are saved; it must start
#        again each time and end with the same state digests
#        CRASH_ALL_AT (default 0 = off): every node is killed with SIGKILL at that sequence and the whole
#        network restarted, as after a power cut; the nodes must agree again
#        CHECKPOINT_AHEAD_AT (default 0 = off): at that sequence node CHECKPOINT_AHEAD_NODE (default 3,
#        a checkpoint a minute, 3 kept) is killed, started once offline with --set-bc-top a few blocks
#        before its second newest checkpoint, and killed again. The cut must have removed its two
#        newest checkpoints; they are put back, as from a backup, and are then ahead of the blocks
#        on disk. It is restarted on every exit, at most 5 times: it must set
#        those checkpoints aside, quick-start from the older one and end with the same state digests
#        APPLY_FAIL_AT (default 0 = off, a CREDITS_TESTNET build): at that sequence node
#        APPLY_FAIL_NODE (default 3) is told to fail applying a block 20 blocks later to its caches
#        (./testnet-fail-apply); it must stop within 120 s, saving no checkpoint, and after a restart
#        catch up with the same state digests, never logging "Pool already present"
#        API_LOAD_NODE (default 0 = off): that node opens its public API (port 9100 + node) and, from
#        sequence API_LOAD_FROM (default 1500), api_load.py reads random blocks among the last 1,500
#        through it with 4 threads until the end, so that API threads read blocks while the node
#        prunes; the node must keep up, and the load must have made at least 1,000 calls
#        DISK_FULL_NODE (default 0 = off): put that node's block DB on a DISK_TMPFS_MB (default 64) tmpfs,
#        fill it when the chain reaches DISK_FULL_AT (default 400) and free it DISK_FULL_SECONDS
#        (default 60) later, restarting the node if it stopped; it must catch up and end with the same
#        state digest (needs sudo). With DISK_FULL_STOP=1 the node gets SIGTERM halfway through the
#        full-disk period and must exit within 120 s, as an operator would stop it
#
#        OFFICIAL_STOP_AT (default 0 = off, needs BIN_ALT_OFFICIAL=1): at that sequence, in a round whose
#        table the official (even) nodes hold the majority of, every official node is killed at once;
#        they stay down OFFICIAL_STOP_MINUTES (default 5) and are started again, and must end on the
#        same blocks as the community nodes (every block compared). OFFICIAL_FUND (FUND amount of the
#        even nodes, default the others' 60000): more stake than the community nodes, so that the
#        official nodes take the trusted seats as on mainnet. COMMUNITY_BOOTSTRAP says what the
#        community nodes may do meanwhile: none (default) - nothing, the network must stay stalled
#        until the official nodes are back; trusted - their own trusted.txt also lists every community
#        node, the network must restart without them; config - the community nodes run the community
#        bootstrap fallback ([community_bootstrap] confidants = every community key, stall_minutes =
#        COMMUNITY_STALL_MINUTES, default 2), the network must restart without them; default - as a
#        community package ships it: no [community_bootstrap] section, every community key in the node's
#        community_bootstrap.txt, the default stall_minutes (20), and each community node must log
#        "COMMUNITY BOOTSTRAP: fallback armed" at its start. With config or default the restart must not
#        come before stall_minutes after the stop. COMMUNITY_BOOTSTRAP=config (or default)
#        also runs without OFFICIAL_STOP_AT: the fallback must then never act (no "COMMUNITY BOOTSTRAP:"
#        table started or taken), and with OFFICIAL_STOP_AT never before the official nodes stop.
#        COMMUNITY_STALL_STARTER (minutes, default 0 = off, with COMMUNITY_BOOTSTRAP=config): the
#        community node with the lowest key, which starts the community table, gets that stall_minutes
#        and the others COMMUNITY_STALL_MINUTES: its first tables reach nodes whose fallback is still
#        closed, so the restart needs a repeat of the table to get through (each community node other
#        than the starter must drop one table and take a later one)
#        OFFICIAL_PARTITION_AT (default 0 = off, needs BIN_ALT_OFFICIAL=1 and Linux; not with
#        OFFICIAL_STOP_AT): at that sequence the community (odd) nodes are cut off from the official
#        (even) ones, all of them running (iptables: UDP between their p2p ports, TCP by cgroup), for
#        OFFICIAL_PARTITION_MINUTES (default 6), then reconnected. With COMMUNITY_BOOTSTRAP=config the
#        community side restarts on its own after stall_minutes: two chains until the reconnection.
#        partition.py reports where they forked, which side the nodes kept and how many blocks and
#        transactions the other side lost. Within REDISCOVER_MINUTES (default 5) after the cut is
#        lifted every node must have a neighbour of the other side again (the p2p layers look each other
#        up again: REDISCOVERY RESULT). Then the split must show: every node ends on the chain the
#        official nodes kept (official nodes follow the longer chain), except community nodes that
#        hold the fork (FORK HELD: they refuse the longer chain of the other side and wait for their
#        operator, option A of #189), which keep their side whole and no longer count for TARGET_SEQ.
#        OFFICIAL_PARTITION_RESTART=1: then the community nodes are
#        restarted (they dial every node of hosts.txt again), as an operator would.
#        RESOLVE_FORK_AFTER=1: then, as an operator choosing the official chain, wait up to
#        RESOLVE_FORK_WAIT minutes (default 5) for FORK HELD on the community nodes (the bounded-rollback
#        guard refuses the longer chain their confidants do not vouch for), stop every community node
#        holding a fork, run it once with --resolve-fork and start it again; a node whose fork point
#        was only an upper bound and that holds the fork again lower is cut with --set-bc-top at the
#        last common block (docs/quick-start.md, "If your node reports FORK HELD"). A start right after
#        a cut that stops at once is reported and repeated. Every node must then end on one chain
#        SPLIT_AT (default 0 = off, Linux): at that sequence the nodes of SPLIT_NODES (comma separated)
#        are cut off from all the others (iptables as OFFICIAL_PARTITION_AT, both ways; each side keeps
#        its own links) for SPLIT_MINUTES (default 6), then reconnected. Every node must have a
#        neighbour of the other side again within REDISCOVER_MINUTES (REDISCOVERY RESULT), and the run
#        goes on as usual: a side without enough confidants waits, then takes the other side's blocks
#        (every node at TARGET_SEQ, the same state digests). NET_FAULT=partition is checked the same way
#        once lifted (NET_FAULT_NODES against the others)
#        OUTAGE_NODE (default 0 = off, Linux): that node loses its network at sequence OUTAGE_AT
#        (default 600) for OUTAGE_SECONDS (default 150), as when a home connection goes down:
#        everything it sends and everything sent to it is dropped (iptables, no reset), then the
#        network comes back and nothing is restarted. OUTAGE_NAT=1: the node sits behind a NAT, as a
#        node in Docker at home: its [host_input] ip is 127.0.0.1 (the private address) and everything
#        it starts leaves from 127.0.<i>.1, its public address, where the others reach its p2p port.
#        OUTAGE_NEW_ADDRESS=1 (with OUTAGE_NAT=1): after the outage the public address is 127.0.<i>.2
#        and the old one stays dead, as when the provider hands out a new IP. The run lasts at least
#        REJOIN_MINUTES (default 20) after the network is back, then reports for every node, from
#        60 s after it, the round lag (episodes of "detect round lag"), the slow rounds, the trusted
#        share and the gray-listings of its own key. The outage node fails the run when it lags in
#        more than REJOIN_MAX_LAG episodes (default 5), its key is gray-listed REJOIN_MAX_GRAY times
#        or more (default 2), it has more than REJOIN_MAX_SLOW slow rounds (default 10) or fewer than
#        90 % of the median rounds of the others (no round package at all, blocks by SYNC only), or
#        when the peers failed to dial it more than REJOIN_MAX_DIAL_FAILURES times (default 3; their
#        p2p debug.log: a peer that recorded a port where nothing listens drops what it sends the node,
#        relayed round packages included): a node must recover by itself, without a restart
#        OUTAGE_BLIP_AFTER (seconds, default 0 = off): that long after the outage the node loses its
#        network once more, for OUTAGE_BLIP_SECONDS (default 15): its connections time out, but it is
#        too short for the peers to drop it from their routing tables, as on a flaky home line. The
#        report then counts from 60 s after the blip, and the run lasts REJOIN_MINUTES after it
#        SAMEPORT_NODE (default 0 = off, Linux): that node sits behind a NAT with its p2p port forwarded
#        to it, as OUTAGE_NAT (private address 127.0.0.1, public address 127.0.<i>.1). At sequence
#        SAMEPORT_AT (default 600) a second node, n<NODES+1>, starts behind the same NAT (a network
#        namespace, private address 10.232.0.3, everything it sends leaves from the public address) and
#        announces the same p2p port, which is not forwarded to it: the incident of 2026-11-27, two nodes
#        on one NAS with the same port. Its peers record it at the public address and their dials reach
#        the first node. The run lasts SAMEPORT_MINUTES (default 20) after the start of the second node
#        and reports, from then on, for every node the rounds, lag episodes, slow rounds and trusted
#        share, and for the first node its connections closed by timeout in the first 60 s, the peers'
#        failed dials to it and the dials answered by another id. The first node fails the run when it
#        has fewer than 90 % of the median rounds, more than REJOIN_MAX_LAG lag episodes or
#        REJOIN_MAX_SLOW slow rounds, more than SAMEPORT_MAX_TIMEOUTS (default 3) connections closed by
#        timeout in those 60 s, or when its peers failed to dial it more than REJOIN_MAX_DIAL_FAILURES
#        times. SAMEPORT_WARNINGS=1: the second node must log that another node answers at its
#        address, and the first one that another node is announced at its address
#        RESET_NODE (default 0 = off): that node resets its network sessions (net::Host::Reset, what a
#        persistent ROUND LAG does) at each block of RESET_AT_SEQ (default 400,700; test network builds
#        read CS_TEST_RESET_AT_SEQ). After each reset its neighbours must come back, and from 60 s after
#        the last one, for RESET_CHECK_MINUTES (default 10), it must keep up (at most 5 lag episodes, at
#        least 90 % of the median rounds) and be trusted again
#        INFLATED_ROUNDS_AT (default 0 = off): from that sequence inflated_rounds.py, one peer with a
#        random id, sends INFLATED_ROUNDS_NODE (default 3) two messages a second with rounds far ahead
#        of the network's for INFLATED_ROUNDS_SECONDS (default 900). The node logs the round lag it
#        claims, but must not see a ROUND LAG in it nor reset its network: one peer is no quorum
#        BADSIGS_NODE (default 0 = off): from block BADSIGS_AT (default 200) the round packages of
#        BADSIGS_PCT % of the rounds (default 10; every copy) fail that node's signature check
#        (CS_TEST_BAD_ROUND_SIGS, test network builds), as a forged package or a stale confirmation
#        would. As a trusted node it is at the head and refuses them (a confidant that refuses misses
#        the round's consensus: the network waits for it as for a silent confidant, and the gray list
#        then keeps it out of the trusted for 1000 rounds, so a run sees one or two refusals); as a
#        normal node it takes them unverified. It must refuse at least once, start a round again at
#        most 3 rounds after each refused one, within 2 s of the other nodes starting that round, and
#        follow at least 90 % of the median rounds of the others
#        LATE_NODE (default 0 = off): the broadcast does not reach that node for part of the rounds, as
#        the mainnet node whose next round package came 5-9 s late (2026-12-12): from block LATE_AT
#        (default 200) the round tables of LATE_PCT % of the rounds (default 20) are dropped until the
#        node asks for them (CS_TEST_LATE_ROUNDS, test network builds). A confidant that gets its round
#        package late misses the round's stages 1-2 and is gray-listed for 1000 rounds. LATE_EXPECT=ask
#        (default): the node asks for a late round package (a round+1 message, 400 ms after its stage 3,
#        or an average round after the round start) and, for LATE_MINUTES (default 15) after LATE_AT,
#        starts at least 75 % of the median rounds (a held-back round costs a test round of 0.5 s or two),
#        starts the held-back rounds it reaches within 1 s of the others (median) and has at most 1
#        gray-listing per 20 held-back rounds; LATE_EXPECT=official (CS_TEST_NO_LATE_ASK, the official behaviour): only
#        the figures are printed, as a baseline
#        PARTIAL_NODE (default 0 = off): that node receives only part of the rounds, as the mainnet node
#        of 2026-11-27 that got a quarter of the round packages and kept its head by SYNC for 17 hours
#        with a ROUND LAG never confirmed: from block PARTIAL_AT (default 300) it drops the round tables
#        of PARTIAL_PCT % of the rounds and the pongs of PARTIAL_PCT % of its neighbours, which stay
#        neighbours with stale announcements as on mainnet (default 75; CS_TEST_DROP_ROUNDS, test
#        network builds) until its next network reset, which lifts the fault as a restart did there. PARTIAL_EXPECT=reset
#        (default): the node must confirm a ROUND LAG by its own chain (signal own-chain) and reset its
#        network; from 60 s after the reset, for PARTIAL_CHECK_MINUTES (default 8), it must follow at
#        least 90 % of the median rounds with at most 5 lag episodes. PARTIAL_EXPECT=lag (the
#        behaviour before the own-chain signal): for PARTIAL_LAG_MINUTES (default 15) the node keeps
#        lagging (fewer than 60 % of the median rounds) and never confirms a ROUND LAG nor resets.
#        Use short ROUND LAG settings (CS_TEST_ROUNDLAG) so that a reset can come within the run, and
#        CS_TEST_STAGE_BROADCAST=1 (test network builds: stage messages always take the broadcast path,
#        as between mainnet confidants without a direct connection) so that the node hears the later
#        rounds' messages as on mainnet; in a small test network it otherwise never does (no lag episode)
#        ROUND_LAG_NONE=1: no node may warn ROUND LAG nor reset its network (a healthy network, the
#        restart test included: a node catching up after its restart is no lag)
#
# Checks: every node writes blocks up to TARGET_SEQ; a node stopped and restarted (quick start
# from its caches) catches up; all nodes report the same STATE DIGEST at every common sequence.
set -euo pipefail

# the system this runs on: every scenario on Linux; the default scenario also on macOS and on Windows
# (Git Bash), see .github/workflows/testnet-platforms.yml. What needs Linux stays behind these checks
case "$(uname -s)" in
    Linux) OS_KIND=linux ;;
    Darwin) OS_KIND=macos ;;
    MINGW*|MSYS*|CYGWIN*) OS_KIND=windows ;;
    *) OS_KIND=other ;;
esac
if [ "$OS_KIND" != linux ]; then
    # mapfile, ${var,,}: macOS ships bash 3.2 (the workflow installs a newer one)
    [ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "FAIL: run.sh needs bash 4 or later, this is $BASH_VERSION"; exit 1; }
fi

BIN=$(realpath "$1")
# mixed nodes: the even nodes run BIN_ALT, built from another ref
BIN_ALT=${BIN_ALT:+$(realpath "$BIN_ALT")}
[ -z "$BIN_ALT" ] || echo "mixed nodes: even nodes run $BIN_ALT"
BIN_ALT_OFFICIAL=${BIN_ALT_OFFICIAL:-0}
[ -n "$BIN_ALT" ] || BIN_ALT_OFFICIAL=0
[ "$BIN_ALT_OFFICIAL" != 1 ] || echo "mixed nodes: the even nodes are official nodes"
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
NODES=${NODES:-7}
# the initial confidants (trusted.txt): the first TRUSTED_NODES nodes, by default all of them; the
# others are ordinary nodes, as most nodes on mainnet. MinTrustedNodes is 4, MaxTrustedNodes 25, and
# an even set of ready confidants drops one at bootstrap
TRUSTED_NODES=${TRUSTED_NODES:-$NODES}
case "$TRUSTED_NODES" in
    5|7|9|11|13|15|17|19|21|23|25) ;;
    *) echo "TRUSTED_NODES must be odd, 5 to 25, got '$TRUSTED_NODES'"; exit 1 ;;
esac
# INITIAL_NODES (comma separated, TRUSTED_NODES of them): these nodes are the initial confidants
# instead of the first TRUSTED_NODES, e.g. a set the official (even) nodes hold the majority of
INITIAL_NODES=${INITIAL_NODES:-$(seq -s, 1 "$TRUSTED_NODES")}
[ "$(tr ',' '\n' <<<"$INITIAL_NODES" | sort -un | grep -c .)" -eq "$TRUSTED_NODES" ] \
    || { echo "INITIAL_NODES must name $TRUSTED_NODES distinct nodes, got '$INITIAL_NODES'"; exit 1; }
is_initial() { [[ ",$INITIAL_NODES," == *",$1,"* ]]; }
# ports: p2p 6000 + i (offline copies 6500 + i), API 9100 + i, apiexec 9200 + i, executor 9300 + i, diag 9400 + i
[ "$NODES" -ge "$TRUSTED_NODES" ] && [ "$NODES" -le 61 ] \
    || { echo "NODES must be TRUSTED_NODES ($TRUSTED_NODES) to 61, got '$NODES'"; exit 1; }
# 25 is Consensus::MaxTrustedNodes: no larger set of initial confidants can bootstrap. Above 15 the neighbour map (16) is not a full mesh, but initial confidants are permanent
# neighbours of each other and consensus messages are routed, so that does not stop the network
CONTRACT_LOAD_SECONDS=${CONTRACT_LOAD_SECONDS:-0}
CONTRACT_WRITE_RATE=${CONTRACT_WRITE_RATE:-1}
CONTRACT_READ_RATE=${CONTRACT_READ_RATE:-5}
SAMPLE_SECONDS=${SAMPLE_SECONDS:-60}
# a node starts a bootstrap when its round lasts this long. The consensus's own fallback for a
# silent trusted node takes about 12.5 s, so below that a slow round is pre-empted by a bootstrap,
# and a bootstrap of a full table re-sent every 10 s never completes (official stage-1 hash race):
# 20 s by default (mainnet default 60 s); bootstrap-livelock keeps 10 s to reproduce the race
ROUND_ELAPSE_MS=${ROUND_ELAPSE_MS:-20000}
TARGET_SEQ=${TARGET_SEQ:-1100}
TIMEOUT_MIN=${TIMEOUT_MIN:-45}
RESTART_AT=${RESTART_AT:-300}
# by default the last initial confidant (the last node when every node is one)
RESTART_NODES=${RESTART_NODES:-$TRUSTED_NODES}
echo "$RESTART_NODES" | grep -qE '^[0-9]+( [0-9]+)*$' || { echo "bad RESTART_NODES '$RESTART_NODES'"; exit 1; }
FUND=${FUND:-0}
FUND_AT=${FUND_AT:-30}
LOAD_SECONDS=${LOAD_SECONDS:-300}
DISK_FULL_NODE=${DISK_FULL_NODE:-0}
CHECKPOINT_AHEAD_AT=${CHECKPOINT_AHEAD_AT:-0}
CHECKPOINT_AHEAD_NODE=${CHECKPOINT_AHEAD_NODE:-3}
APPLY_FAIL_AT=${APPLY_FAIL_AT:-0}
APPLY_FAIL_NODE=${APPLY_FAIL_NODE:-3}
API_LOAD_NODE=${API_LOAD_NODE:-0}
API_LOAD_FROM=${API_LOAD_FROM:-1500}
DPOS_AT=${DPOS_AT:-0}
REWARD_ROUND=${REWARD_ROUND:-0}
DELEGATE=${DELEGATE:-0}
MIN_STAKE=${MIN_STAKE:-0}
# the last LOW_STAKE_NODES nodes (never initial confidants) get 1'000 CS, below the minimum stake
LOW_STAKE_NODES=${LOW_STAKE_NODES:-0}
[ "$LOW_STAKE_NODES" -le $((NODES - TRUSTED_NODES)) ] \
    || { echo "LOW_STAKE_NODES must be at most NODES - TRUSTED_NODES ($((NODES - TRUSTED_NODES)))"; exit 1; }
# stake counts only from StartingDPOS: the check needs it well before the target
[ "$LOW_STAKE_NODES" -eq 0 ] || { [ "$DPOS_AT" -gt 0 ] && [ $((DPOS_AT + 300)) -le "$TARGET_SEQ" ]; } \
    || { echo "LOW_STAKE_NODES needs DPOS_AT, at most TARGET_SEQ - 300"; exit 1; }
SYNCRO_ROUND=${SYNCRO_ROUND:-0}
JOIN_FULL=${JOIN_FULL:-0}
CONTRACTS=${CONTRACTS:-0}
CONTRACTS_AFTER_AT=${CONTRACTS_AFTER_AT:-0}
CONTRACT_DICE=${CONTRACT_DICE:-0}
TOKENS=${TOKENS:-0}
TOKENS_STRICT_API=${TOKENS_STRICT_API:-0}
TOKENS_VIA=${TOKENS_VIA:-1}
SAMPLE_CONTRACTS=${SAMPLE_CONTRACTS:-0}
SAMPLE_JAVA_CLIENT=${SAMPLE_JAVA_CLIENT:-}
SYNC_CONTRACT_EXECUTION=${SYNC_CONTRACT_EXECUTION:-1}
[ "$CONTRACTS_AFTER_AT" -eq 0 ] || [ "$CONTRACTS_AFTER_AT" -le $(( ${TARGET_SEQ:-1100} - 100 )) ] \
    || { echo "CONTRACTS_AFTER_AT must be at most TARGET_SEQ - 100"; exit 1; }
PRUNE_NODE=${PRUNE_NODE:-0}
NODE_STORAGE=${NODE_STORAGE:-}
DB_BACKEND=${DB_BACKEND:-}
CRASH_NODE=${CRASH_NODE:-0}
CRASH_TIMES=${CRASH_TIMES:-6}
CRASH_FROM=${CRASH_FROM:-150}
TERM_KILL_NODE=${TERM_KILL_NODE:-0}
TERM_KILL_TIMES=${TERM_KILL_TIMES:-4}
TERM_KILL_FROM=${TERM_KILL_FROM:-150}
CRASH_ALL_AT=${CRASH_ALL_AT:-0}
OFFICIAL_STOP_AT=${OFFICIAL_STOP_AT:-0}
OFFICIAL_STOP_MINUTES=${OFFICIAL_STOP_MINUTES:-5}
OFFICIAL_FUND=${OFFICIAL_FUND:-0}
COMMUNITY_BOOTSTRAP=${COMMUNITY_BOOTSTRAP:-none}
case "$COMMUNITY_BOOTSTRAP" in none|trusted|config|default) ;; *) echo "COMMUNITY_BOOTSTRAP must be none, trusted, config or default, got '$COMMUNITY_BOOTSTRAP'"; exit 1 ;; esac
COMMUNITY_STALL_MINUTES=${COMMUNITY_STALL_MINUTES:-2}
# the wait the community nodes use: COMMUNITY_STALL_MINUTES with config, the node's default (20) with default
COMMUNITY_STALL_DEFAULT=20
[ "$COMMUNITY_BOOTSTRAP" != default ] || COMMUNITY_STALL_MINUTES=$COMMUNITY_STALL_DEFAULT
COMMUNITY_STALL_STARTER=${COMMUNITY_STALL_STARTER:-0}
COMMUNITY_STARTER=0       # the node given COMMUNITY_STALL_STARTER, set with the configs
OFFICIAL_PARTITION_AT=${OFFICIAL_PARTITION_AT:-0}
OFFICIAL_PARTITION_MINUTES=${OFFICIAL_PARTITION_MINUTES:-6}
OFFICIAL_PARTITION_RESTART=${OFFICIAL_PARTITION_RESTART:-0}
RESOLVE_FORK_AFTER=${RESOLVE_FORK_AFTER:-0}
REDISCOVER_MINUTES=${REDISCOVER_MINUTES:-5}
SPLIT_AT=${SPLIT_AT:-0}
SPLIT_NODES=${SPLIT_NODES:-}
SPLIT_MINUTES=${SPLIT_MINUTES:-6}
RESOLVE_LOCATE_WAIT=${RESOLVE_LOCATE_WAIT:-6}   # minutes to wait for the located fork point
RESOLVE_FORK_WAIT=${RESOLVE_FORK_WAIT:-5}
OUTAGE_NODE=${OUTAGE_NODE:-0}
OUTAGE_AT=${OUTAGE_AT:-600}
OUTAGE_SECONDS=${OUTAGE_SECONDS:-150}
OUTAGE_NAT=${OUTAGE_NAT:-0}
OUTAGE_NEW_ADDRESS=${OUTAGE_NEW_ADDRESS:-0}
REJOIN_MINUTES=${REJOIN_MINUTES:-20}
OUTAGE_BLIP_AFTER=${OUTAGE_BLIP_AFTER:-0}
OUTAGE_BLIP_SECONDS=${OUTAGE_BLIP_SECONDS:-15}
REJOIN_MAX_LAG=${REJOIN_MAX_LAG:-5}
REJOIN_MAX_GRAY=${REJOIN_MAX_GRAY:-2}
REJOIN_MAX_SLOW=${REJOIN_MAX_SLOW:-10}
REJOIN_MAX_DIAL_FAILURES=${REJOIN_MAX_DIAL_FAILURES:-3}
SAMEPORT_NODE=${SAMEPORT_NODE:-0}
SAMEPORT_AT=${SAMEPORT_AT:-600}
SAMEPORT_MINUTES=${SAMEPORT_MINUTES:-20}
SAMEPORT_MAX_TIMEOUTS=${SAMEPORT_MAX_TIMEOUTS:-3}
SAMEPORT_WARNINGS=${SAMEPORT_WARNINGS:-0}
RESET_NODE=${RESET_NODE:-0}
RESET_AT_SEQ=${RESET_AT_SEQ:-400,700}
RESET_CHECK_MINUTES=${RESET_CHECK_MINUTES:-10}
RESET_LAST_SEQ=$(echo "$RESET_AT_SEQ" | tr ',' '\n' | sort -n | tail -1)
INFLATED_ROUNDS_AT=${INFLATED_ROUNDS_AT:-0}
INFLATED_ROUNDS_NODE=${INFLATED_ROUNDS_NODE:-3}
INFLATED_ROUNDS_SECONDS=${INFLATED_ROUNDS_SECONDS:-900}
BADSIGS_NODE=${BADSIGS_NODE:-0}
BADSIGS_AT=${BADSIGS_AT:-200}
BADSIGS_PCT=${BADSIGS_PCT:-10}
LATE_NODE=${LATE_NODE:-0}
LATE_AT=${LATE_AT:-200}
LATE_PCT=${LATE_PCT:-20}
LATE_EXPECT=${LATE_EXPECT:-ask}
LATE_MINUTES=${LATE_MINUTES:-15}
PARTIAL_NODE=${PARTIAL_NODE:-0}
PARTIAL_AT=${PARTIAL_AT:-300}
PARTIAL_PCT=${PARTIAL_PCT:-75}
PARTIAL_EXPECT=${PARTIAL_EXPECT:-reset}
PARTIAL_CHECK_MINUTES=${PARTIAL_CHECK_MINUTES:-8}
PARTIAL_LAG_MINUTES=${PARTIAL_LAG_MINUTES:-15}
ROUND_LAG_NONE=${ROUND_LAG_NONE:-0}
JOIN_PRUNED_AT=${JOIN_PRUNED_AT:-0}
# the joining node is node NODES + 1; it is in nobody's hosts or trusted list
SNAPSHOT_AT=${SNAPSHOT_AT:-0}
SNAPSHOT_FORMAT=${SNAPSHOT_FORMAT:-2}
SNAPSHOT_CORRUPT=${SNAPSHOT_CORRUPT:-0}
# SNAPSHOT_VIA=download (format 2): the joining node runs --download-snapshot against a local web
# server laid out as the GitHub release (snapshot.json, s<seq>-<name>) instead of --import-snapshot
SNAPSHOT_VIA=${SNAPSHOT_VIA:-import}
case "$SNAPSHOT_VIA" in import|download) ;; *) echo "SNAPSHOT_VIA must be import or download, got '$SNAPSHOT_VIA'"; exit 1 ;; esac
SNAPSHOT_SERVE_NODES=${SNAPSHOT_SERVE_NODES:-}
if [ -n "$BIN_ALT" ]; then
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do
        # the even nodes run BIN_ALT, which may not serve snapshots
        [ $((i % 2)) -eq 1 ] || { echo "FAIL: SNAPSHOT_SERVE_NODES names n$i, an even node, which runs BIN_ALT"; exit 1; }
    done
fi
JOIN_FETCH=${JOIN_FETCH:-}
JOIN_MIN_SOURCES=${JOIN_MIN_SOURCES:-3}
JOIN_WAIT=${JOIN_WAIT:-300}
JOIN_FALLBACK=${JOIN_FALLBACK:-sync}
# JOIN_EXPECT=fallback: too few sources on purpose; the joiner must give up after fetch_wait and sync from block 0
JOIN_EXPECT=${JOIN_EXPECT:-snapshot}
JOIN_FETCH_RATE=${JOIN_FETCH_RATE:-0}
SNAPSHOT_LATE_SERVE_NODES=${SNAPSHOT_LATE_SERVE_NODES:-}
JOIN_LATE_SERVE_AFTER=${JOIN_LATE_SERVE_AFTER:-90}
JOIN_SOURCES=${JOIN_SOURCES:-}
case "$JOIN_SOURCES" in ""|keys|file) ;; *) echo "JOIN_SOURCES must be keys, file or empty, got '$JOIN_SOURCES'"; exit 1 ;; esac
JOIN_KILL_DURING_FETCH=${JOIN_KILL_DURING_FETCH:-0}
# JOIN_SURVEY=1 (with JOIN_FETCH=p2p): at the end the joining node is stopped and `node --survey-snapshots`
# runs from its folder: the serving nodes must be listed in one group, and snapshot_sources.py must
# turn the output into a sources file that names them
JOIN_SURVEY=${JOIN_SURVEY:-0}
FORGE_NODE=${FORGE_NODE:-0}
CORRUPT_NODE=${CORRUPT_NODE:-0}
for i in ${SNAPSHOT_LATE_SERVE_NODES//,/ } $FORGE_NODE $CORRUPT_NODE; do
    [ "$i" -eq 0 ] || [ $((i % 2)) -eq 1 ] || [ -z "$BIN_ALT" ] || { echo "FAIL: n$i is even and runs BIN_ALT: it cannot serve, forge or corrupt snapshots"; exit 1; }
done
case "$JOIN_EXPECT" in snapshot|fallback) ;; *) echo "JOIN_EXPECT must be snapshot or fallback, got '$JOIN_EXPECT'"; exit 1 ;; esac
case "$JOIN_FETCH" in ""|p2p) ;; *) echo "JOIN_FETCH must be p2p or empty, got '$JOIN_FETCH'"; exit 1 ;; esac
case "$JOIN_FALLBACK" in sync|wait) ;; *) echo "JOIN_FALLBACK must be sync or wait, got '$JOIN_FALLBACK'"; exit 1 ;; esac
if [ "$JOIN_FETCH" = p2p ]; then
    [ "$JOIN_PRUNED_AT" -gt 0 ] && [ "${SNAPSHOT_AT:-0}" -eq 0 ] \
        || { echo "JOIN_FETCH=p2p needs JOIN_PRUNED_AT and no SNAPSHOT_AT"; exit 1; }
fi
# one loopback /24 per node (127.0.<i>.1): the agreement counts sources by /24. The p2p library
# binds its UDP socket to every interface whatever [host_input] ip says, so a datagram to another
# node leaves from 127.0.0.1: node_nets_on rewrites its source to the sender's address (SNAT by the
# sender's p2p port, needs sudo), which is the address the receiver's routing table records
NODE_NETS=${NODE_NETS:-$([ "$JOIN_FETCH" = p2p ] && [ "$JOIN_SOURCES" != keys ] && echo 1 || echo 0)}
node_ip() { if [ "$NODE_NETS" = 1 ]; then echo "127.0.$1.1"; else echo 127.0.0.1; fi; }
# the address the other nodes reach node i at: its own, but the public address of a node behind the
# outage NAT (its own, node_ip, is then its private address)
pub_ip() { if { [ "$OUTAGE_NAT" = 1 ] && [ "$1" -eq "$OUTAGE_NODE" ]; } || [ "$1" -eq "$SAMEPORT_NODE" ]; then echo "127.0.$1.1"; else node_ip "$1"; fi; }
STORAGE_SWITCH_AT=${STORAGE_SWITCH_AT:-0}
STORAGE_SWITCH_NODE=${STORAGE_SWITCH_NODE:-6}
# the node switched from full to pruned at the same time: n5, with the default n6 only
SWITCH_TO_PRUNED=$([ "$STORAGE_SWITCH_NODE" = 6 ] && echo 5 || true)
CONVERT_AT=${CONVERT_AT:-0}
INDEX_LOSS_AT=${INDEX_LOSS_AT:-0}
INDEX_LOSS_NODE=${INDEX_LOSS_NODE:-$PRUNE_NODE}
HASHDB_DAMAGE_AT=${HASHDB_DAMAGE_AT:-0}
HASHDB_DAMAGE_NODE=${HASHDB_DAMAGE_NODE:-3}
HASHDB_DAMAGE=${HASHDB_DAMAGE:-zero}
MDB_COPY=${MDB_COPY:-$REPO/third-party/lmdb/libraries/liblmdb/mdb_copy}
JOIN_NODE=$({ [ "$JOIN_PRUNED_AT" -gt 0 ] || [ "$SNAPSHOT_AT" -gt 0 ]; } && echo $((NODES + 1)) || echo 0)
JOIN_EXTRA=${JOIN_EXTRA:-0}
[ "$JOIN_EXTRA" -eq 0 ] || [ "$JOIN_FETCH" = p2p ] || { echo "JOIN_EXTRA needs JOIN_FETCH=p2p"; exit 1; }
# the even nodes run BIN_ALT: a second joining node would be one of them
[ "$JOIN_EXTRA" -eq 0 ] || [ -z "$BIN_ALT" ] || { echo "FAIL: JOIN_EXTRA with BIN_ALT: the even joining nodes would run BIN_ALT"; exit 1; }
ALL_NODES=$([ "$JOIN_NODE" -gt 0 ] && echo $((JOIN_NODE + JOIN_EXTRA)) || echo "$NODES")
# the joining nodes: the first one and the JOIN_EXTRA others after it
is_joiner() { [ "$JOIN_NODE" -gt 0 ] && [ "$1" -ge "$JOIN_NODE" ]; }
# node i runs BIN_ALT: the even ones, but the joining node with JOIN_COMMUNITY=1
alt_node() { [ -n "$BIN_ALT" ] && [ $(( $1 % 2 )) -eq 0 ] && ! { [ "${JOIN_COMMUNITY:-0}" = 1 ] && [ "$1" -eq "$JOIN_NODE" ]; }; }
EXTRA_JOINERS=$( { [ "$JOIN_EXTRA" -gt 0 ] && seq $((JOIN_NODE + 1)) "$ALL_NODES" | tr "\n" " "; } || true)
STRESS_WINDOW=${STRESS_WINDOW:-0}
STRESS_RATE_DROP=${STRESS_RATE_DROP:-10}
STRESS_ROUND_RISE=${STRESS_ROUND_RISE:-20}
BACKFILL_RATE=${BACKFILL_RATE:-}
BACKFILL_BATCH=${BACKFILL_BATCH:-}
BACKFILL_PER_TURN=${BACKFILL_PER_TURN:-}
BACKFILL_MEASURE=${BACKFILL_MEASURE:-0}
BACKFILL_COMPARE_ALL=${BACKFILL_COMPARE_ALL:-0}
BACKFILL_HISTORY=${BACKFILL_HISTORY:-0}
BACKFILL_CRASH=${BACKFILL_CRASH:-}
BACKFILL_TAMPER=${BACKFILL_TAMPER:-}
JOIN_COMMUNITY=${JOIN_COMMUNITY:-0}
declare -a STORE_BACKEND STORE_PRUNED
if [ -n "$NODE_STORAGE" ]; then
    IFS=, read -r -a entries <<<"$NODE_STORAGE"
    # the other joining nodes (JOIN_EXTRA) take the first one's entry
    listed=$((ALL_NODES - JOIN_EXTRA))
    [ "${#entries[@]}" -eq "$listed" ] || { echo "NODE_STORAGE needs $listed entries, has ${#entries[@]}"; exit 1; }
    for i in $(seq 1 "$ALL_NODES"); do
        e=${entries[$(( (i > listed ? listed : i) - 1 ))]}
        [[ "$e" =~ ^(berkeleydb|lmdb|rocksdb)(:pruned)?$ ]] || { echo "bad NODE_STORAGE entry '$e'"; exit 1; }
        STORE_BACKEND[$i]=${e%%:*}
        STORE_PRUNED[$i]=$([ "$e" != "${e%:pruned}" ] && echo 1 || echo 0)
    done
fi
# every node with pruned storage: the PRUNE_NODE, the joining node, and those of NODE_STORAGE
PRUNED_NODES=$(for i in $(seq 1 "$ALL_NODES"); do
    if [ "$i" -eq "$PRUNE_NODE" ] || { is_joiner "$i" && [ "$JOIN_FULL" != 1 ]; } || [ "${STORE_PRUNED[$i]:-0}" = 1 ]; then echo "$i"; fi
done | tr '\n' ' ')
# a pruned node prunes at a periodic checkpoint past checkpoint_every + prune_keep_blocks (1'300):
# the first one is #2000, and the removal needs a few more blocks; a lower target can only fail
if [ -n "${PRUNED_NODES// /}" ] && [ "$TARGET_SEQ" -lt 2100 ]; then
    echo "pruned nodes (${PRUNED_NODES% }) prune from block 2000 on: TARGET_SEQ=$TARGET_SEQ must be at least 2100"
    exit 1
fi
# the full nodes whose storage starts above block 0 and run this build: they backfill the older
# blocks from their peers (backward sync) and must hold the whole chain at the end. n6 after the
# storage switch; the full joiner of a snapshot (imported, or fetched over p2p)
BACKFILL_NODES=""
if [ "$STORAGE_SWITCH_AT" -gt 0 ]; then BACKFILL_NODES="$STORAGE_SWITCH_NODE"; fi
if [ "$JOIN_FULL" = 1 ] && { { [ "$SNAPSHOT_AT" -gt 0 ] && [ "$SNAPSHOT_CORRUPT" != 1 ]; } || { [ "$JOIN_FETCH" = p2p ] && [ "$JOIN_EXPECT" != fallback ]; }; }; then
    BACKFILL_NODES="$BACKFILL_NODES $JOIN_NODE"
fi
for i in $BACKFILL_NODES; do
    # an even node running BIN_ALT has no backward sync
    if alt_node "$i"; then BACKFILL_NODES=$(echo " $BACKFILL_NODES " | sed "s/ $i / /"); fi
done
is_backfill_node() { [[ " $BACKFILL_NODES " == *" $1 "* ]]; }
BACKFILL_NODE=$(echo $BACKFILL_NODES | awk '{print $1}')
if { [ -n "$BACKFILL_CRASH" ] || [ -n "$BACKFILL_TAMPER" ] || [ "$BACKFILL_HISTORY" = 1 ]; } && [ -z "$BACKFILL_NODE" ]; then
    echo "FAIL: BACKFILL_CRASH, BACKFILL_TAMPER and BACKFILL_HISTORY need a node that backfills (STORAGE_SWITCH_AT, or SNAPSHOT_AT with JOIN_FULL=1)"; exit 1
fi
DELEGATION_SECONDS=${DELEGATION_SECONDS:-240}
DISK_FULL_AT=${DISK_FULL_AT:-400}
DISK_FULL_SECONDS=${DISK_FULL_SECONDS:-60}
DISK_FULL_STOP=${DISK_FULL_STOP:-0}
DISK_TMPFS_MB=${DISK_TMPFS_MB:-64}
NET_FAULT=${NET_FAULT:-}
NET_FAULT_NODES=${NET_FAULT_NODES:-}
NET_FAULT_AT=${NET_FAULT_AT:-150}
NET_FAULT_SECONDS=${NET_FAULT_SECONDS:-0}
NET_FAULT_PCT=${NET_FAULT_PCT:-10}
SLOW_NODES=${SLOW_NODES:-}
SLOW_CPU=${SLOW_CPU:-20}
GARBAGE_AT=${GARBAGE_AT:-0}
GARBAGE_SECONDS=${GARBAGE_SECONDS:-300}
GARBAGE_RATE=${GARBAGE_RATE:-200}
HUGE_FRAME_AT=${HUGE_FRAME_AT:-0}
for v in "$NET_FAULT_NODES" "$SLOW_NODES"; do
    echo "$v" | grep -qE '^([0-9]+(,[0-9]+)*)?$' || { echo "bad node list '$v'"; exit 1; }
done
case "$NET_FAULT" in
    "") NETEM="" ;;
    loss) NETEM="loss ${NET_FAULT_PCT}%" ;;
    corrupt) NETEM="corrupt ${NET_FAULT_PCT}%" ;;
    delay) NETEM="delay 250ms 150ms distribution normal" ;;
    reorder) NETEM="delay 40ms reorder ${NET_FAULT_PCT}% 50% duplicate 5%" ;;
    duplicate) NETEM="duplicate ${NET_FAULT_PCT}%" ;;
    partition) NETEM="loss 100%" ;;
    rate) NETEM="rate ${NET_FAULT_RATE:-2mbit}" ;;
    *) echo "bad NET_FAULT '$NET_FAULT'"; exit 1 ;;
esac
[ -z "$NET_FAULT" ] || [ -n "$NET_FAULT_NODES" ] || { echo "NET_FAULT needs NET_FAULT_NODES"; exit 1; }
WORK=$(mkdir -p "${WORK:-testnet-run}" && cd "${WORK:-testnet-run}" && pwd)
BASE_PORT=6000

declare -a PIDS KEYS REPORTED_DOWN

if [ "$OS_KIND" != linux ]; then
    # sudo, tc netem, iptables, cgroups, tmpfs and /proc are Linux only
    not_here() { echo "FAIL: $1 needs Linux (this is $OS_KIND)"; exit 1; }
    [ -z "$NET_FAULT" ] || not_here "NET_FAULT (tc netem, iptables)"
    [ -z "$SLOW_NODES" ] || not_here "SLOW_NODES (cgroups)"
    [ "$DISK_FULL_NODE" -eq 0 ] || not_here "DISK_FULL_NODE (tmpfs)"
    [ "$NODE_NETS" != 1 ] || not_here "NODE_NETS=1 (iptables SNAT, JOIN_FETCH=p2p without JOIN_SOURCES=keys)"
    [ "$OUTAGE_NODE" -eq 0 ] || not_here "OUTAGE_NODE (iptables, cgroups)"
    [ "$SAMEPORT_NODE" -eq 0 ] || not_here "SAMEPORT_NODE (iptables, cgroups, network namespaces)"
    if [ "$SAMPLE_SECONDS" -gt 0 ]; then
        echo "sampler: off on $OS_KIND (sampler.py reads /proc)"
        SAMPLE_SECONDS=0
    fi
fi
if [ "$OS_KIND" = windows ]; then
    # the executor is started through executor.sh, and executors are found by name (pkill)
    [ "$CONTRACTS" != 1 ] || not_here "CONTRACTS"
    # Python's "\r\n" line ends would stay in what bash reads from it (keys, master key)
    export PYTHONPATH="$(cygpath -w "$HERE/windows")${PYTHONPATH:+;$PYTHONPATH}"
    # Git Bash has no pkill: the only processes looked up by name are executors, refused above
    pkill() { return 1; }
    # the node of PIDS[i] (the pid of its winproc.py launcher), by its Windows pid
    node_winpid_of() {
        local i
        for i in "${!PIDS[@]}"; do
            if [ "${PIDS[$i]}" = "$1" ]; then cat "$WORK/n$i/node.winpid" 2>/dev/null || true; return; fi
        done
    }
    # a signal from Git Bash ends a native process at once: SIGTERM to a node becomes Ctrl-Break on
    # its console (its graceful stop, as SIGTERM on Linux), SIGKILL also ends it with taskkill; other
    # signals and other processes as before
    kill() {
        local sig=$1 rc=0 p w
        case "$sig" in -TERM|-KILL) ;; *) builtin kill "$@"; return ;; esac
        shift
        for p in "$@"; do
            w=$(node_winpid_of "$p")
            if [ -z "$w" ] || ! builtin kill -0 "$p" 2>/dev/null; then
                builtin kill "$sig" "$p" || rc=$?
            elif [ "$sig" = -TERM ]; then
                python3 "$HERE/winproc.py" stop "$w" || rc=$?
            else
                taskkill //F //PID "$w" > /dev/null 2>&1 || true
                builtin kill -KILL "$p" 2>/dev/null || true
            fi
        done
        return $rc
    }
fi

# official even nodes: refuse what they cannot take part in (see BIN_ALT_OFFICIAL above)
official_node() { [ "$BIN_ALT_OFFICIAL" = 1 ] && alt_node "$1"; }
if [ "$BIN_ALT_OFFICIAL" = 1 ]; then
    refuse() { echo "FAIL: $1 needs a feature the official node lacks (BIN_ALT_OFFICIAL=1: the even nodes are official)"; exit 1; }
    for p in $PRUNED_NODES; do ! official_node "$p" || refuse "pruned storage on n$p"; done
    [ "$JOIN_NODE" -eq 0 ] || [ "$SNAPSHOT_AT" -eq 0 ] || ! official_node "$JOIN_NODE" || refuse "a snapshot import into n$JOIN_NODE"
    [ "$JOIN_FETCH" != p2p ] || ! official_node "$JOIN_NODE" || refuse "a p2p snapshot join into n$JOIN_NODE"
    [ "$SNAPSHOT_AT" -eq 0 ] || [ "$PRUNE_NODE" -eq 0 ] || ! official_node "$PRUNE_NODE" || refuse "a snapshot export from n$PRUNE_NODE"
    [ "$STORAGE_SWITCH_AT" -eq 0 ] || refuse "STORAGE_SWITCH_AT"
    [ "$CONVERT_AT" -eq 0 ] || refuse "CONVERT_AT"
    [ "$INDEX_LOSS_AT" -eq 0 ] || ! official_node "$INDEX_LOSS_NODE" || refuse "INDEX_LOSS on n$INDEX_LOSS_NODE"
    [ "$HASHDB_DAMAGE_AT" -eq 0 ] || ! official_node "$HASHDB_DAMAGE_NODE" || refuse "HASHDB_DAMAGE on n$HASHDB_DAMAGE_NODE"
    [ "$CHECKPOINT_AHEAD_AT" -eq 0 ] || ! official_node "$CHECKPOINT_AHEAD_NODE" || refuse "CHECKPOINT_AHEAD on n$CHECKPOINT_AHEAD_NODE"
    [ "$APPLY_FAIL_AT" -eq 0 ] || ! official_node "$APPLY_FAIL_NODE" || refuse "APPLY_FAIL on n$APPLY_FAIL_NODE"
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do ! official_node "$i" || refuse "snapshot serving on n$i"; done
    [ "$SYNC_CONTRACT_EXECUTION" != 0 ] || refuse "SYNC_CONTRACT_EXECUTION=0"
    if [ -n "$NODE_STORAGE" ]; then
        for i in $(seq 1 "$ALL_NODES"); do
            ! official_node "$i" || [ "${STORE_BACKEND[$i]}" = berkeleydb ] || refuse "NODE_STORAGE ${STORE_BACKEND[$i]} on n$i"
        done
    fi
    if [ "$DPOS_AT" -gt 0 ]; then
        restarted="$RESTART_NODES $CRASH_NODE $TERM_KILL_NODE"
        [ "$CRASH_ALL_AT" -eq 0 ] || refuse "CRASH_ALL_AT with DPOS_AT (order 9 is not kept across a restart)"
        for i in $restarted; do [ "$i" -eq 0 ] || ! official_node "$i" || refuse "a restart of n$i with DPOS_AT (order 9 is not kept across a restart)"; done
    fi
    [ -z "$DB_BACKEND" ] || echo "mixed nodes: the official nodes run BerkeleyDB whatever DB_BACKEND ($DB_BACKEND) says"
fi

# every official node stopped at once: the community nodes alone are left (see OFFICIAL_STOP_AT above)
if [ "$OFFICIAL_STOP_AT" -gt 0 ]; then
    [ "$BIN_ALT_OFFICIAL" = 1 ] || { echo "FAIL: OFFICIAL_STOP_AT needs official even nodes (BIN_ALT_OFFICIAL=1)"; exit 1; }
    [ "$CRASH_ALL_AT" -eq 0 ] && [ "$DPOS_AT" -eq 0 ] && [ "$JOIN_NODE" -eq 0 ] \
        || { echo "FAIL: OFFICIAL_STOP_AT runs without CRASH_ALL_AT, DPOS_AT and a joining node"; exit 1; }
    # the community nodes that could start a bootstrap with the extra keys: MinTrustedNodes is 4
    [ $(( (NODES + 1) / 2 )) -ge 5 ] || { echo "FAIL: OFFICIAL_STOP_AT needs at least 5 community (odd) nodes, NODES >= 9"; exit 1; }
fi
# the community nodes cut off from the running official nodes (see OFFICIAL_PARTITION_AT above)
if [ "$OFFICIAL_PARTITION_AT" -gt 0 ]; then
    [ "$BIN_ALT_OFFICIAL" = 1 ] || { echo "FAIL: OFFICIAL_PARTITION_AT needs official even nodes (BIN_ALT_OFFICIAL=1)"; exit 1; }
    [ "$OS_KIND" = linux ] || { echo "FAIL: OFFICIAL_PARTITION_AT needs Linux (iptables, cgroups)"; exit 1; }
    [ "$OFFICIAL_STOP_AT" -eq 0 ] && [ "$CRASH_ALL_AT" -eq 0 ] && [ "$DPOS_AT" -eq 0 ] && [ "$JOIN_NODE" -eq 0 ] && [ -z "$NET_FAULT" ] \
        || { echo "FAIL: OFFICIAL_PARTITION_AT runs without OFFICIAL_STOP_AT, CRASH_ALL_AT, DPOS_AT, NET_FAULT and a joining node"; exit 1; }
    [ $(( (NODES + 1) / 2 )) -ge 5 ] || { echo "FAIL: OFFICIAL_PARTITION_AT needs at least 5 community (odd) nodes, NODES >= 9"; exit 1; }
fi
[ "$RESOLVE_FORK_AFTER" = 0 ] || [ "$OFFICIAL_PARTITION_AT" -gt 0 ] || { echo "FAIL: RESOLVE_FORK_AFTER needs OFFICIAL_PARTITION_AT"; exit 1; }
if [ "$SPLIT_AT" -gt 0 ]; then
    [ "$OS_KIND" = linux ] || { echo "FAIL: SPLIT_AT needs Linux (iptables, cgroups)"; exit 1; }
    echo "$SPLIT_NODES" | grep -qE '^[0-9]+(,[0-9]+)*$' || { echo "FAIL: SPLIT_AT needs SPLIT_NODES (comma separated)"; exit 1; }
    for i in ${SPLIT_NODES//,/ }; do [ "$i" -ge 1 ] && [ "$i" -le "$NODES" ] || { echo "FAIL: SPLIT_NODES: n$i is not one of n1..n$NODES"; exit 1; }; done
    [ "$(tr ',' '\n' <<<"$SPLIT_NODES" | sort -u | grep -c .)" -lt "$NODES" ] || { echo "FAIL: SPLIT_NODES must leave nodes on the other side"; exit 1; }
    [ "$OFFICIAL_PARTITION_AT" -eq 0 ] && [ "$OFFICIAL_STOP_AT" -eq 0 ] && [ "$CRASH_ALL_AT" -eq 0 ] && [ "$JOIN_NODE" -eq 0 ] && [ -z "$NET_FAULT" ] \
        || { echo "FAIL: SPLIT_AT runs without OFFICIAL_PARTITION_AT, OFFICIAL_STOP_AT, CRASH_ALL_AT, NET_FAULT and a joining node"; exit 1; }
fi
[ "$COMMUNITY_STALL_STARTER" -eq 0 ] || [ "$COMMUNITY_BOOTSTRAP" = config ] \
    || { echo "FAIL: COMMUNITY_STALL_STARTER needs COMMUNITY_BOOTSTRAP=config"; exit 1; }
mapfile -t KEYS < <(python3 "$HERE/gen_keys.py" "$ALL_NODES" "$WORK")
# node number and public key, for partition.py neighbours
for i in $(seq 1 "$ALL_NODES"); do echo "$i ${KEYS[$((i - 1))]}"; done > "$WORK/keys.txt"

if [ "$FUND" = "1" ]; then
    read -r MASTER_SEED MASTER_PUB < <(python3 -c "import base58, nacl.signing; k = nacl.signing.SigningKey.generate(); print(base58.b58encode(bytes(k)).decode(), base58.b58encode(bytes(k.verify_key)).decode())")
    # read by CREDITS_TESTNET builds only: genesis recipient and starter key of this network
    export CS_TESTNET_GENESIS_KEY=$MASTER_PUB CS_TESTNET_STARTER_KEY=$MASTER_PUB
    echo "testnet master key $MASTER_PUB"
fi

# the release ships its executor with the JDK it runs on (ojdkbuild 11.0.4); jdk.path must be a JDK,
# the executor compiles contracts with it
if [ "$CONTRACTS" = "1" ]; then
    EXECUTOR_JDK=$(find "$(dirname "$EXECUTOR_JAR")" -maxdepth 2 -type d -name 'java-11-openjdk-*' | head -1)
    EXECUTOR_JDK=${EXECUTOR_JDK:-${JAVA_HOME:-/usr}}
    echo "contract executor $EXECUTOR_JAR on $EXECUTOR_JDK"
    # the executor compiles contracts in-process with this JDK's javac and its own class path, but a
    # compile error reaches the API only as a dropped connection, so compile them here first
    mkdir -p "$WORK/contract-sources"
    (cd "$HERE" && python3 -c "import contracts, sys; contracts.write_sources(sys.argv[1])" "$WORK/contract-sources")
    [ "$SAMPLE_CONTRACTS" != 1 ] || cp "$REPO"/samples/contracts/*.java "$WORK/contract-sources/"
    for jar in "$EXECUTOR_JAR" ${EXECUTOR_JAR_ALT:+"$EXECUTOR_JAR_ALT"}; do
        if ! "$EXECUTOR_JDK/bin/javac" -parameters -cp "$jar" -d "$WORK/contract-sources" "$WORK"/contract-sources/*.java; then
            echo "FAIL: the test contracts do not compile against the class path of $jar"
            exit 1
        fi
    done
    echo "test contracts compile against the executor's class path"
    # the launch of each jar: the module options of an executor shipped with its core jar, or -jar
    for kind in main alt; do
        jar=$EXECUTOR_JAR
        [ "$kind" = main ] || jar=${EXECUTOR_JAR_ALT:-}
        [ -n "$jar" ] || continue
        if [ -f "$(dirname "$jar")/contract-executor-core.jar" ]; then
            "$REPO/packaging/executor-args.sh" "$EXECUTOR_JDK" "$(dirname "$jar")" > "$WORK/executor-$kind.args"
            echo "executor $jar runs as a Java module (@$WORK/executor-$kind.args)"
        fi
    done
    if [ -n "${EXECUTOR_JAR_ALT:-}" ]; then
        if [ -z "${EXECUTOR_ALT_NODES:-}" ]; then
            EXECUTOR_ALT_NODES=$(seq 2 2 "$ALL_NODES" | paste -sd, -)
        fi
        export EXECUTOR_ALT_NODES
        echo "mixed executors: nodes $EXECUTOR_ALT_NODES run $EXECUTOR_JAR_ALT${EXECUTOR_JAVA_OPTS_ALT:+ (JVM options $EXECUTOR_JAVA_OPTS_ALT)}, the others $EXECUTOR_JAR${EXECUTOR_JAVA_OPTS:+ (JVM options $EXECUTOR_JAVA_OPTS)}"
    fi
fi

# the executor of node i: main or alt (EXECUTOR_ALT_NODES)
executor_kind() {
    if [ -n "${EXECUTOR_JAR_ALT:-}" ] && case ",$EXECUTOR_ALT_NODES," in *",$1,"*) true ;; *) false ;; esac; then
        echo alt
    else
        echo main
    fi
}

# public API on node 1 for fund.py; with CONTRACTS every node gets one (contracts.py compares their
# contract states) and its own executor, started by the node through executor.sh
# the public API port of node i when it has one: 9090 for n1 with FUND or CONTRACTS, else 9100 + i
api_port() {
    if [ "$1" -eq 1 ] && { [ "$FUND" = "1" ] || [ "$CONTRACTS" = "1" ]; }; then echo 9090; else echo $((9100 + $1)); fi
}

api_settings() {
    local i=$1
    if [ "$CONTRACTS" != "1" ]; then
        if [ "$i" -eq "$API_LOAD_NODE" ]; then
            echo "port=$((9100 + i))"
            echo "apiexec_port=0"
            return
        fi
        if [ "$BIN_ALT_OFFICIAL" = 1 ] || is_backfill_node "$i" || { [ "$i" -eq 1 ] && [ -n "${BACKFILL_NODES// /}" ]; }; then
            # every node answers block queries: the official ones are compared with n1 by block hash;
            # so are the nodes that backfill, and n1
            echo "port=$(api_port "$i")"
        else
            echo "port=$([ "$FUND" = "1" ] && [ "$i" -eq 1 ] && echo 9090 || echo 0)"
        fi
        echo "apiexec_port=0"
        return
    fi
    echo "port=$([ "$i" -eq 1 ] && echo 9090 || echo $((9100 + i)))"
    echo "apiexec_port=$((9200 + i))"
    echo "executor_port=$((9300 + i))"
    echo "executor_command=$WORK/n$i/executor.sh"
    echo "executor_multi_instance=true"
    # the token cache behind the Token* API methods (read by builds that have the key)
    { [ "$TOKENS" != "1" ] && [ "$SAMPLE_CONTRACTS" != "1" ]; } || echo "tokens_cache=true"
    # the first contract compile in a fresh JVM takes longer than the 4 s default
    echo "executor_send_timeout=60000"
    echo "executor_receive_timeout=60000"
    # the node asks its new executor for its version every second for this long, and disables it for
    # good if it never answers: dozens of JVMs starting at once on one machine (a power cut, a big
    # network) can take longer than the 7 s default
    echo "executor_check_version_delay=60000"
    cat > "$WORK/n$i/settings.properties" <<PROPS
node.api.host=127.0.0.1
node.api.port=$([ "$i" -eq 1 ] && echo 9090 || echo $((9100 + i)))
contract.executor.port=$((9300 + i))
contract.executor.node.api.port=$((9200 + i))
contract.executor.node.api.host=127.0.0.1
contract.executor.read.client.timeout=0
jdk.path=$EXECUTOR_JDK
PROPS
    local kind jar opts launch
    kind=$(executor_kind "$i")
    if [ "$kind" = alt ]; then jar=$EXECUTOR_JAR_ALT opts=${EXECUTOR_JAVA_OPTS_ALT:-}; else jar=$EXECUTOR_JAR opts=${EXECUTOR_JAVA_OPTS:-}; fi
    if [ -f "$WORK/executor-$kind.args" ]; then launch="@$WORK/executor-$kind.args"; else launch="-jar $jar"; fi
    # the marker lets run.sh stop the executor of a stopped node (followed by a space); the options
    # and the jar's path have no spaces
    printf '#!/bin/sh\ncd "$(dirname "$0")"\nexec "%s" -Xmx384m -XX:MaxMetaspaceSize=256m -Dcs.testnet.node=n%s %s%s >> executor.log 2>&1\n' \
        "$EXECUTOR_JDK/bin/java" "$i" "${opts:+$opts }" "$launch" > "$WORK/n$i/executor.sh"
    chmod +x "$WORK/n$i/executor.sh"
}

# the [storage] section of node i: pruning, backend and checkpoint frequency
storage_section() {
    local i=$1 backend="" lines=""
    case "$DB_BACKEND" in
        "") ;;
        mixed) backend=$(echo berkeleydb lmdb rocksdb | cut -d' ' -f$(( (i - 1) % 3 + 1 ))) ;;
        *) backend=$DB_BACKEND ;;
    esac
    if [ -n "$NODE_STORAGE" ]; then
        backend=${STORE_BACKEND[$i]:-}
        # the other joining nodes, past the list: as the first one
        if [ -z "$backend" ] && is_joiner "$i"; then backend=${STORE_BACKEND[$JOIN_NODE]:-}; fi
    fi
    if [[ " $PRUNED_NODES " == *" $i "* ]]; then
        [ -z "$NODE_STORAGE" ] && { [ -z "$backend" ] || [ "$DB_BACKEND" = mixed ]; } && backend=lmdb
        # pruning follows the periodic checkpoints only: it starts at #2000; a checkpoint a minute as
        # well, so that kills of a pruned node land right after one
        lines="checkpoint_every=1000\ncheckpoint_every_minutes=1\ncheckpoint_keep=2\nprune_keep_blocks=300\n"
    elif [ "$i" -eq "$CRASH_NODE" ] || { [ "$CHECKPOINT_AHEAD_AT" -gt 0 ] && [ "$i" -eq "$CHECKPOINT_AHEAD_NODE" ]; }; then
        # frequent checkpoints (checkpoint_every is at least 1000 blocks, so one a minute as well), so
        # that the kills hit the moments right after one
        lines="checkpoint_every=1000\ncheckpoint_every_minutes=1\ncheckpoint_keep=3\n"
    fi
    if [ "$JOIN_FETCH" = p2p ] && [[ ",$SNAPSHOT_SERVE_NODES,$SNAPSHOT_LATE_SERVE_NODES," == *",$i,"* ]]; then
        # a joiner needs JOIN_MIN_SOURCES sources on one block: a serving node builds its snapshots
        # from the checkpoints every 1'000 blocks only, not from the minute ones of a pruned node
        lines=${lines//checkpoint_every_minutes=1\\n/}
    fi
    if [[ ",$SNAPSHOT_SERVE_NODES,$SNAPSHOT_LATE_SERVE_NODES," == *",$i,"* ]] && [[ "$lines" != *checkpoint_every=* ]]; then
        # a serving node builds its snapshots from the periodic checkpoints
        lines="${lines}checkpoint_every=1000\ncheckpoint_keep=2\n"
    fi
    [ -n "$backend" ] && lines="${lines}db_backend=$backend\n"
    # the backfill settings of a joiner that backfills (n6 gets them at the storage switch)
    if is_backfill_node "$i" && is_joiner "$i"; then
        [ -z "$BACKFILL_RATE" ] || lines="${lines}backfill_rate=$BACKFILL_RATE\n"
        [ -z "$BACKFILL_BATCH" ] || lines="${lines}backfill_batch=$BACKFILL_BATCH\n"
        [ -z "$BACKFILL_PER_TURN" ] || lines="${lines}backfill_store_per_turn=$BACKFILL_PER_TURN\n"
    fi
    [ -n "$lines" ] && printf "\n[storage]\n$lines"
    return 0
}

# the [snapshot] section of node i: no fetch at a start on an empty database (every node of this
# network starts on one), but the joining node's with JOIN_FETCH=p2p; serve=on on the serving nodes.
# The official nodes have no such section
snapshot_section() {
    local i=$1
    official_node "$i" && return 0
    printf "\n[snapshot]\n"
    if [ "$JOIN_FETCH" = p2p ] && is_joiner "$i"; then
        printf "fetch=auto\nmin_sources=%s\nfetch_wait=%s\nfetch_fallback=%s\n" "$JOIN_MIN_SOURCES" "$JOIN_WAIT" "$JOIN_FALLBACK"
        [ "$JOIN_FETCH_RATE" -eq 0 ] || printf "fetch_rate_kbps=%s\n" "$JOIN_FETCH_RATE"
        if [ "$JOIN_SOURCES" = keys ]; then
            local keys=""
            for j in ${SNAPSHOT_SERVE_NODES//,/ } ${SNAPSHOT_LATE_SERVE_NODES//,/ }; do keys="$keys${keys:+,}${KEYS[$((j - 1))]}"; done
            printf "sources=%s\n" "$keys"
        fi
    else
        printf "fetch=off\n"
    fi
    if [[ ",$SNAPSHOT_SERVE_NODES," == *",$i,"* ]]; then printf "serve=on\n"; fi
    return 0
}

for i in $(seq 1 "$ALL_NODES"); do
    dir="$WORK/n$i"
    : > "$dir/hosts.txt"
    : > "$dir/trusted.txt"
    for j in $(seq 1 "$NODES"); do
        ! is_initial "$j" || echo "${KEYS[$((j - 1))]}" >> "$dir/trusted.txt"
        [ "$j" -ne "$i" ] && echo "$(pub_ip "$j"):$((BASE_PORT + j)) ${KEYS[$((j - 1))]}" >> "$dir/hosts.txt"
    done
    cat > "$dir/config.ini" <<CFG
[params]
hosts_filename=hosts.txt
init_trusted_filename=trusted.txt
ipv6=false
traverse_nat=false
min_neighbours=1
max_neighbours=16
sync_contract_execution=$([ "$SYNC_CONTRACT_EXECUTION" = 0 ] && echo false || echo true)
round_elapse_time=$ROUND_ELAPSE_MS

[host_input]
ip=$(node_ip "$i")
port=$((BASE_PORT + i))

[api]
$(api_settings "$i")
ajax_port=0
diag_port=$((9400 + i))
$(storage_section "$i")
$(snapshot_section "$i")

[Core]
Filter="%Severity% >= info"

[Sinks.file]
Destination=TextFile
FileName=node.log
AutoFlush=true
Append=true
Format="[%TimeStamp%] %Severity% %Message%"
CFG
done

# COMMUNITY_BOOTSTRAP=trusted: each community node lists every community node among its initial
# confidants, next to the genesis ones; the official nodes keep the genesis list
if [ "$OFFICIAL_STOP_AT" -gt 0 ] && [ "$COMMUNITY_BOOTSTRAP" = trusted ]; then
    for i in $(seq 1 "$NODES"); do
        official_node "$i" && continue
        for j in $(seq 1 "$NODES"); do
            is_initial "$j" || official_node "$j" || echo "${KEYS[$((j - 1))]}" >> "$WORK/n$i/trusted.txt"
        done
    done
    echo "official stop: the community nodes list $(grep -c . "$WORK/n1/trusted.txt") initial confidants, the official nodes $TRUSTED_NODES"
fi

# COMMUNITY_BOOTSTRAP=config: the community bootstrap fallback on every node of this build, listing
# every node of this build (the official nodes, even, have no such option); default: the same list in
# each node's community_bootstrap.txt, as the packages ship it, and no section in config.ini
if [ "$COMMUNITY_BOOTSTRAP" = config ] || [ "$COMMUNITY_BOOTSTRAP" = default ]; then
    listed=""
    for j in $(seq 1 "$NODES"); do alt_node "$j" || listed="$listed${listed:+,}${KEYS[$((j - 1))]}"; done
    # COMMUNITY_STALL_STARTER: the node of this build with the lowest key (bytes, as cs::PublicKey
    # compares) starts the community table; it waits less than the others
    if [ "$COMMUNITY_STALL_STARTER" -gt 0 ]; then
        COMMUNITY_STARTER=$(for j in $(seq 1 "$NODES"); do alt_node "$j" || echo "$j ${KEYS[$((j - 1))]}"; done \
            | python3 -c 'import sys, base58; print(min((base58.b58decode(k), int(j)) for j, k in (l.split() for l in sys.stdin))[1])')
    fi
    for i in $(seq 1 "$NODES"); do
        alt_node "$i" && continue
        stall=$COMMUNITY_STALL_MINUTES
        [ "$i" -ne "$COMMUNITY_STARTER" ] || stall=$COMMUNITY_STALL_STARTER
        if [ "$COMMUNITY_BOOTSTRAP" = default ]; then
            { echo "# community nodes of this test network"; tr ',' '\n' <<<"$listed"; } > "$WORK/n$i/community_bootstrap.txt"
        else
            printf '\n[community_bootstrap]\nconfidants=%s\nstall_minutes=%s\n' "$listed" "$stall" >> "$WORK/n$i/config.ini"
        fi
    done
    echo "community bootstrap ($COMMUNITY_BOOTSTRAP): on in every node of this build, $(tr ',' '\n' <<<"$listed" | grep -c .) keys listed, stall_minutes=$COMMUNITY_STALL_MINUTES" \
        "$([ "$COMMUNITY_STARTER" -eq 0 ] || echo "(n$COMMUNITY_STARTER, the starter: $COMMUNITY_STALL_STARTER)")"
fi

# test-build hooks of a forged or corrupt snapshot source, and the joiner's list of serving nodes
[ "$FORGE_NODE" -eq 0 ] || : > "$WORK/n$FORGE_NODE/testnet-forge-snapshot"
[ "$CORRUPT_NODE" -eq 0 ] || : > "$WORK/n$CORRUPT_NODE/testnet-corrupt-pieces"
if [ "$JOIN_SOURCES" = file ]; then
    for j in ${SNAPSHOT_SERVE_NODES//,/ } ${SNAPSHOT_LATE_SERVE_NODES//,/ }; do
        echo "$(node_ip "$j"):$((BASE_PORT + j)) ${KEYS[$((j - 1))]}" >> "$WORK/n$JOIN_NODE/snapshot_sources.txt"
    done
fi

# the package version a node of this build reports (diagnostic API, GetNodeInfo communityVersion):
# the first line of VERSION in its working directory, as in a package
CI_VERSION=4.2.532-community.ci
for i in $(seq 1 "$ALL_NODES"); do
    alt_node "$i" || printf '%s\n' "$CI_VERSION" > "$WORK/n$i/VERSION"
done

# the binary node i runs
bin_of() {
    if alt_node "$1"; then echo "$BIN_ALT"; else echo "$BIN"; fi
}

start_node() {
    local i=$1
    # core dumps (see core_pattern in the workflow) let a crash be traced afterwards
    local bin=$BIN
    if alt_node "$i"; then bin=$BIN_ALT; fi
    local extra_var="EXTRA_ARGS_$i"
    if [ "$OS_KIND" = windows ]; then
        # a console of its own, so that it can be stopped gracefully (see kill above); PIDS[i] is the
        # launcher's pid, which ends with the node's exit code
        rm -f "$WORK/n$i/node.winpid"
        (cd "$WORK/n$i" && exec python3 "$HERE/winproc.py" run node.winpid "$bin" --db-path db --config-file config.ini ${!extra_var:-} </dev/null >> stdout.log 2>&1) &
        PIDS[$i]=$!
        return 0
    fi
    # the outage node joins its cgroup before it starts: a socket belongs to the cgroup its process was
    # in when it opened it, and the node opens its UDP socket within milliseconds ($BASHPID read before
    # the pipe: on its left side it is the pid of that side's own subshell)
    local early_cg=""
    if [ "$i" -eq "$OUTAGE_NODE" ] || [ "$i" -eq "$SAMEPORT_NODE" ]; then
        early_cg="/sys/fs/cgroup/cstest-$i"
        sudo mkdir -p "$early_cg"
    fi
    (cd "$WORK/n$i" && ulimit -c unlimited \
        && { [ -z "$early_cg" ] || { me=$BASHPID; echo "$me" | sudo tee "$early_cg/cgroup.procs" > /dev/null; } || echo "could not move n$i to its cgroup" >&2; } \
        && { [ "$i" -ne "$RESET_NODE" ] || export CS_TEST_RESET_AT_SEQ="$RESET_AT_SEQ"; } \
        && { [ "$i" -ne "$PARTIAL_NODE" ] || export CS_TEST_DROP_ROUNDS="$PARTIAL_AT,$PARTIAL_PCT"; } \
        && { [ "$i" -ne "$BADSIGS_NODE" ] || export CS_TEST_BAD_ROUND_SIGS="$BADSIGS_AT,$BADSIGS_PCT"; } \
        && { [ "$i" -ne "$LATE_NODE" ] || export CS_TEST_LATE_ROUNDS="$LATE_AT,$LATE_PCT"; } \
        && { [ "$i" -ne "$LATE_NODE" ] || [ "$LATE_EXPECT" != official ] || export CS_TEST_NO_LATE_ASK=1; } \
        && exec "$bin" --db-path db --config-file config.ini ${!extra_var:-} </dev/null >> stdout.log 2>&1) &
    PIDS[$i]=$!
    # a slow or faulty node runs in its own cgroup: a CPU quota for a slow one, and its packets are
    # marked for the network fault (its executor, started later, inherits the cgroup)
    if [[ ",$SLOW_NODES,$NET_FAULT_NODES," == *",$i,"* ]] || [ "$OFFICIAL_PARTITION_AT" -gt 0 ] || [ "$SPLIT_AT" -gt 0 ]; then
        sudo mkdir -p "/sys/fs/cgroup/cstest-$i"
        if [[ ",$SLOW_NODES," == *",$i,"* ]]; then
            echo "$((SLOW_CPU * 1000)) 100000" | sudo tee "/sys/fs/cgroup/cstest-$i/cpu.max" > /dev/null
        fi
        echo "${PIDS[$i]}" | sudo tee "/sys/fs/cgroup/cstest-$i/cgroup.procs" > /dev/null \
            || echo "could not move n$i to its cgroup"
    fi
}

# tc netem on the loopback: a 4th band of a prio qdisc holds the fault. Everything a faulty node
# sends (marked by its cgroup) goes there, and so does everything sent to its p2p port (UDP and the
# TCP connections other nodes open to it)
net_fault_on() {
    sudo tc qdisc add dev lo root handle 1: prio bands 4 priomap 1 2 2 2 1 2 0 0 1 1 1 1 1 1 1 1
    sudo tc qdisc add dev lo parent 1:4 handle 40: netem $NETEM
    sudo tc filter add dev lo parent 1:0 protocol ip prio 1 handle 0x40 fw flowid 1:4
    for i in ${NET_FAULT_NODES//,/ }; do
        sudo iptables -t mangle -A OUTPUT -m cgroup --path "cstest-$i" -j MARK --set-mark 0x40 \
            || echo "net fault: cannot mark the packets of n$i (no xt_cgroup), only those sent to it"
        sudo tc filter add dev lo parent 1:0 protocol ip prio 2 u32 \
            match ip dport $((BASE_PORT + i)) 0xffff flowid 1:4
    done
}
net_fault_off() {
    sudo tc qdisc del dev lo root 2>/dev/null || true
    sudo iptables -t mangle -F OUTPUT 2>/dev/null || true
}
# OFFICIAL_PARTITION_AT, SPLIT_AT: nothing passes between a node of side $1 and one of side $2 (lists
# of node numbers), both ways. UDP by the p2p ports (a node sends its datagrams from its own port), TCP
# by the sender's cgroup and the receiver's p2p port. What a node sends back on a connection the other
# side opened goes to an ephemeral port that no rule names, so the connections open at the cut are
# closed (ss -K, every TCP connection on a p2p port, both sides redial): otherwise they went on
# carrying data one way until they timed out, and blocks of one side reached the other for minutes
# after the cut (forks 100+ blocks above it, or none at all)
partition_on() {
    local i j lo=$((BASE_PORT + 1)) hi=$((BASE_PORT + ALL_NODES)) closed
    partition_off  # a chain left by an earlier cut: -N would fail, and its rules would stay
    sudo iptables -N CSPART
    sudo iptables -I OUTPUT 1 -o lo -j CSPART
    for i in $1; do
        for j in $2; do
            sudo iptables -A CSPART -p udp --sport $((BASE_PORT + i)) --dport $((BASE_PORT + j)) -j DROP
            sudo iptables -A CSPART -p udp --sport $((BASE_PORT + j)) --dport $((BASE_PORT + i)) -j DROP
            sudo iptables -A CSPART -p tcp -m cgroup --path "cstest-$i" --dport $((BASE_PORT + j)) -j DROP \
                || echo "partition: no cgroup match, TCP from n$i to n$j still passes"
            sudo iptables -A CSPART -p tcp -m cgroup --path "cstest-$j" --dport $((BASE_PORT + i)) -j DROP \
                || echo "partition: no cgroup match, TCP from n$j to n$i still passes"
        done
    done
    closed=$(sudo ss -tnH state established "( sport >= :$lo and sport <= :$hi ) or ( dport >= :$lo and dport <= :$hi )" 2>/dev/null | wc -l || true)
    sudo ss -tnK state established "( sport >= :$lo and sport <= :$hi ) or ( dport >= :$lo and dport <= :$hi )" > /dev/null 2>&1 \
        || echo "partition: ss -K failed, the TCP connections open at the cut stay open"
    echo "partition: $closed TCP connection end(s) on p2p ports closed at the cut"
}
partition_off() {
    sudo iptables -D OUTPUT -o lo -j CSPART 2>/dev/null || true
    sudo iptables -F CSPART 2>/dev/null || true
    sudo iptables -X CSPART 2>/dev/null || true
}
partition_stats() {
    sudo iptables -L CSPART -v -x -n 2>/dev/null | awk 'NR > 2 { p += $1 } END { print p + 0 }'
}
node_nets_on() {
    for i in $(seq 1 "$ALL_NODES"); do
        sudo iptables -t nat -A POSTROUTING -o lo -p udp --sport $((BASE_PORT + i)) -j SNAT --to-source "$(node_ip "$i")" \
            || { echo "FAIL: cannot give n$i the source address $(node_ip "$i")"; exit 1; }
    done
    echo "node nets: n1..n$ALL_NODES send their p2p datagrams from 127.0.<i>.1"
}
node_nets_off() {
    sudo iptables -t nat -F POSTROUTING 2>/dev/null || true
}
net_fault_stats() {
    sudo tc -s qdisc show dev lo 2>/dev/null | grep -A1 netem | tail -1 | sed 's/^ *//'
}
# OUTAGE_NAT: everything the outage node starts (TCP connections, datagrams) leaves from its public
# address; what others start towards it keeps the address they used (conntrack), as through a NAT
# with its p2p port forwarded
outage_nat_on() {
    local n=${2:-$OUTAGE_NODE}
    sudo iptables -t nat -A POSTROUTING -o lo -m cgroup --path "cstest-$n" -j SNAT --to-source "$1" \
        || { echo "FAIL: cannot give n$n the public address $1 (no cgroup match in the nat table)"; exit 1; }
}
outage_nat_off() {
    sudo iptables -t nat -F POSTROUTING 2>/dev/null || true
}
# OUTAGE_NODE: nothing it sends and nothing sent to it passes (dropped in OUTPUT, the loopback's only
# way: the sender sees no reset)
outage_on() {
    local i=$OUTAGE_NODE
    outage_off
    sudo iptables -N CSOUTAGE
    sudo iptables -I OUTPUT 1 -o lo -j CSOUTAGE
    sudo iptables -A CSOUTAGE -m cgroup --path "cstest-$i" -j DROP \
        || { echo "FAIL: no cgroup match, the outage cannot stop what n$i sends"; exit 1; }
    if [ "$OUTAGE_NAT" = 1 ]; then
        sudo iptables -A CSOUTAGE -d "127.0.$i.1" -j DROP
    else
        sudo iptables -A CSOUTAGE -p udp --dport $((BASE_PORT + i)) -j DROP
        sudo iptables -A CSOUTAGE -p tcp --dport $((BASE_PORT + i)) -j DROP
    fi
}
outage_off() {
    sudo iptables -D OUTPUT -o lo -j CSOUTAGE 2>/dev/null || true
    sudo iptables -F CSOUTAGE 2>/dev/null || true
    sudo iptables -X CSOUTAGE 2>/dev/null || true
}
outage_stats() {
    sudo iptables -L CSOUTAGE -v -x -n 2>/dev/null | awk 'NR > 2 { p += $1 } END { print p + 0 }'
}
# OUTAGE_NEW_ADDRESS: the old public address stays dead, the node leaves from a new one, and the NAT
# forgets the mappings of the old one (its connections and datagram flows)
outage_new_address() {
    local i=$OUTAGE_NODE
    outage_nat_off
    outage_nat_on "127.0.$i.2"
    sudo iptables -N CSOLDADDR
    sudo iptables -I OUTPUT 1 -o lo -j CSOLDADDR
    sudo iptables -A CSOLDADDR -d "127.0.$i.1" -j DROP
    sudo conntrack -D -q "127.0.$i.1" > /dev/null 2>&1 || true
    sudo conntrack -D -d "127.0.$i.1" > /dev/null 2>&1 || true
}
outage_new_address_off() {
    sudo iptables -D OUTPUT -o lo -j CSOLDADDR 2>/dev/null || true
    sudo iptables -F CSOLDADDR 2>/dev/null || true
    sudo iptables -X CSOLDADDR 2>/dev/null || true
}
# SAMEPORT_NODE: the second node behind the NAT lives in the network namespace csnas (10.232.0.3,
# router 10.232.0.1 on the host). In the namespace, the p2p ports of 127.x are the host's; on the host,
# what it sends arrives at 127.0.0.1 from the public address 127.0.<i>.1 (another source port when the
# first node already uses its own for the same peer, as a NAT does), and the answers find their way
# back through conntrack. The public address with the p2p port reaches the first node only
SAMEPORT_DIR=""
SAMEPORT_PID=""
sameport_ns_on() {
    local pub=$1
    sudo ip netns add csnas
    sudo ip link add csnas0 type veth peer name csnas1
    sudo ip link set csnas1 netns csnas
    sudo ip addr add 10.232.0.1/24 dev csnas0
    sudo ip link set csnas0 up
    sudo ip netns exec csnas ip addr add 10.232.0.3/24 dev csnas1
    sudo ip netns exec csnas ip link set csnas1 up
    sudo ip netns exec csnas ip link set lo up
    sudo ip netns exec csnas ip route add default via 10.232.0.1
    sudo sysctl -qw net.ipv4.conf.all.route_localnet=1 net.ipv4.conf.csnas0.route_localnet=1
    sudo ip netns exec csnas sysctl -qw net.ipv4.conf.all.route_localnet=1 net.ipv4.conf.csnas1.route_localnet=1
    local proto
    for proto in tcp udp; do
        sudo ip netns exec csnas iptables -t nat -A OUTPUT -d 127.0.0.0/8 -p $proto --dport $BASE_PORT:$((BASE_PORT + 99)) \
            -j DNAT --to-destination 10.232.0.1
    done
    sudo ip netns exec csnas iptables -t nat -A POSTROUTING -o csnas1 -j SNAT --to-source 10.232.0.3
    sudo iptables -t nat -A PREROUTING -i csnas0 -d 10.232.0.1 -j DNAT --to-destination 127.0.0.1
    sudo iptables -t nat -A INPUT -s 10.232.0.3 -j SNAT --to-source "$pub"
}
sameport_ns_off() {
    if [ -n "$SAMEPORT_PID" ]; then
        sudo ip netns pids csnas 2>/dev/null | xargs -r sudo kill -TERM 2>/dev/null || true
        for _ in $(seq 1 30); do [ -z "$(sudo ip netns pids csnas 2>/dev/null)" ] && break; sleep 1; done
        sudo ip netns pids csnas 2>/dev/null | xargs -r sudo kill -KILL 2>/dev/null || true
    fi
    sudo iptables -t nat -D PREROUTING -i csnas0 -d 10.232.0.1 -j DNAT --to-destination 127.0.0.1 2>/dev/null || true
    sudo iptables -t nat -D INPUT -s 10.232.0.3 -j SNAT --to-source "127.0.$SAMEPORT_NODE.1" 2>/dev/null || true
    sudo ip link del csnas0 2>/dev/null || true
    sudo ip netns del csnas 2>/dev/null || true
}
# its directory, key and configuration: the first node's, with its own key, private address and the
# first node in its hosts (at the public address)
sameport_prepare() {
    local a=$SAMEPORT_NODE dir
    dir="$WORK/n$((NODES + 1))"
    SAMEPORT_DIR=$dir
    mkdir -p "$dir"
    SAMEPORT_KEY=$(python3 - "$dir" <<'PY2'
import os, sys, base58, nacl.signing
key = nacl.signing.SigningKey.generate()
public = bytes(key.verify_key)
open(os.path.join(sys.argv[1], "NodePublic.txt"), "w").write(base58.b58encode(public).decode())
open(os.path.join(sys.argv[1], "NodePrivate.txt"), "w").write(base58.b58encode(bytes(key) + public).decode())
print(base58.b58encode(public).decode())
PY2
)
    cp "$WORK/n$a/trusted.txt" "$dir/trusted.txt"
    { cat "$WORK/n$a/hosts.txt"; echo "$(pub_ip "$a"):$((BASE_PORT + a)) ${KEYS[$((a - 1))]}"; } > "$dir/hosts.txt"
    sed -E 's/^ip=.*/ip=10.232.0.3/' "$WORK/n$a/config.ini" > "$dir/config.ini"
}
sameport_start() {
    local dir=$SAMEPORT_DIR
    sudo ip netns exec csnas sudo -u "#$(id -u)" -g "#$(id -g)" env "PATH=$PATH" "HOME=$HOME" \
        ${CS_TESTNET_GENESIS_KEY:+"CS_TESTNET_GENESIS_KEY=$CS_TESTNET_GENESIS_KEY"} \
        ${CS_TESTNET_STARTER_KEY:+"CS_TESTNET_STARTER_KEY=$CS_TESTNET_STARTER_KEY"} \
        bash -c "cd '$dir' && { ulimit -c unlimited 2>/dev/null || true; } && exec '$BIN' --db-path db --config-file config.ini </dev/null >> stdout.log 2>&1" &
    SAMEPORT_PID=$!
}

stop_all() {
    # the sampler's last sample still sees the nodes running
    if [ -n "${SAMPLER_PID:-}" ]; then
        kill -TERM "$SAMPLER_PID" 2>/dev/null || true
        for _ in $(seq 1 20); do kill -0 "$SAMPLER_PID" 2>/dev/null || break; sleep 1; done
        kill -KILL "$SAMPLER_PID" 2>/dev/null || true
        wait "$SAMPLER_PID" 2>/dev/null || true
    fi
    [ -z "${API_LOAD_PID:-}" ] || kill -TERM "$API_LOAD_PID" 2>/dev/null || true
    [ -z "${JOIN_KILL_PID:-}" ] || kill "$JOIN_KILL_PID" 2>/dev/null || true
    for i in $(seq 1 "$ALL_NODES"); do
        [ -n "${PIDS[$i]:-}" ] && kill -TERM "${PIDS[$i]}" 2>/dev/null || true
    done
    sleep 15
    for i in $(seq 1 "$ALL_NODES"); do
        [ -n "${PIDS[$i]:-}" ] && kill -KILL "${PIDS[$i]}" 2>/dev/null || true
    done
    pkill -f "cs.testnet.node=" 2>/dev/null || true
    if [ "$DISK_FULL_NODE" -gt 0 ]; then
        sudo umount "$WORK/n$DISK_FULL_NODE/db" 2>/dev/null || true
    fi
    for i in ${SLOW_NODES//,/ }; do
        echo "slow node n$i: $(tr '\n' ' ' < "/sys/fs/cgroup/cstest-$i/cpu.stat" 2>/dev/null || echo 'no cgroup')"
    done
    if [ "${net_fault_at:-0}" -gt 0 ] && [ "${net_fault_done:-1}" -eq 0 ]; then
        echo "net fault: until the end ($(net_fault_stats))"
    fi
    [ -z "$NET_FAULT" ] || net_fault_off
    [ "$OFFICIAL_PARTITION_AT" -eq 0 ] && [ "$SPLIT_AT" -eq 0 ] || partition_off
    [ "$NODE_NETS" != 1 ] || node_nets_off
    if [ "$OUTAGE_NODE" -gt 0 ]; then outage_off; outage_new_address_off; [ "$OUTAGE_NAT" != 1 ] || outage_nat_off; fi
    if [ "$SAMEPORT_NODE" -gt 0 ]; then sameport_ns_off; outage_nat_off; fi
    [ -z "${GARBAGE_PID:-}" ] || kill "$GARBAGE_PID" 2>/dev/null || true
    [ -z "${INFLATED_PID:-}" ] || kill "$INFLATED_PID" 2>/dev/null || true
    [ ! -f "$WORK/resources-summary.txt" ] || cat "$WORK/resources-summary.txt"
}
trap stop_all EXIT

# last written sequence a node reported (WithDelimiters prints 1'234)
seq_of() {
    grep -ah 'Last written sequence = ' "$WORK/n$1"/node.log "$WORK/n$1"/stdout.log 2>/dev/null \
        | tail -1 | sed -E "s/.*Last written sequence = ([0-9']+).*/\1/" | tr -d "'" || true
}

# stop node i cleanly, start it once without peers (another port, no hosts) so that its start-up
# STATE DIGEST is the digest of its head, and stop it again
digest_offline() {
    local i=$1 dir="$WORK/n$1" before
    # this runs in a subshell ($(...)): wait cannot wait for the node, which is not its child
    kill -TERM "${PIDS[$i]}"
    for _ in $(seq 1 180); do kill -0 "${PIDS[$i]}" 2>/dev/null || break; sleep 1; done
    pkill -f "cs.testnet.node=n$i " 2>/dev/null || true
    # an empty hosts file stops the node ("No hosts specified"): one host nobody listens on
    echo "127.0.0.1:9 11111111111111111111111111111111" > "$dir/hosts-none.txt"
    awk -v port=$((BASE_PORT + 500 + i)) '
        /^\[/ { section = $0 }
        /^hosts_filename=/ { print "hosts_filename=hosts-none.txt"; next }
        section == "[host_input]" && /^port=/ { print "port=" port; next }
        { print }' "$dir/config.ini" > "$dir/config-offline.ini"
    # the start-up line only ("... wallets <n>" at the end), not the checkpoint lines
    local startup='STATE DIGEST #[0-9]+ [0-9A-Fa-f]+ wallets [0-9]+ *$'
    before=$(grep -acE "$startup" "$dir/node.log" || true)
    (cd "$dir" && exec "$BIN" --db-path db --config-file config-offline.ini </dev/null >> stdout.log 2>&1) &
    local pid=$! deadline=$(( $(date +%s) + 300 ))
    while [ "$(grep -acE "$startup" "$dir/node.log" || true)" -le "${before:-0}" ] && [ "$(date +%s)" -lt "$deadline" ]; do
        sleep 2
    done
    kill -TERM "$pid"; wait "$pid" 2>/dev/null || true
    for _ in $(seq 1 180); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    pkill -f "[c]ontract-executor.*n$i/" 2>/dev/null || true
    if [ "$(grep -acE "$startup" "$dir/node.log" || true)" -le "${before:-0}" ]; then
        echo "FAIL: n$i logged no start-up digest without peers" >&2
        return 1
    fi
    grep -aE "$startup" "$dir/node.log" | tail -1 | sed 's/^.*STATE DIGEST/STATE DIGEST/'
}

# the lowest sequence among the nodes of the restart test
# a SIGKILLed node leaves its executor JVM running (it has no death signal), still bound to its port
kill_executor() {
    pkill -KILL -f "cs.testnet.node=n$1 " 2>/dev/null || true
}

# the calls after the restart (contracts.py --wait-file) go once the nodes stopped by the restart
# test and by a power cut are back and 30 blocks past it, and the lowest node is at CONTRACTS_AFTER_AT
contracts_go_ready() {
    { [ "$RESTART_AT" -eq 0 ] || { [ "$restarted" -eq 1 ] && [ "$(restarted_seq)" -ge $((stopped_at + 30)) ]; }; } \
        && { [ "$CRASH_ALL_AT" -eq 0 ] || { [ "$crashed_all" -eq 1 ] && [ "$min" -ge $((CRASH_ALL_AT + 30)) ]; }; } \
        && [ "$min" -ge "$CONTRACTS_AFTER_AT" ]
}

restarted_seq() {
    local low="" s
    for i in $RESTART_NODES; do
        s=$(seq_of "$i"); s=${s:-0}
        if [ -z "$low" ] || [ "$s" -lt "$low" ]; then low=$s; fi
    done
    echo "${low:-0}"
}

if [ "$DISK_FULL_NODE" -gt 0 ]; then
    mkdir -p "$WORK/n$DISK_FULL_NODE/db"
    sudo mount -t tmpfs -o "size=${DISK_TMPFS_MB}m" tmpfs "$WORK/n$DISK_FULL_NODE/db"
    sudo chown "$(id -u):$(id -g)" "$WORK/n$DISK_FULL_NODE/db"
    echo "disk-full test: n$DISK_FULL_NODE block DB on a ${DISK_TMPFS_MB} MB tmpfs"
fi

if [ "$NODE_NETS" = 1 ]; then
    node_nets_on
fi
if [ "$OUTAGE_NODE" -gt 0 ]; then
    [ "$OUTAGE_NODE" -le "$NODES" ] || { echo "FAIL: OUTAGE_NODE=$OUTAGE_NODE is not a node of this network"; exit 1; }
    [ "$NODE_NETS" != 1 ] || [ "$OUTAGE_NAT" != 1 ] || { echo "FAIL: OUTAGE_NAT runs without NODE_NETS=1"; exit 1; }
    [ "$OUTAGE_NEW_ADDRESS" != 1 ] || [ "$OUTAGE_NAT" = 1 ] || { echo "FAIL: OUTAGE_NEW_ADDRESS needs OUTAGE_NAT=1"; exit 1; }
    if [ "$OUTAGE_NEW_ADDRESS" = 1 ] && ! command -v conntrack > /dev/null; then
        sudo apt-get install -y -qq conntrack > /dev/null || { echo "FAIL: OUTAGE_NEW_ADDRESS needs conntrack"; exit 1; }
    fi
    if [ "$OUTAGE_NAT" = 1 ]; then
        # the cgroup exists before the node starts, so that its first datagram leaves from the public address
        sudo mkdir -p "/sys/fs/cgroup/cstest-$OUTAGE_NODE"
        outage_nat_on "127.0.$OUTAGE_NODE.1"
        echo "outage: n$OUTAGE_NODE behind a NAT: private address $(node_ip "$OUTAGE_NODE"), public address 127.0.$OUTAGE_NODE.1"
    fi
fi
if [ "$SAMEPORT_NODE" -gt 0 ]; then
    [ "$SAMEPORT_NODE" -le "$NODES" ] || { echo "FAIL: SAMEPORT_NODE=$SAMEPORT_NODE is not a node of this network"; exit 1; }
    [ "$NODE_NETS" != 1 ] && [ "$OUTAGE_NODE" -eq 0 ] && [ "$JOIN_NODE" -eq 0 ] \
        || { echo "FAIL: SAMEPORT_NODE runs without NODE_NETS=1, OUTAGE_NODE and a joining node"; exit 1; }
    ! alt_node "$SAMEPORT_NODE" || { echo "FAIL: SAMEPORT_NODE=$SAMEPORT_NODE runs BIN_ALT: take an odd node"; exit 1; }
    sudo mkdir -p "/sys/fs/cgroup/cstest-$SAMEPORT_NODE"
    outage_nat_on "127.0.$SAMEPORT_NODE.1" "$SAMEPORT_NODE"
    sameport_ns_on "127.0.$SAMEPORT_NODE.1"
    sameport_prepare
    echo "same port: n$SAMEPORT_NODE behind a NAT (private address $(node_ip "$SAMEPORT_NODE"), public address" \
        "127.0.$SAMEPORT_NODE.1, port $((BASE_PORT + SAMEPORT_NODE)) forwarded to it); n$((NODES + 1)) ($SAMEPORT_KEY) starts" \
        "behind the same NAT at sequence $SAMEPORT_AT with the same port, not forwarded"
fi
for i in $(seq 1 "$NODES"); do start_node "$i"; done
echo "started $NODES nodes in $WORK"
SAMPLER_PID=
if [ "$SAMPLE_SECONDS" -gt 0 ]; then
    python3 "$HERE/sampler.py" "$WORK" "$SAMPLE_SECONDS" "$WORK/resources.tsv" --nodes "$NODES" \
        --summary-file "$WORK/resources-summary.txt" > "$WORK/sampler.log" 2>&1 &
    SAMPLER_PID=$!
fi

deadline=$(( $(date +%s) + TIMEOUT_MIN * 60 ))
restarted=0
stopped_at=0
crashes=0
term_kills=0
term_kill_next=0
term_kill_during_save=0
crash_wait_qs=""
crash_next=0
crashed_all=0
FUND_PID=
CONTRACTS_PID=
TOKENS_PID=
SAMPLES_PID=
disk_filled_at=0
disk_freed=0
net_fault_at=0
net_fault_done=0
outage_at=0               # when the outage began (epoch s), 0 before
outage_end=0              # when the network came back (epoch s)
outage_end_stamp=""       # the same as node.log prints it
blip_at=0                 # OUTAGE_BLIP_AFTER: when the blip began, 0 before
blip_end=0
INFLATED_PID=
inflated_from=""          # node.log time when inflated_rounds.py started
reset_seen=0              # RESET_NODE: when it had stored the last block of RESET_AT_SEQ (epoch s)
partial_from=0            # PARTIAL_NODE: when it passed PARTIAL_AT (epoch s)
late_from=0               # LATE_NODE: when it passed LATE_AT (epoch s)
partial_lifted=0          # PARTIAL_NODE: when its network reset lifted the fault (epoch s)
sameport_at=0             # SAMEPORT_NODE: when the second node started (epoch s), 0 before
sameport_stamp=""
reset_seen_stamp=""
snapshot_done=0
storage_switched=0
GARBAGE_PID=
huge_frame_done=0
if [ -n "$SLOW_NODES" ]; then
    echo "+cpu" | sudo tee /sys/fs/cgroup/cgroup.subtree_control > /dev/null 2>&1 || true
fi
# backward sync scenarios (BACKFILL_CRASH, BACKFILL_TAMPER, BACKFILL_HISTORY) on BACKFILL_NODE
bf_from=0                 # node.log lines before its latest start
bf_started=0              # it was started as a node that backfills
bf_step=0                 # BACKFILL_CRASH steps done
bf_next_at=0              # no step before then
bf_mid_checked=0
IFS=, read -r -a BF_STEPS <<< "$BACKFILL_CRASH"
# the node is fetching (since its latest start): it logged the start of the backfill, and the
# latest of its pause/resume lines is not a pause, and it has not finished
backfill_fetching() {
    local last
    last=$(tail -n +"$((bf_from + 1))" "$WORK/n$1/node.log" 2>/dev/null \
        | grep -a 'BACKFILL: \(full node with blocks\|paused\|resumed\|full history stored\)' | tail -1 || true)
    [[ "$last" == *"full node with blocks"* || "$last" == *"BACKFILL: resumed"* ]]
}
# since its last start the node stored a block below the one it started from: a step that stops it
# now must make the next start resume lower (a kill before any store would restart from the same block)
backfill_progressed() {
    local since from oldest
    since=$(tail -n +"$((bf_from + 1))" "$WORK/n$1/node.log" 2>/dev/null)
    from=$(grep -a -m1 'BACKFILL: full node with blocks' <<<"$since" | sed -E 's/.*with blocks ([0-9]+)\.\..*/\1/')
    oldest=$(grep -a 'oldest stored = ' <<<"$since" | tail -1 | sed -E 's/.*oldest stored = ([0-9]+).*/\1/')
    [ -n "$from" ] && [ -n "$oldest" ] && [ "$oldest" -lt "$from" ]
}
# the node that backfills was (re)started: what it serves is tampered by the nodes of BACKFILL_TAMPER
# from now on (not before: a node restarted earlier syncs blocks below 1000 forward)
backfill_node_started() {
    bf_started=1
    bf_from=$(wc -l < "$WORK/n$BACKFILL_NODE/node.log" 2>/dev/null || echo 0)
    bf_next_at=$(( $(date +%s) + 15 ))
    local entry
    for entry in ${BACKFILL_TAMPER//,/ }; do
        [ -e "$WORK/n${entry%%:*}/testnet-tamper-replies" ] && continue
        echo "${entry#*:} 1000" > "$WORK/n${entry%%:*}/testnet-tamper-replies"
        echo "backfill test: n${entry%%:*} serves blocks below 1000 with an altered ${entry#*:}"
    done
}

# OFFICIAL_STOP_AT: the community and official nodes, the highest sequence of the community nodes
off_done=0                # 1 once the official nodes were stopped, 2 once they were started again
off_fail=""               # what went against the expectation of COMMUNITY_BOOTSTRAP
off_restart_t=0
off_restart_seq=0
off_caught=0
COMMUNITY_NODES=""
OFFICIAL_NODES=""
for i in $(seq 1 "$NODES"); do
    if official_node "$i"; then OFFICIAL_NODES+="$i "; else COMMUNITY_NODES+="$i "; fi
done
community_max() {
    local m=0 s i
    for i in $COMMUNITY_NODES; do s=$(seq_of "$i"); s=${s:-0}; [ "$s" -le "$m" ] || m=$s; done
    echo "$m"
}
community_min() {
    local m=-1 s i
    for i in $COMMUNITY_NODES; do s=$(seq_of "$i"); s=${s:-0}; { [ "$m" -ge 0 ] && [ "$s" -ge "$m" ]; } || m=$s; done
    echo "$m"
}
# the header of node i's latest round, "R-1'234.0 TRUSTED" or "R-1'234.0 NORMAL"
round_header() {
    tail -n 3000 "$WORK/n$1/node.log" 2>/dev/null | grep -a ' R-[0-9'"'"']*\.[0-9]* \(TRUSTED\|NORMAL\)' | tail -1 \
        | sed -E 's/.* (R-[0-9'"'"']+\.[0-9]+) (TRUSTED|NORMAL).*/\1 \2/' || true
}
bootstrap_lines() {
    local n=0 i
    for i in $COMMUNITY_NODES; do n=$((n + $(grep -ac 'NODE> Bootstrap on' "$WORK/n$i/node.log" || true))); done
    echo "$n"
}
official_stop() {
    local t0 round official community h r i hdr seen
    # wait for a round whose table the official nodes hold the majority of (seen by every node): without
    # them that round cannot be decided (TrustedStage3State::take_urgent_decision)
    t0=$(date +%s)
    seen=""
    while [ $(( $(date +%s) - t0 )) -lt 300 ]; do
        round=""; official=0; community=0
        for i in $(seq 1 "$NODES"); do
            hdr=$(round_header "$i")
            r=${hdr%% *}
            [ -n "$r" ] || { round=""; break; }
            if [ -z "$round" ]; then round=$r; elif [ "$r" != "$round" ]; then round=""; break; fi
            if [ "${hdr##* }" = TRUSTED ]; then
                if official_node "$i"; then official=$((official + 1)); else community=$((community + 1)); fi
            fi
        done
        if [ -n "$round" ] && [ $((official + community)) -gt 0 ] && [ $((community * 2)) -lt $((official + community + 1)) ]; then
            seen="$round: $official official and $community community confidants"
            break
        fi
        sleep 0.2
    done
    [ -n "$seen" ] || seen="no round with an official majority seen in 300 s, stopped anyway"
    for i in $OFFICIAL_NODES; do kill -KILL "${PIDS[$i]}" 2>/dev/null || true; done
    for i in $OFFICIAL_NODES; do wait "${PIDS[$i]}" 2>/dev/null || true; REPORTED_DOWN[$i]=1; done
    local t_kill s0 b0 first_t=0 first_seq=0 c end
    t_kill=$(date +%s)
    # the fallback must not have acted while the official nodes ran
    for i in $COMMUNITY_NODES; do
        if grep -aq 'COMMUNITY BOOTSTRAP: \(starting\|taking\)' "$WORK/n$i/node.log"; then
            off_fail="${off_fail:+$off_fail; }n$i used the community bootstrap while the official nodes ran"
            grep -a 'COMMUNITY BOOTSTRAP' "$WORK/n$i/node.log" | head -3
        fi
    done
    s0=$(community_max)
    b0=$(bootstrap_lines)
    echo "official stop: killed $(printf 'n%s ' $OFFICIAL_NODES)at once (round $seen); community head $s0, COMMUNITY_BOOTSTRAP=$COMMUNITY_BOOTSTRAP"
    end=$(( t_kill + OFFICIAL_STOP_MINUTES * 60 ))
    while [ "$(date +%s)" -lt "$end" ]; do
        sleep 2
        c=$(community_max)
        if [ "$first_t" -eq 0 ] && [ "$c" -gt "$s0" ]; then
            first_t=$(date +%s); first_seq=$c
            echo "official stop: community block $c $((first_t - t_kill)) s after the stop"
        fi
    done
    c=$(community_max)
    echo "official stop: after $OFFICIAL_STOP_MINUTES min the community head is $c ($((c - s0)) blocks since the stop), $(( $(bootstrap_lines) - b0 )) 'Bootstrap on' lines on the community nodes"
    for i in $COMMUNITY_NODES; do
        { grep -a 'NODE> Bootstrap on\|Bootstrap available nodes' "$WORK/n$i/node.log" || true; } | tail -2 | sed "s/^/official stop: n$i: /"
    done
    if [ "$COMMUNITY_BOOTSTRAP" = none ]; then
        [ "$first_t" -eq 0 ] || off_fail="the community nodes wrote blocks without the official nodes and without the extra keys"
    else
        if [ "$first_t" -eq 0 ]; then
            off_fail="the community nodes did not restart the network in $OFFICIAL_STOP_MINUTES min"
        else
            echo "OFFICIAL STOP RESULT: restart after $((first_t - t_kill)) s (first block $first_seq), $((c - s0)) blocks in $OFFICIAL_STOP_MINUTES min"
            # the fallback waits stall_minutes from the node's last progress, just before the stop (the
            # starter's wait with COMMUNITY_STALL_STARTER); 20 s for the last round seen before the kill
            # (default: always the node's shipped default; COMMUNITY_STALL_STARTER is refused with it)
            local wait_min=$COMMUNITY_STALL_MINUTES
            [ "$COMMUNITY_BOOTSTRAP" != config ] || [ "$COMMUNITY_STALL_STARTER" -eq 0 ] || wait_min=$COMMUNITY_STALL_STARTER
            if [ "$COMMUNITY_BOOTSTRAP" != trusted ] && [ $((first_t - t_kill)) -lt $((wait_min * 60 - 20)) ]; then
                off_fail="${off_fail:+$off_fail; }the community restart came $((first_t - t_kill)) s after the stop, before stall_minutes ($wait_min min)"
            fi
        fi
    fi
    # COMMUNITY_STALL_STARTER: the others dropped the starter's first tables (fallback still closed)
    # and took a repeat: a repeat in the same round is a new message, not a p2p duplicate
    if [ "$COMMUNITY_STARTER" -gt 0 ] && [ "$first_t" -gt 0 ]; then
        local dropped taken
        for i in $COMMUNITY_NODES; do
            [ "$i" -ne "$COMMUNITY_STARTER" ] || continue
            dropped=$(grep -ac 'community bootstrap table .* has not stalled long enough' "$WORK/n$i/node.log" || true)
            taken=$(grep -ac 'COMMUNITY BOOTSTRAP: taking' "$WORK/n$i/node.log" || true)
            echo "OFFICIAL STOP RESULT: n$i dropped $dropped community tables while its fallback was closed, then took $taken"
            if [ "$dropped" -eq 0 ] || [ "$taken" -eq 0 ]; then
                off_fail="${off_fail:+$off_fail; }n$i: $dropped tables dropped and $taken taken, a repeat taken after a drop expected"
            fi
        done
        grep -a 'COMMUNITY BOOTSTRAP: starting' "$WORK/n$COMMUNITY_STARTER/node.log" | head -3 | sed "s/^/official stop: n$COMMUNITY_STARTER (starter): /"
    fi
    # the community nodes agree on every block they hold (all of them, compared over the API)
    local ports="" head
    head=$(community_min)
    for i in $COMMUNITY_NODES; do ports="$ports $i:$(api_port "$i")"; done
    if (cd "$HERE" && python3 blockhashes.py --head "$head" --step 1 $ports); then
        echo "OFFICIAL STOP RESULT: the community nodes hold the same blocks up to $head"
    else
        off_fail="${off_fail:+$off_fail; }the community nodes hold different blocks while the official nodes were down"
    fi
    off_restart_seq=$c
    for i in $OFFICIAL_NODES; do start_node "$i"; REPORTED_DOWN[$i]=""; done
    off_restart_t=$(date +%s)
    off_done=2
    echo "official stop: $(printf 'n%s ' $OFFICIAL_NODES)started again, community head $c"
}

# chain reorganisations (see "REORG DEPTHS" near the end); a partition scenario reports them before its own verdict
reorg_reported=0
reorg_report() {
    reorg_reported=1
    reorgs=$(grep -ah 'rollback episode ended: unwound' "$WORK"/n*/node.log 2>/dev/null | sed -E 's/.*unwound ([0-9]+) .*/\1/' | sort -n || true)
    echo "REORG DEPTHS: $(echo "$reorgs" | grep -c . || true) episode(s), deepest $(echo "$reorgs" | tail -1 | grep . || echo 0) block(s)"
    # one line per refusal, or (since the lines are throttled) one a minute with the count since the
    # previous one
    refused=$({ grep -ah 'is not authenticated by this node.s confidants' "$WORK"/n*/node.log 2>/dev/null || true; } \
        | sed -E 's/.*\(([0-9]+) refused since.*/\1/; t; s/.*/1/' | awk '{ n += $1 } END { print n + 0 }')
    refused_lines=$({ grep -ah 'is not authenticated by this node.s confidants' "$WORK"/n*/node.log 2>/dev/null || true; } | wc -l)
    echo "UNWINDS REFUSED: $refused competing block(s) not vouched for by the node's confidants ($refused_lines log lines)"
    held=$(grep -al 'FORK HELD since' "$WORK"/n*/node.log 2>/dev/null | sed -E 's#.*/(n[0-9]+)/node.log#\1#' | tr '\n' ' ' || true)
    [ -z "$held" ] || echo "FORK HELD on: $held"
}

# After a cut is lifted, every node must have a neighbour of the other side again within
# REDISCOVER_MINUTES: the p2p layers of the two sides look each other up again (lost peers pinged
# again, p2p fix of 2026-11-25). From node.log, "new neighbour added" / "neighbour removed" since each
# node's latest start (partition.py neighbours); sides $2 and $3 are lists of node numbers.
rediscovery_fail=""
rediscovery_wait() {
    local t0 out status
    t0=$(date +%s)
    while :; do
        status=0
        out=$(cd "$HERE" && python3 partition.py neighbours --work "$WORK" --keys "$WORK/keys.txt" \
            --side "$(echo $2 | tr ' ' ',')" --side "$(echo $3 | tr ' ' ',')" --official "$(echo $OFFICIAL_NODES | tr ' ' ',')") || status=$?
        [ "$status" -ne 0 ] || break
        [ $(( $(date +%s) - t0 )) -lt $(( REDISCOVER_MINUTES * 60 )) ] || break
        sleep 10
    done
    echo "$out" | sed "s/^/$1: /"
    if [ "$status" -eq 0 ]; then
        echo "REDISCOVERY RESULT: $1: every node has a neighbour of the other side $(( $(date +%s) - t0 )) s after the cut was lifted"
    else
        echo "REDISCOVERY RESULT: $1: not every node has a neighbour of the other side $REDISCOVER_MINUTES min after the cut was lifted"
        rediscovery_fail="${rediscovery_fail:+$rediscovery_fail; }$1: $(echo "$out" | grep -c ': 0 neighbour' || true) node(s) without a neighbour of the other side $REDISCOVER_MINUTES min after the cut was lifted"
    fi
}

# SPLIT_AT: the nodes of SPLIT_NODES cut off from the others, then reconnected
split_done=0
split_side_max() {
    local m=0 s i
    for i in "$@"; do s=$(seq_of "$i"); s=${s:-0}; [ "$s" -le "$m" ] || m=$s; done
    echo "$m"
}
split_partition() {
    local a="" b="" i
    for i in $(seq 1 "$NODES"); do
        if [[ ",$SPLIT_NODES," == *",$i,"* ]]; then a+="$i "; else b+="$i "; fi
    done
    partition_on "$a" "$b"
    echo "split: $(printf 'n%s ' $a)cut off from $(printf 'n%s ' $b)for $SPLIT_MINUTES min (heads $(split_side_max $a) and $(split_side_max $b))"
    sleep $(( SPLIT_MINUTES * 60 ))
    echo "SPLIT RESULT: after $SPLIT_MINUTES min the heads are $(split_side_max $a) ($(printf 'n%s ' $a| sed 's/ $//')) and $(split_side_max $b) ($(printf 'n%s ' $b | sed 's/ $//')); $(partition_stats) packets dropped"
    partition_off
    split_done=2
    echo "split: reconnected"
    rediscovery_wait split "$a" "$b"
}

# OFFICIAL_PARTITION_AT: the community nodes cut off from the running official nodes
part_done=0               # 1 while partitioned, 2 once reconnected
part_fail=""
part_from=0               # the community head at the cut: the chains are dumped from a little below it
official_max() {
    local m=0 s i
    for i in $OFFICIAL_NODES; do s=$(seq_of "$i"); s=${s:-0}; [ "$s" -le "$m" ] || m=$s; done
    echo "$m"
}
# a community node holding the fork after an official partition (FORK HELD, fork-held.json): it waits
# for its operator, so it no longer counts for TARGET_SEQ nor for the comparisons of one chain; with
# RESOLVE_FORK_AFTER=1 the operator resolves it and it counts as any node
fork_held_after_partition() {
    [ "$OFFICIAL_PARTITION_AT" -gt 0 ] && [ "${part_done:-0}" -eq 2 ] && [ "$RESOLVE_FORK_AFTER" != 1 ] \
        && ! official_node "$1" && [ -f "$WORK/n$1/fork-held.json" ]
}
part_held_nodes() {
    local i
    for i in $(seq 1 "$NODES"); do ! fork_held_after_partition "$i" || echo "$i"; done | tr '\n' ' '
}
official_partition() {
    local t_cut s0 o0 first_t=0 c o end i o_late=-1
    for i in $COMMUNITY_NODES; do
        if grep -aq 'COMMUNITY BOOTSTRAP: \(starting\|taking\)' "$WORK/n$i/node.log"; then
            part_fail="${part_fail:+$part_fail; }n$i used the community bootstrap before the partition"
        fi
    done
    s0=$(community_max); o0=$(official_max)
    part_from=$(( s0 > 5 ? s0 - 5 : 0 ))
    partition_on "$COMMUNITY_NODES" "$OFFICIAL_NODES"
    t_cut=$(date +%s)
    echo "partition: $(printf 'n%s ' $COMMUNITY_NODES)cut off from $(printf 'n%s ' $OFFICIAL_NODES)for $OFFICIAL_PARTITION_MINUTES min (community head $s0, official head $o0), COMMUNITY_BOOTSTRAP=$COMMUNITY_BOOTSTRAP"
    end=$(( t_cut + OFFICIAL_PARTITION_MINUTES * 60 ))
    while [ "$(date +%s)" -lt "$end" ]; do
        sleep 5
        c=$(community_max)
        # the official head a minute before the reconnection: did the official side stall?
        [ "$o_late" -ge 0 ] || [ $(( end - $(date +%s) )) -gt 60 ] || o_late=$(official_max)
        if [ "$first_t" -eq 0 ] && [ "$c" -gt $((s0 + 1)) ]; then
            first_t=$(date +%s)
            echo "partition: community block $c $((first_t - t_cut)) s after the cut"
        fi
    done
    c=$(community_max); o=$(official_max)
    echo "PARTITION RESULT: after $OFFICIAL_PARTITION_MINUTES min the community head is $c ($((c - s0)) blocks, restart after" \
        "$([ "$first_t" -eq 0 ] && echo never || echo "$((first_t - t_cut)) s")), the official head $o ($((o - o0)) blocks); $(partition_stats) packets dropped"
    if [ "$o_late" -ge 0 ] && [ "$o" -le "$o_late" ]; then
        # a known variance: the cut can leave the official side fewer than 4 live initial confidants
        echo "PARTITION RESULT: the official side stalled during the cut (no block in its last minute, head #$o):" \
            "if the community side wrote blocks above it, the official nodes should take them (no fork), and" \
            "community nodes have no fork to hold"
    fi
    for i in $COMMUNITY_NODES; do
        { grep -a 'COMMUNITY BOOTSTRAP: \(starting\|taking\)' "$WORK/n$i/node.log" || true; } | tail -1 | sed "s/^/partition: n$i: /"
    done
    # the two chains just before the reconnection: a community and an official node
    local cn on
    cn=$(echo $COMMUNITY_NODES | cut -d' ' -f1); on=$(echo $OFFICIAL_NODES | cut -d' ' -f1)
    (cd "$HERE" && python3 partition.py dump --from "$part_from" --port "$(api_port "$cn")") > "$WORK/partition-community.txt" \
        || part_fail="${part_fail:+$part_fail; }no chain dump of n$cn"
    (cd "$HERE" && python3 partition.py dump --from "$part_from" --port "$(api_port "$on")") > "$WORK/partition-official.txt" \
        || part_fail="${part_fail:+$part_fail; }no chain dump of n$on"
    partition_off
    part_done=2
    echo "partition: reconnected (community head $c, official head $o)"
    # have the two sides found each other again?
    rediscovery_wait partition "$COMMUNITY_NODES" "$OFFICIAL_NODES"
    for i in $COMMUNITY_NODES $OFFICIAL_NODES; do
        echo "partition: n$i has $(grep -a 'neighbour nodes = ' "$WORK/n$i/node.log" | tail -1 | sed -E 's/.*neighbour nodes = ([0-9]+).*/\1/') neighbours, head $(seq_of "$i")"
    done
    if [ "$OFFICIAL_PARTITION_RESTART" = 1 ]; then
        echo "partition: restarting $(printf 'n%s ' $COMMUNITY_NODES)(community head $(community_max), official head $(official_max))"
        partition_stop_nodes $COMMUNITY_NODES
        for i in $COMMUNITY_NODES; do start_node "$i"; REPORTED_DOWN[$i]=""; done
        echo "partition: community nodes started again"
    fi
    [ "$RESOLVE_FORK_AFTER" != 1 ] || partition_resolve_fork
}

# stop nodes as an operator would: SIGTERM, then SIGKILL after 60 s (a trusted node waits for its
# round before it exits, and with most of the round's confidants stopping that round never ends)
partition_stop_nodes() {
    local i t_stop
    for i in "$@"; do kill -TERM "${PIDS[$i]}" 2>/dev/null || true; REPORTED_DOWN[$i]=1; done
    t_stop=$(date +%s)
    for i in "$@"; do
        while kill -0 "${PIDS[$i]}" 2>/dev/null && [ $(( $(date +%s) - t_stop )) -lt 60 ]; do sleep 1; done
        if kill -0 "${PIDS[$i]}" 2>/dev/null; then
            echo "partition: n$i still running 60 s after SIGTERM, SIGKILL"
            kill -KILL "${PIDS[$i]}" 2>/dev/null || true
        fi
        wait "${PIDS[$i]}" 2>/dev/null || true
        pkill -f "cs.testnet.node=n$i " 2>/dev/null || true
    done
}

# RESOLVE_FORK_AFTER: the operator of each community node holding a fork follows the official chain,
# as docs/quick-start.md ("If your node reports FORK HELD") says: --resolve-fork; if the node knows
# only an upper bound of the fork point and reports FORK HELD again lower, --set-bc-top at the last
# common block (here from the chains dumped before the reconnection, as an operator would take it
# from the monitor)
part_resolved=""          # community nodes cut back to the official chain
part_restart_fail=0       # starts right after a cut that stopped with an error (started again)

# nodes holding a fork: fork-held.json and a FORK HELD line after line $2 of node.log
partition_held() {
    local i from=$1 held=""
    for i in $COMMUNITY_NODES; do
        [ -f "$WORK/n$i/fork-held.json" ] && tail -n +"$((from + 1))" "$WORK/n$i/node.log" | grep -aq 'FORK HELD since' && held="$held $i"
    done
    echo $held
}

# start a node after its chain was cut; if it stops at once (the first start after a cut can fail
# on a quick-start checkpoint above the new head), report it and start it once more
partition_start_after_cut() {
    local i t0 status
    for i in "$@"; do start_node "$i"; REPORTED_DOWN[$i]=""; done
    t0=$(date +%s)
    while [ $(( $(date +%s) - t0 )) -lt 60 ]; do sleep 2; done
    for i in "$@"; do
        kill -0 "${PIDS[$i]}" 2>/dev/null && continue
        status=0; wait "${PIDS[$i]}" 2>/dev/null || status=$?
        part_restart_fail=$((part_restart_fail + 1))
        echo "RESOLVE FORK: n$i stopped at its first start after the cut (exit $status):"
        { grep -a ' error ' "$WORK/n$i/node.log" || true; } | tail -4 | sed "s/^/partition: n$i: /" | cut -c1-260
        start_node "$i"; REPORTED_DOWN[$i]=""
        echo "RESOLVE FORK: n$i started again"
    done
}

partition_resolve_fork() {
    local t0 held i n_comm rc fork lines upper="" again
    local -a lines_i=()
    n_comm=$(echo $COMMUNITY_NODES | wc -w)
    t0=$(date +%s)
    while :; do
        held=$(partition_held 0)
        [ "$(echo $held | wc -w)" -lt "$n_comm" ] || break
        [ $(( $(date +%s) - t0 )) -lt $(( RESOLVE_FORK_WAIT * 60 )) ] || break
        sleep 10
    done
    echo "RESOLVE FORK: FORK HELD on $(echo $held | wc -w) of $n_comm community nodes${held:+$(printf ' n%s' $held)} after $(( $(date +%s) - t0 )) s (community head $(community_max), official head $(official_max))"
    for i in $COMMUNITY_NODES; do
        { grep -a 'FORK HELD since' "$WORK/n$i/node.log" || true; } | tail -1 | sed -E "s/^.*(FORK HELD since)/partition: n$i: \\1/; s/ What to do:.*//"
    done
    if [ -z "$held" ]; then
        part_fail="${part_fail:+$part_fail; }no community node reported FORK HELD within $RESOLVE_FORK_WAIT min, nothing to resolve"
        return 0
    fi
    # 0. while FORK HELD the node looks for the last common block itself: wait until every node holding
    #    the fork knows it ("fork_point_status": "exact" in fork-held.json; "deeper" is an answer too)
    local pending status to_located="" extra
    t0=$(date +%s)
    while :; do
        pending=""
        for i in $held; do
            grep -aqE '"fork_point_status": "(exact|deeper|located \(unverified\))"' "$WORK/n$i/fork-held.json" 2>/dev/null || pending="$pending $i"
        done
        [ -n "$pending" ] || break
        [ $(( $(date +%s) - t0 )) -lt $(( RESOLVE_LOCATE_WAIT * 60 )) ] || break
        sleep 10
    done
    echo "RESOLVE FORK: fork point located on$(printf ' n%s' $held) but$([ -n "$pending" ] && printf ' n%s' $pending || echo ' none') after $(( $(date +%s) - t0 )) s"
    for i in $held; do
        status=$(sed -nE 's/.*"fork_point_status": "([a-z ()]+)".*/\1/p' "$WORK/n$i/fork-held.json" 2>/dev/null)
        echo "RESOLVE FORK: n$i fork point #$(sed -nE 's/.*"fork_point": "([0-9]+)".*/\1/p' "$WORK/n$i/fork-held.json" 2>/dev/null) ($status), upper bound #$(sed -nE 's/.*"fork_point_upper_bound": "([0-9]+)".*/\1/p' "$WORK/n$i/fork-held.json" 2>/dev/null)"
        { grep -aE 'fork point search|last common block' "$WORK/n$i/node.log" || true; } | tail -3 | sed "s/^/partition: n$i: /" | cut -c1-260
        case "$status" in
            exact) ;;
            "located (unverified)") to_located="$to_located $i"; echo "RESOLVE FORK: n$i: located but not verified: the operator confirms it with --to-located" ;;
            *) part_fail="${part_fail:+$part_fail; }n$i: the fork point was not located ($status) before --resolve-fork" ;;
        esac
    done
    # 1. --resolve-fork on every node holding the fork
    partition_stop_nodes $held
    for i in $held; do
        lines=$(wc -l < "$WORK/n$i/node.log")
        rc=0
        extra=""; case " $to_located " in *" $i "*) extra=--to-located ;; esac
        (cd "$WORK/n$i" && exec timeout 600 "$(bin_of "$i")" --db-path db --config-file config.ini --resolve-fork $extra </dev/null >> resolve-fork.log 2>&1) || rc=$?
        echo "RESOLVE FORK: n$i --resolve-fork $extra exit $rc"
        tail -n +"$((lines + 1))" "$WORK/n$i/node.log" | { grep -a -- '--resolve-fork' || true; } | sed -E "s/^.*(--resolve-fork)/partition: n$i: \\1/" | cut -c1-260
        if [ "$rc" -ne 0 ]; then part_fail="${part_fail:+$part_fail; }--resolve-fork failed on n$i (exit $rc)"; continue; fi
        tail -n +"$((lines + 1))" "$WORK/n$i/node.log" | grep -aq 'the fork point is an upper bound' && upper="$upper $i"
    done
    for i in $held; do lines_i[$i]=$(wc -l < "$WORK/n$i/node.log"); done
    partition_start_after_cut $held
    echo "RESOLVE FORK: $(printf 'n%s ' $held)started again after --resolve-fork"
    # one --resolve-fork, at the exact fork point, and no start-up failure after the cut
    [ -z "$upper" ] || part_fail="${part_fail:+$part_fail; }--resolve-fork cut at an upper bound on$(printf ' n%s' $upper)"
    [ "$part_restart_fail" -eq 0 ] || part_fail="${part_fail:+$part_fail; }$part_restart_fail start(s) right after the cut stopped with an error"
    # 2. the fork point was an upper bound: the node holds the fork again, lower; cut at the last
    #    common block by hand
    if [ -n "$upper" ]; then
        fork=$(cd "$HERE" && python3 partition.py fork --community "$WORK/partition-community.txt" --official "$WORK/partition-official.txt")
        t0=$(date +%s)
        while :; do
            again=""
            for i in $upper; do
                tail -n +"$((${lines_i[$i]} + 1))" "$WORK/n$i/node.log" | grep -aq 'FORK HELD since' && again="$again $i"
            done
            [ "$(echo $again | wc -w)" -lt "$(echo $upper | wc -w)" ] || break
            [ $(( $(date +%s) - t0 )) -lt 180 ] || break
            sleep 10
        done
        echo "RESOLVE FORK: the fork point was an upper bound on$(printf ' n%s' $upper); FORK HELD again on$([ -n "$again" ] && printf ' n%s' $again || echo ' none') after $(( $(date +%s) - t0 )) s; the chains differ from #$fork: --set-bc-top $((fork - 1))"
        for i in $again; do
            tail -n +"$((${lines_i[$i]} + 1))" "$WORK/n$i/node.log" | { grep -a 'FORK HELD since' || true; } | tail -1 | sed -E "s/^.*(FORK HELD since)/partition: n$i: \\1/; s/ What to do:.*//"
        done
        if [ -n "$again" ]; then
            partition_stop_nodes $again
            for i in $again; do
                lines=$(wc -l < "$WORK/n$i/node.log")
                rc=0
                (cd "$WORK/n$i" && exec timeout 600 "$(bin_of "$i")" --db-path db --config-file config.ini --set-bc-top "$((fork - 1))" </dev/null >> resolve-fork.log 2>&1) || rc=$?
                echo "RESOLVE FORK: n$i --set-bc-top $((fork - 1)) exit $rc"
                tail -n +"$((lines + 1))" "$WORK/n$i/node.log" | { grep -aE 'start remove|set-bc-top|error' || true; } | tail -3 | sed "s/^/partition: n$i: /" | cut -c1-260
                [ "$rc" -eq 0 ] || part_fail="${part_fail:+$part_fail; }--set-bc-top failed on n$i (exit $rc)"
            done
            partition_start_after_cut $again
            echo "RESOLVE FORK: $(printf 'n%s ' $again)started again after --set-bc-top"
        fi
    fi
    part_resolved=$held
}

while :; do
    sleep 20
    line="t=$(( TIMEOUT_MIN * 60 - (deadline - $(date +%s)) ))s"
    min=-1
    max=0
    for i in $(seq 1 "$NODES"); do
        s=$(seq_of "$i"); s=${s:-0}
        line+=" n$i=$s"
        if ! kill -0 "${PIDS[$i]}" 2>/dev/null; then
            line+="(down)"
            if [ -z "${REPORTED_DOWN[$i]:-}" ]; then
                REPORTED_DOWN[$i]=1
                status=0; wait "${PIDS[$i]}" 2>/dev/null || status=$?
                echo "n$i exited with status $status$([ "$status" -gt 128 ] && echo " (signal $((status - 128)))")"
                # the run may end on its timeout later, so trace a crash right away
                for core in "$WORK"/core.*."${PIDS[$i]}"; do
                    [ -f "$core" ] || continue
                    echo "n$i core dump $core:"
                    gdb -q -batch -ex "bt 60" -ex "thread apply all bt 6" "$(bin_of "$i")" "$core" 2>/dev/null | grep -E '^(#|Thread)' | head -n 200
                    mv "$core" "$core.traced"
                done
            fi
        fi
        if fork_held_after_partition "$i"; then line+="(fork held)"; continue; fi
        if [ "$min" -lt 0 ] || [ "$s" -lt "$min" ]; then min=$s; fi
        if [ "$s" -gt "$max" ]; then max=$s; fi
    done
    join_seq=-1
    if [ "$JOIN_NODE" -gt 0 ] && [ -n "${PIDS[$JOIN_NODE]:-}" ]; then
        join_seq=$(seq_of "$JOIN_NODE"); join_seq=${join_seq:-0}
        line+=" n$JOIN_NODE=$join_seq(joined)"
        # the lowest of all joining nodes counts for the target
        for i in $EXTRA_JOINERS; do
            s=$(seq_of "$i"); s=${s:-0}
            line+=" n$i=$s(joined)"
            [ "$s" -ge "$join_seq" ] || join_seq=$s
        done
    fi
    echo "$line"
    echo "t=$(( TIMEOUT_MIN * 60 - (deadline - $(date +%s)) )) min=$min max=$max" > "$WORK/progress"

    # with CONTRACT_DICE the joiner waits for the block of the two plays at once, so that it syncs it
    if [ "$JOIN_PRUNED_AT" -gt 0 ] && [ -z "${PIDS[$JOIN_NODE]:-}" ] && [ "$min" -ge "$JOIN_PRUNED_AT" ] \
        && { [ "$CONTRACT_DICE" != 1 ] || [ "$CONTRACTS" != 1 ] || [ -e "$WORK/dice-block" ]; }; then
        if [ "$JOIN_FETCH" = p2p ]; then
            echo "join test: n$JOIN_NODE starts on an empty database at sequence $min and fetches a snapshot from its neighbours"
        else
            echo "join test: n$JOIN_NODE starts from block 0 with pruned storage at sequence $min"
        fi
        start_node "$JOIN_NODE"
        for i in $EXTRA_JOINERS; do
            echo "join test: n$i starts on an empty database at the same time"
            start_node "$i"
        done
        join_started=$(date +%s)
        if [ "$JOIN_KILL_DURING_FETCH" = 1 ]; then
            # the joiner's fetch and import take seconds: a watcher kills it at those lines (node.log
            # is appended across starts: the first "importing block" comes after the restart)
            (
                jl="$WORK/n$JOIN_NODE/node.log"
                for phase in "fetching block" "importing block"; do
                    until grep -aq "SNAPSHOT: $phase" "$jl" 2>/dev/null; do
                        grep -aq 'SNAPSHOT: started from block' "$jl" 2>/dev/null && exit 0
                        sleep 0.1
                    done
                    echo "$phase" > "$WORK/join-killed"
                    kill -KILL "$(cat "$WORK/join-pid" 2>/dev/null)" 2>/dev/null || true
                    # the main loop starts it again and removes the marker
                    while [ -e "$WORK/join-killed" ]; do sleep 0.2; done
                done
            ) &
            JOIN_KILL_PID=$!
            echo "${PIDS[$JOIN_NODE]}" > "$WORK/join-pid"
        fi
    fi
    # the harness killed the joiner on purpose: start it again
    if [ "$JOIN_KILL_DURING_FETCH" = 1 ] && [ -e "$WORK/join-killed" ] && [ -n "${PIDS[$JOIN_NODE]:-}" ] && ! kill -0 "${PIDS[$JOIN_NODE]}" 2>/dev/null; then
        wait "${PIDS[$JOIN_NODE]}" 2>/dev/null || true
        echo "join test: n$JOIN_NODE killed when it logged '$(cat "$WORK/join-killed")', started again"
        join_kills=$(( ${join_kills:-0} + 1 ))
        start_node "$JOIN_NODE"
        echo "${PIDS[$JOIN_NODE]}" > "$WORK/join-pid"
        rm -f "$WORK/join-killed"
    fi
    # late serving nodes: stopped long enough to leave the peers' routing tables, then serve=on
    if [ -n "$SNAPSHOT_LATE_SERVE_NODES" ] && [ -n "${join_started:-}" ] && [ -z "${late_done:-}" ] \
        && [ "$(date +%s)" -ge $(( join_started + JOIN_LATE_SERVE_AFTER )) ]; then
        late_done=1
        for i in ${SNAPSHOT_LATE_SERVE_NODES//,/ }; do kill -TERM "${PIDS[$i]}" 2>/dev/null || true; done
        for i in ${SNAPSHOT_LATE_SERVE_NODES//,/ }; do
            for _ in $(seq 1 60); do kill -0 "${PIDS[$i]}" 2>/dev/null || break; sleep 1; done
            wait "${PIDS[$i]}" 2>/dev/null || true
            sed -i 's/^fetch=off$/fetch=off\nserve=on/' "$WORK/n$i/config.ini"
        done
        sleep 40
        for i in ${SNAPSHOT_LATE_SERVE_NODES//,/ }; do
            echo "join test: n$i starts again with serve=on"
            start_node "$i"
            SNAPSHOT_SERVE_NODES="$SNAPSHOT_SERVE_NODES${SNAPSHOT_SERVE_NODES:+,}$i"
        done
    fi
    # a p2p join that stops (a refused snapshot: exit code 4, a failed bootstrap: 1) fails at once
    if [ "$JOIN_FETCH" = p2p ] && [ -n "${PIDS[$JOIN_NODE]:-}" ] && ! kill -0 "${PIDS[$JOIN_NODE]}" 2>/dev/null \
        && ! { [ "$JOIN_KILL_DURING_FETCH" = 1 ] && [ -e "$WORK/join-killed" ]; }; then
        status=0; wait "${PIDS[$JOIN_NODE]}" 2>/dev/null || status=$?
        echo "FAIL: n$JOIN_NODE exited with status $status while joining"
        { grep -a 'SNAPSHOT' "$WORK/n$JOIN_NODE/node.log" || true; } | tail -40
        exit 1
    fi
    for i in $EXTRA_JOINERS; do
        if [ -n "${PIDS[$i]:-}" ] && ! kill -0 "${PIDS[$i]}" 2>/dev/null; then
            status=0; wait "${PIDS[$i]}" 2>/dev/null || status=$?
            echo "FAIL: n$i exited with status $status while joining"
            { grep -a 'SNAPSHOT' "$WORK/n$i/node.log" || true; } | tail -40
            exit 1
        fi
    done

    # repeated SIGKILL of one node: odd kills right after it saves a checkpoint, even ones at any moment
    if [ "$CRASH_NODE" -gt 0 ] && [ "$crashes" -lt "$CRASH_TIMES" ] && [ "$min" -ge "$CRASH_FROM" ] \
        && [ "$(date +%s)" -ge "$crash_next" ]; then
        newest=$(ls -t "$WORK/n$CRASH_NODE/qs" 2>/dev/null | head -1)
        if [ $((crashes % 2)) -eq 1 ] && [ -z "$crash_wait_qs" ]; then
            crash_wait_qs=${newest:-none}
        fi
        if [ $((crashes % 2)) -eq 0 ] || { [ -n "$newest" ] && [ "$newest" != "$crash_wait_qs" ]; }; then
            [ $((crashes % 2)) -eq 1 ] && sleep $((RANDOM % 3))
            crashes=$((crashes + 1))
            echo "crash test: SIGKILL n$CRASH_NODE (kill $crashes of $CRASH_TIMES) at sequence $(seq_of "$CRASH_NODE"), newest checkpoint ${newest:-none}"
            kill -KILL "${PIDS[$CRASH_NODE]}" 2>/dev/null || true
            wait "${PIDS[$CRASH_NODE]}" 2>/dev/null || true
            kill_executor "$CRASH_NODE"
            sleep 5
            start_node "$CRASH_NODE"
            crash_wait_qs=""
            crash_next=$(( $(date +%s) + 40 + RANDOM % 60 ))
        fi
    fi

    # the whole network killed at once, as after a power cut
    # with contracts, only once the first calls are done: a cut during the deploys would end contracts.py
    if [ "$CRASH_ALL_AT" -gt 0 ] && [ "$crashed_all" -eq 0 ] && [ "$min" -ge "$CRASH_ALL_AT" ] \
        && { [ "$CONTRACTS" != "1" ] || [ -e "$WORK/contracts-ready" ]; }; then
        echo "crash test: SIGKILL every node at sequence $min"
        for i in $(seq 1 "$ALL_NODES"); do
            [ -n "${PIDS[$i]:-}" ] && kill -KILL "${PIDS[$i]}" 2>/dev/null || true
        done
        for i in $(seq 1 "$ALL_NODES"); do
            [ -n "${PIDS[$i]:-}" ] && wait "${PIDS[$i]}" 2>/dev/null || true
        done
        pkill -KILL -f "cs.testnet.node=" 2>/dev/null || true
        sleep 10
        for i in $(seq 1 "$NODES"); do start_node "$i"; done
        crashed_all=1
        echo "crash test: network restarted"
    fi

    if [ "$OFFICIAL_PARTITION_AT" -gt 0 ] && [ "$part_done" -eq 0 ] && [ "$min" -ge "$OFFICIAL_PARTITION_AT" ]; then
        part_done=1
        official_partition
    fi
    if [ "$SPLIT_AT" -gt 0 ] && [ "$split_done" -eq 0 ] && [ "$min" -ge "$SPLIT_AT" ]; then
        split_done=1
        split_partition
    fi
    if [ "$OFFICIAL_STOP_AT" -gt 0 ] && [ "$off_done" -eq 0 ] && [ "$min" -ge "$OFFICIAL_STOP_AT" ]; then
        off_done=1
        official_stop
    fi
    if [ "$off_done" -eq 2 ] && [ "$off_caught" -eq 0 ]; then
        lowest=-1
        for i in $OFFICIAL_NODES; do s=$(seq_of "$i"); s=${s:-0}; { [ "$lowest" -ge 0 ] && [ "$s" -ge "$lowest" ]; } || lowest=$s; done
        if [ "$lowest" -ge "$off_restart_seq" ]; then
            off_caught=$(( $(date +%s) - off_restart_t ))
            [ "$off_caught" -gt 0 ] || off_caught=1
            echo "OFFICIAL STOP RESULT: the official nodes reached the community head of their restart ($off_restart_seq) in about $off_caught s"
        fi
    fi

    if [ "$RESTART_AT" -gt 0 ] && [ "$restarted" -eq 0 ] && [ "$min" -ge "$RESTART_AT" ] \
        && { [ "$CONTRACTS" != "1" ] || [ -e "$WORK/contracts-ready" ]; }; then
        echo "restart test: stopping $(printf 'n%s ' $RESTART_NODES)at sequence $min"
        stopped_at=$min
        for i in $RESTART_NODES; do kill -TERM "${PIDS[$i]}"; done
        for i in $RESTART_NODES; do
            wait "${PIDS[$i]}" 2>/dev/null || true
            pkill -f "cs.testnet.node=n$i " 2>/dev/null || true
        done
        sleep 30
        for i in $RESTART_NODES; do start_node "$i"; done
        restarted=1
        echo "restart test: $(printf 'n%s ' $RESTART_NODES)started again"
    fi

    if [ "$OUTAGE_NODE" -gt 0 ] && [ "$outage_at" -eq 0 ] && [ "$min" -ge "$OUTAGE_AT" ]; then
        outage_on
        outage_at=$(date +%s)
        echo "outage: n$OUTAGE_NODE loses its network at sequence $min for $OUTAGE_SECONDS s$([ "$OUTAGE_NAT" = 1 ] && echo " (behind a NAT, public address 127.0.$OUTAGE_NODE.1)")"
    fi
    if [ "$outage_at" -gt 0 ] && [ "$outage_end" -eq 0 ] && [ "$(date +%s)" -ge $((outage_at + OUTAGE_SECONDS)) ]; then
        dropped=$(outage_stats)
        [ "$OUTAGE_NEW_ADDRESS" != 1 ] || outage_new_address
        outage_off
        outage_end=$(date +%s)
        outage_end_stamp=$(date '+%F %T')
        echo "outage: n$OUTAGE_NODE has its network back at sequence $min ($dropped packets dropped)$([ "$OUTAGE_NEW_ADDRESS" = 1 ] && echo ", public address now 127.0.$OUTAGE_NODE.2")"
        # the harness itself: an outage that dropped nothing tested nothing
        [ "$dropped" -gt 0 ] || { echo "FAIL: the outage dropped no packet: n$OUTAGE_NODE was never cut off (cgroup or NAT set-up)"; exit 1; }
    fi
    if [ "$OUTAGE_BLIP_AFTER" -gt 0 ] && [ "$outage_end" -gt 0 ] && [ "$blip_at" -eq 0 ] \
        && [ "$(date +%s)" -ge $((outage_end + OUTAGE_BLIP_AFTER)) ]; then
        outage_on
        blip_at=$(date +%s)
        echo "outage: n$OUTAGE_NODE loses its network again for $OUTAGE_BLIP_SECONDS s at sequence $min (a blip)"
    fi
    if [ "$blip_at" -gt 0 ] && [ "$blip_end" -eq 0 ] && [ "$(date +%s)" -ge $((blip_at + OUTAGE_BLIP_SECONDS)) ]; then
        echo "outage: n$OUTAGE_NODE has its network back after the blip at sequence $min ($(outage_stats) packets dropped)"
        outage_off
        blip_end=$(date +%s)
        outage_end_stamp=$(date '+%F %T')
    fi
    if [ "$SAMEPORT_NODE" -gt 0 ] && [ "$sameport_at" -eq 0 ] && [ "$min" -ge "$SAMEPORT_AT" ]; then
        sameport_stamp=$(date '+%F %T')
        sameport_start
        sameport_at=$(date +%s)
        echo "same port: n$((NODES + 1)) starts behind the NAT of n$SAMEPORT_NODE at sequence $min, announcing port $((BASE_PORT + SAMEPORT_NODE))"
    fi
    if [ "$RESET_NODE" -gt 0 ] && [ "$reset_seen" -eq 0 ] && [ "$(seq_of "$RESET_NODE")" -ge "$RESET_LAST_SEQ" ] 2>/dev/null; then
        reset_seen=$(date +%s)
        reset_seen_stamp=$(date '+%F %T')
        echo "reset: n$RESET_NODE is past block $RESET_LAST_SEQ (its last network reset) at sequence $min"
    fi
    if [ "$PARTIAL_NODE" -gt 0 ] && [ "$partial_from" -eq 0 ] && [ "$(seq_of "$PARTIAL_NODE")" -ge "$PARTIAL_AT" ] 2>/dev/null; then
        partial_from=$(date +%s)
        echo "partial reception: n$PARTIAL_NODE is past block $PARTIAL_AT and drops the round tables of $PARTIAL_PCT % of the rounds, at sequence $min"
    fi
    if [ "$LATE_NODE" -gt 0 ] && [ "$late_from" -eq 0 ] && [ "$(seq_of "$LATE_NODE")" -ge "$LATE_AT" ] 2>/dev/null; then
        late_from=$(date +%s)
        echo "late rounds: n$LATE_NODE is past block $LATE_AT and gets the round tables of $LATE_PCT % of the rounds only when it asks, at sequence $min"
    fi
    if [ "$PARTIAL_NODE" -gt 0 ] && [ "$partial_lifted" -eq 0 ] && grep -aq 'test fault lifted' "$WORK/n$PARTIAL_NODE/node.log" 2>/dev/null; then
        partial_lifted=$(date +%s)
        echo "partial reception: n$PARTIAL_NODE reset its network (ROUND LAG) and the fault is lifted, at sequence $min"
    fi
    if [ "$INFLATED_ROUNDS_AT" -gt 0 ] && [ -z "$INFLATED_PID" ] && [ "$min" -ge "$INFLATED_ROUNDS_AT" ]; then
        inflated_from=$(date '+%F %T')
        echo "inflated rounds: one peer sends n$INFLATED_ROUNDS_NODE messages of rounds from $((min + 100000)) on for $INFLATED_ROUNDS_SECONDS s, from sequence $min"
        python3 "$HERE/inflated_rounds.py" "$(pub_ip "$INFLATED_ROUNDS_NODE")" $((BASE_PORT + INFLATED_ROUNDS_NODE)) \
            "${KEYS[$((INFLATED_ROUNDS_NODE - 1))]}" $((min + 100000)) --seconds "$INFLATED_ROUNDS_SECONDS" > "$WORK/inflated-rounds.log" 2>&1 &
        INFLATED_PID=$!
    fi
    if [ -n "$NET_FAULT" ] && [ "$net_fault_at" -eq 0 ] && [ "$min" -ge "$NET_FAULT_AT" ]; then
        net_fault_on
        net_fault_at=$(date +%s)
        echo "net fault: $NETEM on the p2p traffic of n${NET_FAULT_NODES//,/ n} from sequence $min"
    fi
    if [ "$net_fault_at" -gt 0 ] && [ "$net_fault_done" -eq 0 ] && [ "$NET_FAULT_SECONDS" -gt 0 ] \
        && [ "$(date +%s)" -ge $((net_fault_at + NET_FAULT_SECONDS)) ]; then
        echo "net fault: lifted at sequence $min ($(net_fault_stats))"
        net_fault_off
        net_fault_done=1
        if [ "$NET_FAULT" = partition ]; then
            others=$(for i in $(seq 1 "$NODES"); do [[ ",$NET_FAULT_NODES," == *",$i,"* ]] || echo "$i"; done | tr '\n' ' ')
            rediscovery_wait "net partition" "${NET_FAULT_NODES//,/ }" "$others"
        fi
    fi
    if [ "$GARBAGE_AT" -gt 0 ] && [ -z "$GARBAGE_PID" ] && [ "$min" -ge "$GARBAGE_AT" ]; then
        echo "garbage: $GARBAGE_RATE random datagrams a second to every node for $GARBAGE_SECONDS s, from sequence $min"
        python3 "$HERE/garbage.py" "$BASE_PORT" "$ALL_NODES" "$GARBAGE_SECONDS" "$GARBAGE_RATE" > "$WORK/garbage.log" 2>&1 &
        GARBAGE_PID=$!
    fi
    if [ "$HUGE_FRAME_AT" -gt 0 ] && [ "$huge_frame_done" -eq 0 ] && [ "$min" -ge "$HUGE_FRAME_AT" ]; then
        huge_frame_done=1
        echo "huge frame: oversized and just-below-limit packet headers to the p2p port of every node of this build, from sequence $min"
        for i in $(seq 1 "$NODES"); do
            # the even nodes of BIN_ALT (the official node, another ref) may have no frame limit
            [ -n "$BIN_ALT" ] && [ $((i % 2)) -eq 0 ] && continue
            pid_arg=""
            [ "$OS_KIND" != linux ] || pid_arg="--pid ${PIDS[$i]}"
            hf="python3 $HERE/huge_frame.py $(node_ip "$i") $((BASE_PORT + i)) --connections 4 $pid_arg"
            hf_status=0
            {
                # before registration: at most 64 bytes, closed at once
                $hf --size $((1 << 40)) --size 65 || hf_status=$?
                # after a registration: at most 256 MiB, closed at once
                $hf --registered --size $((1 << 40)) --size $(( (256 << 20) + 1 )) || hf_status=$?
                # just below the limits, no data sent: the node waits for the data (reading it in 1 MiB
                # chunks, so it holds almost nothing) and closes on its 10 s idle timeout
                $hf --expect hold --size 64 || hf_status=$?
                $hf --registered --expect hold --size $(( (256 << 20) - 1 )) || hf_status=$?
            } > "$WORK/huge-frame-n$i.log" 2>&1
            sed "s/^/huge frame: n$i: /" "$WORK/huge-frame-n$i.log"
            [ "$hf_status" -eq 0 ] || { echo "FAIL: n$i did not treat the oversized or just-below-limit headers as expected, or its memory grew"; exit 1; }
            sleep 1
            kill -0 "${PIDS[$i]}" 2>/dev/null || { echo "FAIL: n$i stopped after the huge frame headers"; exit 1; }
            for lim in 64 268435456; do
                grep -aq "announces .* bytes, above the limit of $lim:" "$WORK/n$i"/*.log \
                    || { echo "FAIL: n$i logged no limit line for $lim bytes"; exit 1; }
            done
            grep -ah 'announces .* bytes, above the limit' "$WORK/n$i"/*.log | awk 'NR <= 2' | sed "s/.*ERROR [^]]*\] /huge frame: n$i: /"
        done
    fi

    if [ "$SNAPSHOT_AT" -gt 0 ] && [ "$snapshot_done" -eq 0 ] && [ "$min" -ge "$SNAPSHOT_AT" ]; then
        snapshot_done=1
        head_digest=$(digest_offline "$PRUNE_NODE") || exit 1
        echo "snapshot test: n$PRUNE_NODE stopped, head $head_digest"
        if [ "$SNAPSHOT_FORMAT" = 1 ]; then
            "$REPO/packaging/docker/snapshot-make.sh" "$WORK/n$PRUNE_NODE" "$WORK/snapshot" "$MDB_COPY" local \
                | sed 's/^/snapshot test: /'
        fi
        # format 2: the node builds the snapshot of its latest periodic checkpoint itself; the
        # manifest must declare the digest the checkpoint logged when it was saved
        # who still holds the database files (RocksDB's LOCK allows one process)
        { fuser -v "$WORK/n$PRUNE_NODE"/db/LOCK "$WORK/n$PRUNE_NODE"/db/lmdb/lock.mdb 2>&1 || true; } | sed 's/^/snapshot test: holder: /'
        ps -eo pid,ppid,etimes,args | grep -a "n$PRUNE_NODE\b\|contract-executor" | grep -v grep | sed 's/^/snapshot test: process: /' || true
        rc=0
        (cd "$WORK/n$PRUNE_NODE" && exec "$BIN" --db-path db --config-file config.ini --export-snapshot "$WORK/snapshot2") \
            > "$WORK/export.log" 2>&1 || rc=$?
        grep -a 'export-snapshot:\|rocksdb: cannot' "$WORK/export.log" | sed 's/^/snapshot test: /'
        [ "$rc" = 0 ] || { tail -20 "$WORK/export.log"; echo "FAIL: --export-snapshot exited $rc"; exit 1; }
        python3 - "$WORK/snapshot2" "$WORK/n$PRUNE_NODE/node.log" <<'PY' || exit 1
import json, os, re, sys
root, log = sys.argv[1:]
dirs = [d for d in os.listdir(root) if d.isdigit()]
assert len(dirs) == 1, dirs
m = json.load(open(os.path.join(root, dirs[0], "snapshot.json")))
lines = re.findall(r"STATE DIGEST #(\d+) ([0-9A-Fa-f]{64}) wallets (\d+) checkpoint$", open(log, errors="replace").read(), re.M)
saved = {int(s): (d.lower(), int(w)) for s, d, w in lines}
if saved.get(m["seq"]) != (m["state_digest"], m["wallets"]):
    print(f"FAIL: format-2 snapshot of #{m['seq']} declares {m['state_digest']}, the checkpoint logged {saved.get(m['seq'])}")
    sys.exit(1)
print(f"snapshot test: format-2 snapshot of #{m['seq']} ({m['first_block']}..{m['seq']}), digest as logged at the checkpoint, {len(m['files'])} files")
PY
        start_node "$PRUNE_NODE"
        rc=0
        if [ "$SNAPSHOT_FORMAT" = 1 ]; then
            if [ "$SNAPSHOT_CORRUPT" = 1 ]; then
                f=$(ls "$WORK"/snapshot/credits-pruned-*.tar.zst)
                head -c $(( $(stat -c %s "$f") / 2 )) "$f" > "$f.cut" && mv "$f.cut" "$f"
                echo "snapshot test: archive truncated"
            fi
            "$REPO/packaging/docker/snapshot-restore.sh" "$WORK/n$JOIN_NODE" "$WORK/snapshot/latest.json" \
                > "$WORK/restore.log" 2>&1 || rc=$?
        else
            manifest=$(ls "$WORK"/snapshot2/*/snapshot.json)
            if [ "$SNAPSHOT_VIA" = download ]; then
                # the release layout: the manifest, and each file as s<seq>-<name>
                seq=$(basename "$(dirname "$manifest")")
                mkdir -p "$WORK/release"
                cp "$manifest" "$WORK/release/snapshot.json"
                for f in "$(dirname "$manifest")"/*; do
                    [ "$(basename "$f")" = snapshot.json ] || cp "$f" "$WORK/release/s$seq-$(basename "$f")"
                done
                if [ "$SNAPSHOT_CORRUPT" = 1 ]; then
                    f="$WORK/release/s$seq-blocks.bin.lz4"
                    head -c $(( $(stat -c %s "$f") / 2 )) "$f" > "$f.cut" && mv "$f.cut" "$f"
                    echo "snapshot test: s$seq-blocks.bin.lz4 truncated on the web server"
                fi
                python3 -m http.server 18080 --bind 127.0.0.1 --directory "$WORK/release" > "$WORK/http.log" 2>&1 &
                http_pid=$!
                for _ in $(seq 1 20); do curl -fs -o /dev/null http://127.0.0.1:18080/snapshot.json && break; sleep 0.5; done
                (cd "$WORK/n$JOIN_NODE" && exec "$BIN" --db-path db --config-file config.ini --download-snapshot http://127.0.0.1:18080/snapshot.json) \
                    > "$WORK/restore.log" 2>&1 || rc=$?
                kill "$http_pid" 2>/dev/null || true
                grep -a 'download-snapshot:\|import-snapshot:' "$WORK/restore.log" > "$WORK/restore.short" || true
                mv "$WORK/restore.short" "$WORK/restore.log"
                if [ "$SNAPSHOT_CORRUPT" = 1 ] && [ -n "$(ls -A "$WORK/n$JOIN_NODE/db" 2>/dev/null | grep -v '^\.lock$')" ]; then
                    echo "FAIL: a refused download left files in db/: $(ls -A "$WORK/n$JOIN_NODE/db")"; exit 1
                fi
            else
            if [ "$SNAPSHOT_CORRUPT" = 1 ]; then
                f="$(dirname "$manifest")/blocks.bin.lz4"
                head -c $(( $(stat -c %s "$f") / 2 )) "$f" > "$f.cut" && mv "$f.cut" "$f"
                echo "snapshot test: blocks.bin.lz4 truncated"
            fi
            # the joining node restores the snapshot itself into its configured backend
            (cd "$WORK/n$JOIN_NODE" && exec "$BIN" --db-path db --config-file config.ini --import-snapshot "$manifest") \
                > "$WORK/restore.log" 2>&1 || rc=$?
            grep -a 'import-snapshot:' "$WORK/restore.log" > "$WORK/restore.short" || true
            mv "$WORK/restore.short" "$WORK/restore.log"
            fi
        fi
        sed 's/^/snapshot test: /' "$WORK/restore.log"
        echo "snapshot test: restore exit $rc; n$JOIN_NODE joins at sequence $min"
        if [ "$SNAPSHOT_CORRUPT" = 1 ] && [ "$rc" != 2 ]; then echo "FAIL: a truncated snapshot was restored"; exit 1; fi
        if [ "$SNAPSHOT_CORRUPT" != 1 ] && [ "$rc" != 0 ]; then echo "FAIL: the snapshot was not restored"; exit 1; fi
        start_node "$JOIN_NODE"
        [ "$BACKFILL_NODE" != "$JOIN_NODE" ] || backfill_node_started
    fi

    if [ "$STORAGE_SWITCH_AT" -gt 0 ] && [ "$storage_switched" -eq 0 ] && [ "$min" -ge "$STORAGE_SWITCH_AT" ]; then
        storage_switched=1
        sw=$STORAGE_SWITCH_NODE
        pruned_before=$(grep -a 'pruned storage: blocks before .* removed' "$WORK/n$sw"/node.log | tail -1 | sed -E "s/.*blocks before ([0-9']+) removed.*/\1/" | tr -d "'")
        for i in $SWITCH_TO_PRUNED $sw; do kill -TERM "${PIDS[$i]}"; done
        for i in $SWITCH_TO_PRUNED $sw; do wait "${PIDS[$i]}" 2>/dev/null || true; done
        [ -z "$SWITCH_TO_PRUNED" ] || sed -i '/^db_backend=/a checkpoint_every=1000\ncheckpoint_keep=2\nprune_keep_blocks=300' "$WORK/n$SWITCH_TO_PRUNED/config.ini"
        sed -i 's/^prune_keep_blocks=.*/prune_keep_blocks=0/' "$WORK/n$sw/config.ini"
        [ -z "$BACKFILL_RATE" ] || sed -i "/^prune_keep_blocks=0/a backfill_rate=$BACKFILL_RATE" "$WORK/n$sw/config.ini"
        [ -z "$BACKFILL_BATCH" ] || sed -i "/^prune_keep_blocks=0/a backfill_batch=$BACKFILL_BATCH" "$WORK/n$sw/config.ini"
        [ -z "$BACKFILL_PER_TURN" ] || sed -i "/^prune_keep_blocks=0/a backfill_store_per_turn=$BACKFILL_PER_TURN" "$WORK/n$sw/config.ini"
        [ -z "$SWITCH_TO_PRUNED" ] || switch_lines5=$(wc -l < "$WORK/n$SWITCH_TO_PRUNED/node.log")
        switch_lines6=$(wc -l < "$WORK/n$sw/node.log")
        for i in $SWITCH_TO_PRUNED $sw; do start_node "$i"; done
        [ "$BACKFILL_NODE" != "$sw" ] || backfill_node_started
        echo "storage switch: ${SWITCH_TO_PRUNED:+n$SWITCH_TO_PRUNED full -> pruned, }n$sw pruned -> full at sequence $min (n$sw had pruned up to ${pruned_before:-none})"
    fi

    # backward sync under faults: the steps of BACKFILL_CRASH, each while the node fetches
    if [ "$bf_started" = 1 ] && [ -n "$BACKFILL_CRASH" ]; then
        b=$BACKFILL_NODE
        if [ -e "$WORK/backfill-crash" ] && ! kill -0 "${PIDS[$b]}" 2>/dev/null; then
            wait "${PIDS[$b]}" 2>/dev/null || true
            echo "backfill test: n$b stopped ($(cat "$WORK/backfill-crash")) at its oldest block $(grep -a 'oldest stored = ' "$WORK/n$b/node.log" | tail -1 | sed -E 's/.*oldest stored = ([0-9]+).*/\1/'), started again"
            rm -f "$WORK/backfill-crash"
            sleep 5
            start_node "$b"
            echo "${PIDS[$b]}" > "$WORK/backfill-pid"
            backfill_node_started
        elif [ ! -e "$WORK/backfill-crash" ] && [ "$bf_step" -lt "${#BF_STEPS[@]}" ] && [ "$(date +%s)" -ge "$bf_next_at" ] \
            && backfill_fetching "$b" && backfill_progressed "$b"; then
            step=${BF_STEPS[$bf_step]}
            bf_step=$((bf_step + 1))
            echo "${PIDS[$b]}" > "$WORK/backfill-pid"
            case "$step" in
                kill)
                    echo kill > "$WORK/backfill-crash"
                    kill -KILL "${PIDS[$b]}" 2>/dev/null || true ;;
                flushed)
                    echo "flushed" > "$WORK/backfill-crash"
                    n0=$(grep -ac 'BACKFILL: flushed' "$WORK/n$b/node.log" || true)
                    (
                        bl="$WORK/n$b/node.log"; bp=$(cat "$WORK/backfill-pid")
                        while [ "$(grep -ac 'BACKFILL: flushed' "$bl" || true)" -le "$n0" ] && kill -0 "$bp" 2>/dev/null; do sleep 0.1; done
                        kill -KILL "$bp" 2>/dev/null || true
                    ) & ;;
                unindexed)
                    # the node stores one block without its index entries and stops by itself
                    echo "unindexed" > "$WORK/backfill-crash"
                    : > "$WORK/n$b/testnet-backfill-crash-unindexed" ;;
                powercut)
                    echo "backfill test: SIGKILL every node while n$b backfills"
                    for i in $(seq 1 "$ALL_NODES"); do [ -n "${PIDS[$i]:-}" ] && kill -KILL "${PIDS[$i]}" 2>/dev/null || true; done
                    for i in $(seq 1 "$ALL_NODES"); do [ -n "${PIDS[$i]:-}" ] && wait "${PIDS[$i]}" 2>/dev/null || true; done
                    sleep 10
                    for i in $(seq 1 "$ALL_NODES"); do [ -n "${PIDS[$i]:-}" ] && start_node "$i"; done
                    backfill_node_started
                    echo "backfill test: network restarted" ;;
                *) echo "FAIL: unknown BACKFILL_CRASH step '$step'"; exit 1 ;;
            esac
            echo "backfill test: step $bf_step of ${#BF_STEPS[@]}: $step at sequence $min"
        fi
    fi
    # the histories while it backfills: the newest part of n1's, never another transaction
    if [ "$bf_started" = 1 ] && [ "$BACKFILL_HISTORY" = 1 ] && [ "$bf_mid_checked" = 0 ] && [ "$(date +%s)" -ge "$bf_next_at" ] \
        && [ ! -e "$WORK/backfill-crash" ] && backfill_fetching "$BACKFILL_NODE"; then
        bf_mid_checked=1
        (cd "$HERE" && python3 compare_histories.py "$WORK" "$NODES" "$MASTER_PUB" "$(api_port 1)" "$(api_port "$BACKFILL_NODE")" --partial) \
            | sed 's/^/backfill test: while fetching: /' || { echo "FAIL: n$BACKFILL_NODE's histories while it backfills"; exit 1; }
        echo "backfill test: n$BACKFILL_NODE's oldest block then: $(grep -a 'oldest stored = ' "$WORK/n$BACKFILL_NODE/node.log" | tail -1 | sed -E 's/.*oldest stored = ([0-9]+).*/\1/')"
    fi

    if [ "$CONVERT_AT" -gt 0 ] && [ "${converted:-0}" -eq 0 ] && [ "$min" -ge "$CONVERT_AT" ]; then
        converted=1
        for i in 4 6; do kill -TERM "${PIDS[$i]}"; done
        for i in 4 6; do wait "${PIDS[$i]}" 2>/dev/null || true; done
        sed -i 's/^db_backend=.*/db_backend=lmdb/' "$WORK/n4/config.ini"
        sed -i 's/^db_backend=.*/db_backend=rocksdb/' "$WORK/n6/config.ini"
        t0=$(date +%s)
        (cd "$WORK/n4" && "$BIN" --db-path db --config-file config.ini --convert-only --convert-batch 200 </dev/null >> stdout.log 2>&1) \
            || { echo "FAIL: n4 conversion to lmdb failed"; tail -20 "$WORK/n4/stdout.log"; exit 1; }
        echo "convert test: n4 berkeleydb -> lmdb at sequence $min in $(( $(date +%s) - t0 )) s"
        # node.log is appended across restarts: remember where the start after the conversion begins
        convert_lines4=$(wc -l < "$WORK/n4/node.log")
        start_node 4
        # n6 is killed twice at fixed points (testnet-convert-kill, read once by test-network builds): after
        # its second batch of 50, then, resumed, with every block converted and verified but before the
        # old database is compared and deleted. Its BerkeleyDB files are then damaged, as a crash in a
        # compaction can leave them (a log recovery cannot replay): the next start cannot open them
        # and must finish without them, every block being in db/.convert-new.
        convert6() {
            echo "$1" > "$WORK/n6/testnet-convert-kill"
            # a hang is killed after 300 s (exit 137, like the kill the node gives itself): the checks
            # below then fail instead of the whole job
            (cd "$WORK/n6" && exec timeout -s KILL 300 "$BIN" --db-path db --config-file config.ini --convert-db --convert-batch 50 </dev/null >> stdout.log 2>&1) \
                && { echo "FAIL: n6 was not killed at its conversion point $1"; tail -20 "$WORK/n6/stdout.log"; exit 1; }
            [ -f "$WORK/n6/db/.convert" ] || { echo "FAIL: n6 was killed at $1 but has no db/.convert to resume"; tail -20 "$WORK/n6/stdout.log"; exit 1; }
            [ ! -e "$WORK/n6/testnet-convert-kill" ] || { echo "FAIL: n6 did not read testnet-convert-kill"; exit 1; }
        }
        convert6 2
        # the kill comes as the second batch leaves the old database, before its "converted blocks" line:
        # one line, and two batches of 50 recorded below the last block
        n6first=$(sed -n 's/^first=//p' "$WORK/n6/db/.convert")
        n6last=$(sed -n 's/^last=//p' "$WORK/n6/db/.convert")
        [ -n "$n6first" ] && [ -n "$n6last" ] || { echo "FAIL: n6 db/.convert has no first/last"; cat "$WORK/n6/db/.convert"; exit 1; }
        [ "$(grep -ac 'converted blocks' "$WORK/n6/stdout.log")" -eq 1 ] && grep -aq "^done_down_to=$(( n6last - 99 ))\$" "$WORK/n6/db/.convert" \
            || { echo "FAIL: n6 was not killed after its second batch"; cat "$WORK/n6/db/.convert"; tail -20 "$WORK/n6/stdout.log"; exit 1; }
        convert6 checked
        grep -aq "^done_down_to=$n6first\$" "$WORK/n6/db/.convert" && grep -aq '^phase=blocks$' "$WORK/n6/db/.convert" \
            || { echo "FAIL: n6 was not killed with every block converted"; cat "$WORK/n6/db/.convert"; exit 1; }
        # the first page (the table's metadata) of both block tables overwritten with garbage (not zeros,
        # which BerkeleyDB may take for a file being created): neither recovery nor open can use them
        for f in blockchain.db sequence.db; do
            [ -f "$WORK/n6/db/$f" ] || { echo "FAIL: n6 has no db/$f to damage"; ls -la "$WORK/n6/db"; exit 1; }
            head -c 4096 /dev/zero | tr '\0' '\253' | dd of="$WORK/n6/db/$f" bs=4096 count=1 conv=notrunc status=none
        done
        convert_lines6=$(wc -l < "$WORK/n6/node.log")
        echo "convert test: n6 killed after a batch and after the last check of its conversion to rocksdb, berkeleydb files damaged, restarting it"
        # the extra arguments are a temporary of this call only: a later restart of n6 does not convert again
        EXTRA_ARGS_6="--convert-db --convert-batch 50" start_node 6
    fi

    if [ "$INDEX_LOSS_AT" -gt 0 ] && [ "${index_lost:-0}" -eq 0 ] && [ "$min" -ge "$INDEX_LOSS_AT" ] \
        && { [ "$INDEX_LOSS_NODE" != "$PRUNE_NODE" ] \
             || grep -aq 'pruned storage: blocks before .* removed' "$WORK/n$INDEX_LOSS_NODE/node.log"; }; then
        index_lost=1
        kill -TERM "${PIDS[$INDEX_LOSS_NODE]}"; wait "${PIDS[$INDEX_LOSS_NODE]}" 2>/dev/null || true
        pkill -f "cs.testnet.node=n$INDEX_LOSS_NODE " 2>/dev/null || true
        rm -rf "$WORK/n$INDEX_LOSS_NODE/caches/indexdb"
        index_lines=$(wc -l < "$WORK/n$INDEX_LOSS_NODE/node.log")
        start_node "$INDEX_LOSS_NODE"
        echo "index loss test: n$INDEX_LOSS_NODE restarted without its transaction index at sequence $min"
    fi

    if [ "$HASHDB_DAMAGE_AT" -gt 0 ] && [ "${hashdb_damaged:-0}" -eq 0 ] && [ "$min" -ge "$HASHDB_DAMAGE_AT" ]; then
        hashdb_damaged=1
        hd=$HASHDB_DAMAGE_NODE
        kill -TERM "${PIDS[$hd]}"; wait "${PIDS[$hd]}" 2>/dev/null || true
        pkill -f "cs.testnet.node=n$hd " 2>/dev/null || true
        if [ "$HASHDB_DAMAGE" = remove ]; then
            rm -rf "$WORK/n$hd/caches/hashdb"
        else
            # zeros over the pages after the two meta pages, up to the last page in use
            pages=$("$(dirname "$MDB_COPY")/mdb_stat" -e "$WORK/n$hd/caches/hashdb" | sed -nE 's/.*Number of pages used: ([0-9]+).*/\1/p')
            [ "${pages:-0}" -gt 4 ] || { echo "FAIL: n$hd hashdb has only ${pages:-no} pages in use"; exit 1; }
            dd if=/dev/zero of="$WORK/n$hd/caches/hashdb/data.mdb" bs=4096 seek=2 count=$(( pages - 2 )) conv=notrunc 2>/dev/null
            if "$REPO/packaging/docker/lmdb-check.sh" "$(dirname "$MDB_COPY")" "$WORK/n$hd/caches/hashdb" 2>/dev/null; then
                echo "FAIL: n$hd hashdb is still whole after the damage"; exit 1
            fi
        fi
        hashdb_lines=$(wc -l < "$WORK/n$hd/node.log")
        hashdb_restart_at=$((min + 150))
        start_node "$hd"
        echo "hashdb test: n$hd restarted with its block hashes database damaged ($HASHDB_DAMAGE) at sequence $min"
    fi
    if [ "${hashdb_damaged:-0}" -eq 1 ] && [ -n "${hashdb_restart_at:-}" ] && [ "$min" -ge "$hashdb_restart_at" ]; then
        hashdb_restart_at=""
        if ! tail -n +"$((hashdb_lines + 1))" "$WORK/n$HASHDB_DAMAGE_NODE/node.log" | grep -aq 'blockHashes rebuilt from the stored blocks'; then
            kill -TERM "${PIDS[$HASHDB_DAMAGE_NODE]}"; wait "${PIDS[$HASHDB_DAMAGE_NODE]}" 2>/dev/null || true
            pkill -f "cs.testnet.node=n$HASHDB_DAMAGE_NODE " 2>/dev/null || true
            start_node "$HASHDB_DAMAGE_NODE"
            echo "hashdb test: n$HASHDB_DAMAGE_NODE restarted once more at sequence $min, it had not rebuilt yet"
        fi
    fi

    # SIGTERM, then SIGKILL in the middle of the shutdown, as docker stop after its timeout
    if [ "$TERM_KILL_NODE" -gt 0 ] && [ "$term_kills" -lt "$TERM_KILL_TIMES" ] && [ "$min" -ge "$TERM_KILL_FROM" ] \
        && [ "$(date +%s)" -ge "$term_kill_next" ]; then
        term_kills=$((term_kills + 1))
        tk_k=$TERM_KILL_NODE
        tk_log="$WORK/n$tk_k/node.log"
        if [ $((term_kills % 2)) -eq 1 ]; then tk_mark='STOP REQUESTED'; else tk_mark='try to save caches for QUICK START'; fi
        tk_before_mark=$(grep -ac "$tk_mark" "$tk_log" || true)
        tk_before_saved=$(grep -ac 'caches for QUICK START saved' "$tk_log" || true)
        tk_at=$(seq_of "$tk_k")
        kill -TERM "${PIDS[$tk_k]}" 2>/dev/null || true
        tk_deadline=$(( $(date +%s) + 120 ))
        while [ "$(grep -ac "$tk_mark" "$tk_log" || true)" -le "${tk_before_mark:-0}" ] && kill -0 "${PIDS[$tk_k]}" 2>/dev/null \
            && [ "$(date +%s)" -lt "$tk_deadline" ]; do
            sleep 0.02
        done
        # odd kills: a little later, so that the storage is closing; even ones: at once
        [ $((term_kills % 2)) -eq 1 ] && sleep "0.$((RANDOM % 5))"
        if kill -0 "${PIDS[$tk_k]}" 2>/dev/null; then
            kill -KILL "${PIDS[$tk_k]}" 2>/dev/null || true
            if [ "$(grep -ac 'caches for QUICK START saved' "$tk_log" || true)" -le "${tk_before_saved:-0}" ]; then
                term_kill_during_save=$((term_kill_during_save + 1))
                tk_landed="before the caches were saved"
            else
                tk_landed="after the caches were saved"
            fi
        else
            tk_landed="too late: the node had already exited"
        fi
        wait "${PIDS[$tk_k]}" 2>/dev/null || true
        pkill -KILL -f "cs.testnet.node=n$tk_k " 2>/dev/null || true
        echo "term-kill test: SIGTERM then SIGKILL n$tk_k (kill $term_kills of $TERM_KILL_TIMES, after \"$tk_mark\") at sequence $tk_at, $tk_landed"
        sleep 5
        start_node "$tk_k"
        term_kill_next=$(( $(date +%s) + 60 + RANDOM % 40 ))
    fi

    if [ "$DISK_FULL_NODE" -gt 0 ] && [ "$disk_filled_at" -eq 0 ] && [ "$min" -ge "$DISK_FULL_AT" ]; then
        dd if=/dev/zero of="$WORK/n$DISK_FULL_NODE/db/filler" bs=1M 2>/dev/null || true
        disk_filled_at=$(date +%s)
        echo "disk-full test: n$DISK_FULL_NODE block DB filled at sequence $min ($(df -h "$WORK/n$DISK_FULL_NODE/db" | tail -1 | awk '{print $4}') left)"
    fi
    if [ "$DISK_FULL_STOP" = 1 ] && [ "$disk_filled_at" -gt 0 ] && [ "${disk_stop_done:-0}" -eq 0 ] \
        && [ "$(date +%s)" -ge $((disk_filled_at + DISK_FULL_SECONDS / 2)) ]; then
        disk_stop_done=1
        if kill -0 "${PIDS[$DISK_FULL_NODE]}" 2>/dev/null; then
            kill -TERM "${PIDS[$DISK_FULL_NODE]}"
            stop_t0=$(date +%s)
            while kill -0 "${PIDS[$DISK_FULL_NODE]}" 2>/dev/null && [ $(( $(date +%s) - stop_t0 )) -lt 120 ]; do sleep 1; done
            if kill -0 "${PIDS[$DISK_FULL_NODE]}" 2>/dev/null; then
                echo "FAIL: n$DISK_FULL_NODE did not stop on SIGTERM within 120 s while its disk was full"
                kill -KILL "${PIDS[$DISK_FULL_NODE]}" 2>/dev/null || true
                exit 1
            fi
            wait "${PIDS[$DISK_FULL_NODE]}" 2>/dev/null || true
            pkill -f "cs.testnet.node=n$DISK_FULL_NODE " 2>/dev/null || true
            echo "disk-full test: n$DISK_FULL_NODE stopped on SIGTERM in $(( $(date +%s) - stop_t0 )) s with its disk full"
        fi
    fi
    if [ "$disk_filled_at" -gt 0 ] && [ "$disk_freed" -eq 0 ] && [ "$(date +%s)" -ge $((disk_filled_at + DISK_FULL_SECONDS)) ]; then
        rm -f "$WORK/n$DISK_FULL_NODE/db/filler"
        disk_freed=1
        echo "disk-full test: n$DISK_FULL_NODE block DB freed"
        # BerkeleyDB throws on ENOSPC and the node terminates: an operator would free space and
        # restart it, so do the same and require it to catch up with the same state
        if ! kill -0 "${PIDS[$DISK_FULL_NODE]}" 2>/dev/null; then
            echo "disk-full test: n$DISK_FULL_NODE had stopped ($(grep -ah 'terminate called\|what():' "$WORK/n$DISK_FULL_NODE"/stdout.log | tail -1)), restarting it"
            start_node "$DISK_FULL_NODE"
        fi
    fi

    if [ "$CHECKPOINT_AHEAD_AT" -gt 0 ] && [ "${ca_done:-0}" -eq 0 ] && [ "$min" -ge "$CHECKPOINT_AHEAD_AT" ]; then
        ca=$CHECKPOINT_AHEAD_NODE; ca_dir="$WORK/n$ca"
        ca_cps=$(ls "$ca_dir/qs" | grep -E '^[1-9][0-9]*$' | sort -n | tail -2)
        if [ "$(wc -w <<<"$ca_cps")" -ge 2 ]; then
            ca_done=1
            ca_top=$(( $(head -1 <<<"$ca_cps") - 5 ))
            kill -KILL "${PIDS[$ca]}" 2>/dev/null || true; wait "${PIDS[$ca]}" 2>/dev/null || true
            pkill -KILL -f "cs.testnet.node=n$ca " 2>/dev/null || true
            # offline (a host nobody listens on) with --set-bc-top, killed once the database is cut
            echo "127.0.0.1:9 11111111111111111111111111111111" > "$ca_dir/hosts-none.txt"
            awk -v port=$((BASE_PORT + 500 + ca)) '
                /^\[/ { section = $0 }
                /^hosts_filename=/ { print "hosts_filename=hosts-none.txt"; next }
                section == "[host_input]" && /^port=/ { print "port=" port; next }
                { print }' "$ca_dir/config.ini" > "$ca_dir/config-offline.ini"
            ca_before=$(grep -ac 'Changing consensus settings to' "$ca_dir/node.log" || true)
            rm -rf "$ca_dir/qs-keep"; mkdir -p "$ca_dir/qs-keep"
            for c in $ca_cps; do cp -a "$ca_dir/qs/$c" "$ca_dir/qs-keep/$c"; done
            (cd "$ca_dir" && exec "$BIN" --db-path db --config-file config-offline.ini --set-bc-top "$ca_top" </dev/null >> stdout.log 2>&1) &
            ca_pid=$!
            ca_t0=$(date +%s)
            until [ "$(grep -ac 'Changing consensus settings to' "$ca_dir/node.log" || true)" -gt "${ca_before:-0}" ] \
                || ! kill -0 "$ca_pid" 2>/dev/null || [ $(( $(date +%s) - ca_t0 )) -ge 120 ]; do sleep 1; done
            kill -KILL "$ca_pid" 2>/dev/null || true; wait "$ca_pid" 2>/dev/null || true
            pkill -KILL -f "cs.testnet.node=n$ca " 2>/dev/null || true
            # the cut removes the checkpoints above the new top itself; put them back (as a restored
            # backup of qs/ would), so that the start must set them aside
            for c in $ca_cps; do
                if [ -d "$ca_dir/qs/$c" ]; then
                    echo "FAIL: n$ca: --set-bc-top $ca_top left the checkpoint qs/$c above the new top"
                    exit 1
                fi
                cp -a "$ca_dir/qs-keep/$c" "$ca_dir/qs/$c"
            done
            rm -rf "$ca_dir/qs-keep"
            echo "checkpoint-ahead test: n$ca cut to block $ca_top, which removed its checkpoints $(tr '\n' ' ' <<<"$ca_cps")above it; put back, they are ahead of it"
            ca_lines=$(wc -l < "$ca_dir/node.log")
            ca_restarts=0
            start_node "$ca"
        fi
    fi
    if [ "${ca_done:-0}" -eq 1 ] && ! kill -0 "${PIDS[$CHECKPOINT_AHEAD_NODE]}" 2>/dev/null; then
        wait "${PIDS[$CHECKPOINT_AHEAD_NODE]}" 2>/dev/null || true
        pkill -KILL -f "cs.testnet.node=n$CHECKPOINT_AHEAD_NODE " 2>/dev/null || true
        ca_restarts=$((ca_restarts + 1))
        if [ "$ca_restarts" -gt 5 ]; then
            echo "FAIL: n$CHECKPOINT_AHEAD_NODE stopped at every start ($ca_restarts times) with checkpoints ahead of its blocks"
            tail -n +"$((ca_lines + 1))" "$WORK/n$CHECKPOINT_AHEAD_NODE/node.log" | grep -aE 'startSequence|ahead of the blocks|Couldn.t open|QUICK START' | tail -6
            exit 1
        fi
        echo "checkpoint-ahead test: n$CHECKPOINT_AHEAD_NODE exited, start $ca_restarts"
        sleep 3
        start_node "$CHECKPOINT_AHEAD_NODE"
    fi

    if [ "$APPLY_FAIL_AT" -gt 0 ] && [ "${apply_fail_set:-0}" -eq 0 ] && [ "$min" -ge "$APPLY_FAIL_AT" ]; then
        apply_fail_set=1
        af=$APPLY_FAIL_NODE
        af_seq=$(( $(seq_of "$af") + 20 ))
        echo "$af_seq" > "$WORK/n$af/testnet-fail-apply"
        af_lines=$(wc -l < "$WORK/n$af/node.log")
        af_t0=$(date +%s)
        echo "apply-fail test: n$af fails to apply block $af_seq"
        while kill -0 "${PIDS[$af]}" 2>/dev/null && [ $(( $(date +%s) - af_t0 )) -lt 240 ]; do sleep 1; done
        if kill -0 "${PIDS[$af]}" 2>/dev/null; then
            echo "FAIL: n$af did not stop after failing to apply block $af_seq"
            tail -n +"$((af_lines + 1))" "$WORK/n$af/node.log" | grep -aE "failed to apply|Couldn't save block|Pool already present" | head -5
            exit 1
        fi
        wait "${PIDS[$af]}" 2>/dev/null || true
        pkill -f "cs.testnet.node=n$af " 2>/dev/null || true
        echo "apply-fail test: n$af stopped $(( $(date +%s) - af_t0 )) s after the marker, restarting it"
        sleep 5
        start_node "$af"
    fi

    if [ "$API_LOAD_NODE" -gt 0 ] && [ -z "${API_LOAD_PID:-}" ] && [ "$min" -ge "$API_LOAD_FROM" ]; then
        python3 "$HERE/api_load.py" "127.0.0.1:$((9100 + API_LOAD_NODE))" "$WORK/api_load.stats" > "$WORK/api_load.log" 2>&1 &
        API_LOAD_PID=$!
        echo "api load: reading random blocks through n$API_LOAD_NODE's API from sequence $min"
    fi

    if [ "$FUND" = "1" ] && [ -z "$FUND_PID" ] && [ "$min" -ge "$FUND_AT" ]; then
        echo "funding nodes from the genesis key, then $LOAD_SECONDS s of transfers"
        python3 "$HERE/fund.py" "$WORK" "$NODES" "$MASTER_SEED" --load-seconds "$LOAD_SECONDS" \
            --dpos-at "$DPOS_AT" --reward-round "$REWARD_ROUND" --delegation-seconds "$DELEGATION_SECONDS" --min-stake "$MIN_STAKE" --syncro-round "$SYNCRO_ROUND" \
            --low-stake-nodes "$LOW_STAKE_NODES" --even-amount "$OFFICIAL_FUND" \
            $([ "$DELEGATE" = "1" ] && echo --delegations) $([ "$OFFICIAL_PARTITION_AT" -gt 0 ] && echo --chain-cut) > "$WORK/fund.log" 2>&1 &
        FUND_PID=$!
    fi

    if [ "$CONTRACTS" = "1" ] && [ -z "$CONTRACTS_PID" ] && grep -q "master transactions done" "$WORK/fund.log" 2>/dev/null; then
        echo "contracts: deploying and calling them through node 1"
        (cd "$HERE" && python3 contracts.py "$WORK" "$NODES" "$MASTER_SEED" \
            --ready-file "$WORK/contracts-ready" --wait-file "$WORK/restart-done" --wait-timeout $((TIMEOUT_MIN * 60)) \
            --check-nodes "$ALL_NODES" --final-file "$WORK/contracts-final" \
            --load-seconds "$CONTRACT_LOAD_SECONDS" --write-rate "$CONTRACT_WRITE_RATE" --read-rate "$CONTRACT_READ_RATE" \
            --stats-file "$WORK/contracts-stats.json" \
            $([ "$CONTRACT_DICE" = 1 ] && echo --dice --dice-block-file "$WORK/dice-block")) > "$WORK/contracts.log" 2>&1 &
        CONTRACTS_PID=$!
    fi
    if [ "$TOKENS" = "1" ] && [ "$CONTRACTS" = "1" ] && [ -z "$TOKENS_PID" ] && grep -q "load transfers sent" "$WORK/fund.log" 2>/dev/null \
        && { [ "$TOKENS_VIA" -eq 1 ] || [ "$RESTART_AT" -eq 0 ] || [ -e "$WORK/restart-done" ]; }; then
        echo "tokens: deploying and using tokens through node $TOKENS_VIA"
        (cd "$HERE" && python3 tokens.py "$WORK" "$NODES" --via "$TOKENS_VIA" --json "$WORK/tokens.json" \
            $([ "$TOKENS_STRICT_API" = 1 ] && echo --strict-api)) > "$WORK/tokens.log" 2>&1 &
        TOKENS_PID=$!
    fi
    if [ "$SAMPLE_CONTRACTS" = "1" ] && [ "$CONTRACTS" = "1" ] && [ -z "$SAMPLES_PID" ] && grep -q "load transfers sent" "$WORK/fund.log" 2>/dev/null; then
        echo "sample contracts: deploying samples/contracts with the sample clients through node 1"
        (
            status=0
            TOKEN_API=1 LABEL=python "$HERE/sample_contracts.sh" "$WORK" "$WORK/n$((NODES - 1))/NodePrivate.txt" \
                python3 "$REPO/samples/clients/python/credits_client.py" || status=1
            if [ -n "$SAMPLE_JAVA_CLIENT" ]; then
                # shellcheck disable=SC2086 # a command line: java and its arguments
                LABEL=java "$HERE/sample_contracts.sh" "$WORK" "$WORK/n$((NODES - 1))/NodePrivate.txt" $SAMPLE_JAVA_CLIENT || status=1
            fi
            exit $status
        ) > "$WORK/sample-contracts.log" 2>&1 &
        SAMPLES_PID=$!
    fi
    # contracts.py ended before its first calls were done: nothing would release the restart test
    if [ -n "$CONTRACTS_PID" ] && [ ! -e "$WORK/contracts-ready" ] && ! kill -0 "$CONTRACTS_PID" 2>/dev/null; then
        cat "$WORK/contracts.log"
        echo "FAIL: contracts.py ended before its first calls"
        exit 1
    fi
    # the calls after the restart must run on the restarted nodes too, so let them catch up first
    if [ "$CONTRACTS" = "1" ] && [ ! -e "$WORK/restart-done" ] && contracts_go_ready 2>/dev/null; then
        touch "$WORK/restart-done"
    fi

    # with contracts, not before the calls after the restart were let go
    if [ "$min" -ge "$TARGET_SEQ" ] && { [ "$JOIN_NODE" -eq 0 ] || [ "$join_seq" -ge "$TARGET_SEQ" ]; } \
        && { [ "$CONTRACTS" != "1" ] || [ -e "$WORK/restart-done" ]; } \
        && { [ "$SAMPLE_CONTRACTS" != "1" ] || [ -n "$SAMPLES_PID" ]; } \
        && { [ "$OUTAGE_NODE" -eq 0 ] || { [ "$outage_end" -gt 0 ] && [ "$(date +%s)" -ge $((outage_end + REJOIN_MINUTES * 60)) ] \
                && { [ "$OUTAGE_BLIP_AFTER" -eq 0 ] || { [ "$blip_end" -gt 0 ] && [ "$(date +%s)" -ge $((blip_end + REJOIN_MINUTES * 60)) ]; }; }; }; } \
        && { [ "$INFLATED_ROUNDS_AT" -eq 0 ] || { [ -n "$INFLATED_PID" ] && ! kill -0 "$INFLATED_PID" 2>/dev/null; }; } \
        && { [ "$RESET_NODE" -eq 0 ] || { [ "$reset_seen" -gt 0 ] && [ "$(date +%s)" -ge $((reset_seen + RESET_CHECK_MINUTES * 60)) ]; }; } \
        && { [ "$PARTIAL_NODE" -eq 0 ] \
             || { [ "$PARTIAL_EXPECT" = reset ] && [ "$partial_lifted" -gt 0 ] && [ "$(date +%s)" -ge $((partial_lifted + 60 + PARTIAL_CHECK_MINUTES * 60 + 10)) ]; } \
             || { [ "$PARTIAL_EXPECT" != reset ] && [ "$partial_from" -gt 0 ] && [ "$(date +%s)" -ge $((partial_from + PARTIAL_LAG_MINUTES * 60)) ]; }; } \
        && { [ "$LATE_NODE" -eq 0 ] || { [ "$late_from" -gt 0 ] && [ "$(date +%s)" -ge $((late_from + LATE_MINUTES * 60 + 10)) ]; }; } \
        && { [ "$SAMEPORT_NODE" -eq 0 ] || { [ "$sameport_at" -gt 0 ] && [ "$(date +%s)" -ge $((sameport_at + SAMEPORT_MINUTES * 60)) ]; }; }; then break; fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
        [ "$OFFICIAL_PARTITION_AT" -eq 0 ] || reorg_report
        [ -z "$rediscovery_fail" ] || echo "REDISCOVERY: $rediscovery_fail"
        echo "FAIL: not every node reached sequence $TARGET_SEQ within $TIMEOUT_MIN min"
        exit 1
    fi
done

# OUTAGE_NODE: did the node recover by itself? From 60 s after the network came back, for every node:
# round lag episodes (the rounds it was at when it saw a message two or more rounds ahead), slow
# rounds, the share of rounds it was trusted in and the gray-listings of its own key
if [ "$OUTAGE_NODE" -gt 0 ]; then
    from_stamp=$(date -d "$outage_end_stamp 60 seconds" '+%F %T')
    rejoin_status=0
    python3 - "$WORK" "$NODES" "$OUTAGE_NODE" "$from_stamp" "$REJOIN_MAX_LAG" "$REJOIN_MAX_GRAY" "$REJOIN_MAX_SLOW" \
        "${KEYS[$((OUTAGE_NODE - 1))]}" "$REJOIN_MAX_DIAL_FAILURES" <<'PY' || rejoin_status=$?
import re, sys
work, nodes, x, since, max_lag, max_gray, max_slow = (sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4],
                                                      int(sys.argv[5]), int(sys.argv[6]), int(sys.argv[7]))
key, max_dial = sys.argv[8], int(sys.argv[9])
# the peers that could not dial the node (p2p debug.log, "2026-11-24 10:06:43,496 DEBUG ..."): a peer
# that recorded a port where nothing listens drops what it sends the node (relayed round packages)
dial_failures = {}
for i in range(1, nodes + 1):
    if i == x:
        continue
    n = 0
    try:
        with open(f"{work}/n{i}/debug.log", errors="replace") as f:
            for line in f:
                if line[:19] >= since and key in line and "Cannot connect to remote node" in line:
                    n += 1
    except OSError:
        pass
    if n:
        dial_failures[i] = n
lag_re = re.compile(r"detect round lag \(global (\d+), local (\d+)[;)]")
rows = {}
for i in range(1, nodes + 1):
    r = dict(rounds=0, trusted=0, lag_lines=0, episodes=set(), slow=0, gray=0, removed=0, warn=0, sync=0)
    with open(f"{work}/n{i}/node.log", errors="replace") as f:
        for line in f:
            if line[1:20] < since:
                continue
            if "=====" in line and " R-" in line:
                r["rounds"] += 1
                if "TRUSTED [" in line:
                    r["trusted"] += 1
            elif "detect round lag" in line:
                r["lag_lines"] += 1
                m = lag_re.search(line)
                if m:
                    r["episodes"].add(int(m.group(2)))
            elif "last round >" in line:
                r["slow"] += 1
            elif "OWN KEY gray-listed" in line:
                r["gray"] += 1
            elif "neighbour removed" in line:
                r["removed"] += 1
            elif "ROUND LAG" in line:
                r["warn"] += 1
            elif "SYNC: requesting" in line:
                r["sync"] += 1
    rows[i] = r
print(f"REJOIN: from {since} (60 s after n{x} got its network back)")
print("REJOIN: node  rounds  trusted%  lag-episodes  lag-lines  slow-rounds  own-key-gray  neighbours-removed  lag-warnings  sync-requests")
for i, r in rows.items():
    share = 100.0 * r["trusted"] / r["rounds"] if r["rounds"] else 0.0
    print(f"REJOIN: n{i:<3}{'*' if i == x else ' '} {r['rounds']:6d}  {share:7.1f}%  {len(r['episodes']):12d}  {r['lag_lines']:9d}  "
          f"{r['slow']:11d}  {r['gray']:12d}  {r['removed']:18d}  {r['warn']:12d}  {r['sync']:13d}")
others = [len(r["episodes"]) for i, r in rows.items() if i != x]
rounds = sorted(r["rounds"] for i, r in rows.items() if i != x)
median = rounds[len(rounds) // 2] if rounds else 0
syncs = sorted(r["sync"] for i, r in rows.items() if i != x)
rx = rows[x]
# a node that gets no round package at all lags in no round of its own: it follows by SYNC only, with
# fewer rounds than the others and slow ones
failed_dials = sum(dial_failures.values())
print(f"REJOIN: peers that could not dial n{x}: " +
      (", ".join(f"n{i} {c} time(s)" for i, c in sorted(dial_failures.items())) or "none"))
ok = (len(rx["episodes"]) <= max_lag and rx["gray"] < max_gray and rx["rounds"] * 10 >= median * 9
      and rx["slow"] <= max_slow and failed_dials <= max_dial)
print(f"REJOIN RESULT: n{x} {'recovered' if ok else 'did NOT recover'}: {len(rx['episodes'])} round lag episodes "
      f"(others at most {max(others) if others else 0}, limit {max_lag}), own key gray-listed {rx['gray']} times (limit {max_gray - 1}), "
      f"{rx['rounds']} rounds against a median of {median} (at least 90 %), {rx['slow']} slow rounds (limit {max_slow}), "
      f"{rx['sync']} SYNC requests (others at most {syncs[-1] if syncs else 0}), {failed_dials} failed dials by "
      f"{len(dial_failures)} peer(s) (limit {max_dial}), trusted in {rx['trusted']} of {rx['rounds']} rounds")
sys.exit(0 if ok else 1)
PY
    [ "$rejoin_status" -eq 0 ] || { echo "FAIL: n$OUTAGE_NODE did not recover from the outage by itself"; exit 1; }
fi

# SAMEPORT_NODE: did the node behind the NAT keep its peers once a second node announced its address?
if [ "$SAMEPORT_NODE" -gt 0 ]; then
    sameport_status=0
    python3 - "$WORK" "$NODES" "$SAMEPORT_NODE" "$sameport_stamp" "$REJOIN_MAX_LAG" "$REJOIN_MAX_SLOW" \
        "${KEYS[$((SAMEPORT_NODE - 1))]}" "$SAMEPORT_KEY" "$REJOIN_MAX_DIAL_FAILURES" "$SAMEPORT_MAX_TIMEOUTS" \
        "$SAMEPORT_WARNINGS" <<'PY' || sameport_status=$?
import datetime, re, sys
work, nodes, x, since = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
max_lag, max_slow, key, key2 = int(sys.argv[5]), int(sys.argv[6]), sys.argv[7], sys.argv[8]
max_dial, max_timeouts, warnings = int(sys.argv[9]), int(sys.argv[10]), sys.argv[11] == "1"
until = (datetime.datetime.strptime(since, "%Y-%m-%d %H:%M:%S") + datetime.timedelta(seconds=60)).strftime("%Y-%m-%d %H:%M:%S")
second = nodes + 1


def lines(path):
    try:
        with open(path, errors="replace") as f:
            yield from f
    except OSError:
        return


# p2p debug.log lines start with "2026-11-27 19:13:30,810 DEBUG ...", node.log lines with "[2026-11-27 19:13:30..."
dial_failures, answered = {}, {}
for i in range(1, nodes + 2):
    for line in lines(f"{work}/n{i}/debug.log"):
        if line[:19] < since:
            continue
        if i != x and key in line and "Cannot connect to remote node" in line:
            dial_failures[i] = dial_failures.get(i, 0) + 1
        if " answered by " in line:
            answered[i] = answered.get(i, 0) + 1
# the first node's connections closed in the first minute after the start of the second one (on
# 2026-11-27 every connection with an official peer timed out 10 s after it), and later
closed = {"timeout": 0, "other": 0}
closed_later = 0
for line in lines(f"{work}/n{x}/debug.log"):
    if line[:19] < since or "was closed, active:" not in line:
        continue
    if line[:19] < until:
        closed["timeout" if "Connection timeout" in line else "other"] += 1
    else:
        closed_later += 1
lag_re = re.compile(r"detect round lag \(global (\d+), local (\d+)[;)]")
rows = {}
for i in range(1, nodes + 2):
    r = dict(rounds=0, trusted=0, episodes=set(), slow=0, gray=0, removed=0)
    for line in lines(f"{work}/n{i}/node.log"):
        if line[1:20] < since:
            continue
        if "=====" in line and " R-" in line:
            r["rounds"] += 1
            if "TRUSTED [" in line:
                r["trusted"] += 1
        elif "detect round lag" in line:
            m = lag_re.search(line)
            if m:
                r["episodes"].add(int(m.group(2)))
        elif "last round >" in line:
            r["slow"] += 1
        elif "OWN KEY gray-listed" in line:
            r["gray"] += 1
        elif "neighbour removed" in line:
            r["removed"] += 1
    rows[i] = r


def warned(i, text):
    return any(text in line for name in ("node.log", "debug.log", "stdout.log") for line in lines(f"{work}/n{i}/{name}"))


print(f"SAME PORT: from {since} (the start of n{second} {key2[:8]}, the second node behind the NAT of n{x} {key[:8]})")
print("SAME PORT: node  rounds  trusted%  lag-episodes  slow-rounds  own-key-gray  neighbours-removed")
for i, r in rows.items():
    share = 100.0 * r["trusted"] / r["rounds"] if r["rounds"] else 0.0
    mark = "*" if i == x else ("+" if i == second else " ")
    print(f"SAME PORT: n{i:<3}{mark} {r['rounds']:6d}  {share:7.1f}%  {len(r['episodes']):12d}  {r['slow']:11d}  "
          f"{r['gray']:12d}  {r['removed']:18d}")
others = [r for i, r in rows.items() if i not in (x, second)]
rounds = sorted(r["rounds"] for r in others)
median = rounds[len(rounds) // 2] if rounds else 0
shares = sorted(100.0 * r["trusted"] / r["rounds"] if r["rounds"] else 0.0 for r in others)
rx = rows[x]
failed_dials = sum(dial_failures.values())
print(f"SAME PORT: connections of n{x} closed in the first 60 s: {closed['timeout']} by timeout, {closed['other']} "
      f"otherwise; {closed_later} later")
print(f"SAME PORT: peers that could not dial n{x}: "
      + (", ".join(f"n{i} {c} time(s)" for i, c in sorted(dial_failures.items())) or "none"))
print("SAME PORT: dials answered by another id: "
      + (", ".join(f"n{i} {c}" for i, c in sorted(answered.items())) or "none"))
# the harness itself: a second node that never ran tested nothing
second_ran = any("Last written sequence" in line or "=====" in line
                 for name in ("node.log", "stdout.log") for line in lines(f"{work}/n{second}/{name}"))
print(f"SAME PORT: n{second} ran: {'yes' if second_ran else 'NO (no node.log progress: the harness failed)'}")
warn_second = warned(second, "answers at this node's address")
warn_first = warned(x, "is announced at this node's address")
print(f"SAME PORT: warning on n{second} (another node answers at its address): {'yes' if warn_second else 'no'}; "
      f"on n{x} (another node announced at its address): {'yes' if warn_first else 'no'}")
ok = (second_ran and rx["rounds"] * 10 >= median * 9 and len(rx["episodes"]) <= max_lag and rx["slow"] <= max_slow
      and closed["timeout"] <= max_timeouts and failed_dials <= max_dial
      and (not warnings or (warn_second and warn_first)))
print(f"SAME PORT RESULT: n{x} {'kept its peers' if ok else 'did NOT keep its peers'}: {rx['rounds']} rounds against a "
      f"median of {median} (at least 90 %), {len(rx['episodes'])} lag episodes (limit {max_lag}), {rx['slow']} slow rounds "
      f"(limit {max_slow}), {closed['timeout']} connections closed by timeout in the first 60 s (limit {max_timeouts}), "
      f"{failed_dials} failed dials (limit {max_dial}), trusted in {rx['trusted']} of {rx['rounds']} rounds (median "
      f"share of the others {shares[len(shares) // 2] if shares else 0:.1f} %)")
sys.exit(0 if ok else 1)
PY
    [ "$sameport_status" -eq 0 ] || { echo "FAIL: n$SAMEPORT_NODE lost its peers when a second node announced its address"; exit 1; }
fi

# RESET_NODE: network resets on the live network, and the node back afterwards
if [ "$RESET_NODE" -gt 0 ]; then
    lag_status=0
    python3 - "$WORK" "$NODES" "$RESET_NODE" "$RESET_AT_SEQ" <<'PY' || lag_status=$?
import re, sys
import datetime
work, nodes, x, wanted = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), len(sys.argv[4].split(","))
def stamp(line):
    return line[1:20]
def plus(st, seconds):
    t = datetime.datetime.strptime(st, "%Y-%m-%d %H:%M:%S") + datetime.timedelta(seconds=seconds)
    return t.strftime("%Y-%m-%d %H:%M:%S")
lines = open(f"{work}/n{x}/node.log", errors="replace").read().splitlines()
resets = [stamp(l) for l in lines if "TRANSPORT> network reset" in l]
problems = []
if len(resets) != wanted:
    problems.append(f"{len(resets)} network reset(s), {wanted} expected")
# the neighbours after each reset: removed by it, back within 60 s
for r in resets:
    removed = sum(1 for l in lines if "neighbour removed" in l and r <= stamp(l) <= plus(r, 10))
    back = sum(1 for l in lines if "new neighbour added" in l and r <= stamp(l) <= plus(r, 60))
    print(f"RESET: at {r}: {removed} neighbour(s) removed within 10 s, {back} added again within 60 s")
    if removed == 0:
        problems.append(f"the reset at {r} removed no neighbour")
    if back < removed:
        problems.append(f"after the reset at {r} only {back} of {removed} neighbours came back within 60 s")
since = plus(resets[-1], 60) if resets else "9999"
over = []
episodes = set()
rounds = trusted = 0
for l in lines:
    if stamp(l) < since:
        continue
    if "=====" in l and " R-" in l:
        rounds += 1
        trusted += 1 if "TRUSTED [" in l else 0
    m = re.search(r"detect round lag \(global (\d+), local (\d+)[;)]", l)
    if m:
        episodes.add(m.group(2))
others = []
for i in range(1, nodes + 1):
    if i == x:
        continue
    n = 0
    for l in open(f"{work}/n{i}/node.log", errors="replace"):
        if l[1:20] >= since and "=====" in l and " R-" in l:
            n += 1
    others.append(n)
others.sort()
median = others[len(others) // 2] if others else 0
if len(episodes) > 5:
    problems.append(f"{len(episodes)} lag episodes after the last reset")
if rounds * 10 < median * 9:
    problems.append(f"{rounds} rounds against a median of {median}")
if trusted == 0:
    problems.append("never trusted after the last reset")
print(f"RESET RESULT: n{x}: {len(resets)} network reset(s) at {', '.join(resets) or '-'}; "
      f"from {since}: {len(episodes)} lag episodes, {rounds} rounds (median {median}), trusted in {trusted}"
      + ("" if not problems else "; PROBLEMS: " + "; ".join(problems)))
sys.exit(1 if problems else 0)
PY
    [ "$lag_status" -eq 0 ] || { echo "FAIL: n$RESET_NODE did not reset its network sessions and recover as expected"; exit 1; }
fi

# PARTIAL_NODE: a node that receives part of the rounds; with the own-chain signal it confirms the
# ROUND LAG, resets its network and follows the rounds again (PARTIAL_EXPECT=reset), without it the lag
# is never confirmed (PARTIAL_EXPECT=lag)
if [ "$PARTIAL_NODE" -gt 0 ]; then
    partial_status=0
    python3 - "$WORK" "$NODES" "$PARTIAL_NODE" "$PARTIAL_AT" "$PARTIAL_EXPECT" "$PARTIAL_CHECK_MINUTES" "$PARTIAL_LAG_MINUTES" <<'PY' || partial_status=$?
import re, sys
import datetime
work, nodes, x, at, expect = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
check_min, lag_min = int(sys.argv[6]), int(sys.argv[7])
def stamp(line):
    return line[1:20]
def plus(st, seconds):
    t = datetime.datetime.strptime(st, "%Y-%m-%d %H:%M:%S") + datetime.timedelta(seconds=seconds)
    return t.strftime("%Y-%m-%d %H:%M:%S")
lines = open(f"{work}/n{x}/node.log", errors="replace").read().splitlines()
start = None
for l in lines:
    m = re.search(r"Last written sequence = ([0-9']+)", l)
    if m and int(m.group(1).replace("'", "")) >= at:
        start = stamp(l)
        break
problems = []
if start is None:
    print(f"PARTIAL RESULT: n{x} never reached block {at}")
    sys.exit(1)
resets = [stamp(l) for l in lines if "TRANSPORT> network reset" in l]
warnings = [l for l in lines if "ROUND LAG:" in l and "test " not in l]
lifted = [stamp(l) for l in lines if "test fault lifted" in l]
signals = sorted({m.group(1) for l in warnings for m in [re.search(r"signal: ([a-z+-]+)", l)] if m})
def span(a, b):
    # rounds of the node and the median of the others, lag episodes and blocks by SYNC of the node, in [a, b)
    rounds, episodes, synced = 0, set(), 0
    for l in lines:
        st = stamp(l)
        if st < a or st >= b:
            continue
        if "=====" in l and " R-" in l:
            rounds += 1
        m = re.search(r"detect round lag \(global (\d+), local (\d+)[;)]", l)
        if m:
            episodes.add(m.group(2))
        synced += 1 if "no round table to add trusted to pool" in l else 0
    others = []
    for i in range(1, nodes + 1):
        if i == x:
            continue
        n = 0
        for l in open(f"{work}/n{i}/node.log", errors="replace"):
            if a <= l[1:20] < b and "=====" in l and " R-" in l:
                n += 1
        others.append(n)
    others.sort()
    return rounds, (others[len(others) // 2] if others else 0), len(episodes), synced
first_lag = warnings[0] if warnings else ""
fault_end = resets[0] if resets else "9999"
r, med, ep, syn = span(plus(start, 60), fault_end)
print(f"PARTIAL: n{x} from block {at} ({start}) to {'its first network reset ' + fault_end if resets else 'the end'}: "
      f"{r} rounds against a median of {med}, {ep} lag episodes, {syn} rounds without a round table (block by SYNC)")
print(f"PARTIAL: {len(warnings)} ROUND LAG warning(s), signal(s) {', '.join(signals) or '-'}, {len(resets)} network reset(s) at {', '.join(resets) or '-'}")
if first_lag:
    print(f"PARTIAL: first warning: {first_lag[first_lag.find('ROUND LAG:'):]}")
if syn < 10:
    problems.append(f"only {syn} rounds without a round table while the fault was on: the fault did not act")
if ep < 10:
    problems.append(f"only {ep} lag episodes while the fault was on: the node did not hear the later rounds as on mainnet")
if expect == "reset":
    if not resets or not lifted:
        problems.append("no network reset: the partial reception was never confirmed as a ROUND LAG")
    else:
        if not any("own-chain" in s for s in signals):
            problems.append(f"the ROUND LAG was confirmed by {', '.join(signals) or 'nothing'}, not by the node's own chain")
        since = plus(lifted[0], 60)
        r2, med2, ep2, _ = span(since, plus(since, check_min * 60))
        print(f"PARTIAL: after the reset, from {since} for {check_min} min: {r2} rounds against a median of {med2}, {ep2} lag episodes")
        if r2 * 10 < med2 * 9:
            problems.append(f"after the reset {r2} rounds against a median of {med2}")
        if ep2 > 5:
            problems.append(f"{ep2} lag episodes after the reset")
        if r * 10 >= med * 6:
            problems.append(f"before the reset {r} rounds against a median of {med}: the node did not lag")
else:
    r3, med3, ep3, syn3 = span(plus(start, 60), plus(start, lag_min * 60))
    print(f"PARTIAL: for {lag_min} min from {plus(start, 60)}: {r3} rounds against a median of {med3}, {ep3} lag episodes, {syn3} rounds without a round table")
    if resets or warnings:
        problems.append(f"{len(warnings)} ROUND LAG warning(s) and {len(resets)} reset(s), none expected")
    if r3 * 10 >= med3 * 6:
        problems.append(f"{r3} rounds against a median of {med3}: the node did not keep lagging")
print(f"PARTIAL RESULT: n{x}, expected {expect}: " + ("PASS" if not problems else "PROBLEMS: " + "; ".join(problems)))
sys.exit(1 if problems else 0)
PY
    [ "$partial_status" -eq 0 ] || { echo "FAIL: n$PARTIAL_NODE with a partial reception did not behave as expected ($PARTIAL_EXPECT)"; exit 1; }
fi

# BADSIGS_NODE: round packages of some rounds fail that node's signature check; refused at the head,
# they must not keep the node out of the rounds for longer than about two rounds each
if [ "$BADSIGS_NODE" -gt 0 ]; then
    badsigs_status=0
    python3 - "$WORK" "$NODES" "$BADSIGS_NODE" "$BADSIGS_AT" <<'PY' || badsigs_status=$?
import re, sys
work, nodes, x, at = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
def stamp(line):
    return line[1:27]
import datetime
def ts(st):
    return datetime.datetime.strptime(st, "%Y-%m-%d %H:%M:%S.%f")
def header_round(line):
    m = re.search(r"=====+ R-([0-9']+)\.", line)
    return int(m.group(1).replace("'", "")) if m else None
lines = open(f"{work}/n{x}/node.log", errors="replace").read().splitlines()
start = None
for l in lines:
    m = re.search(r"Last written sequence = ([0-9']+)", l)
    if m and int(m.group(1).replace("'", "")) >= at:
        start = stamp(l)
        break
if start is None:
    print(f"BADSIGS RESULT: n{x} never reached block {at}")
    sys.exit(1)
end = stamp(lines[-1])
refused, headers = [], []
unverified = sum(1 for l in lines if "taken unverified" in l and stamp(l) >= start)
for i, l in enumerate(lines):
    m = re.search(r"round package R-([0-9']+) refused \(its signatures", l)
    if m:
        refused.append((i, int(m.group(1).replace("'", ""))))
    r = header_round(l)
    if r is not None:
        headers.append((i, r, stamp(l)))
refused_rounds = {r for _, r in refused}
# when each other node started each round
started = {}
for i in range(1, nodes + 1):
    if i == x:
        continue
    for l in open(f"{work}/n{i}/node.log", errors="replace"):
        r = header_round(l)
        if r is not None:
            started.setdefault(r, []).append(ts(l[1:27]))
gaps, times = [], []
for i, r in refused:
    nxt = next(((j, hr, st) for j, hr, st in headers if j > i and hr > r), None)
    if nxt is None:
        continue
    gaps.append(nxt[1] - r)
    others_t = sorted(started.get(nxt[1], []))
    if others_t:
        # behind the network: when this node started round x against the median start of x elsewhere
        times.append((ts(nxt[2]) - others_t[len(others_t) // 2]).total_seconds())
    print(f"BADSIGS: refused R-{r} at {stamp(lines[i])}, next round started R-{nxt[1]} at {nxt[2]}"
          + (f", {times[-1]:+.3f} s from the others' start of it" if others_t else ""))
def count_rounds(path):
    n = 0
    for l in open(path, errors="replace"):
        if start <= l[1:27] <= end and header_round(l) is not None:
            n += 1
    return n
mine = count_rounds(f"{work}/n{x}/node.log")
others = sorted(count_rounds(f"{work}/n{i}/node.log") for i in range(1, nodes + 1) if i != x)
med = others[len(others) // 2] if others else 0
gaps.sort(); times.sort()
def pct(v, p):
    return v[min(len(v) - 1, int(len(v) * p))] if v else None
print(f"BADSIGS: n{x} from {start}: {len(refused_rounds)} refused rounds, {len(refused)} refusal lines, {unverified} taken unverified; "
      f"{mine} rounds against a median of {med}")
print(f"BADSIGS: rounds from a refused round to the next round started: max {gaps[-1] if gaps else None}; "
      f"seconds behind the others at that round: max {times[-1] if times else None}")
problems = []
if not refused_rounds:
    problems.append("no refused round: the fault did not reach the head path (the node was never trusted)")
if unverified < 10:
    problems.append(f"only {unverified} packages taken unverified: the fault did not act on the node as a normal node")
if gaps and gaps[-1] > 3:
    problems.append(f"back {gaps[-1]} rounds after a refused one")
if times and times[-1] > 2:
    problems.append(f"{times[-1]:.1f} s behind the other nodes after a refused round")
if mine * 10 < med * 9:
    problems.append(f"{mine} rounds against a median of {med}")
print(f"BADSIGS RESULT: n{x}: " + ("PASS" if not problems else "PROBLEMS: " + "; ".join(problems)))
sys.exit(1 if problems else 0)
PY
    [ "$badsigs_status" -eq 0 ] || { echo "FAIL: n$BADSIGS_NODE did not recover from refused round packages as expected"; exit 1; }
fi

# LATE_NODE: round packages that do not reach a node until it asks; the node must ask in time
if [ "$LATE_NODE" -gt 0 ]; then
    late_status=0
    python3 - "$WORK" "$NODES" "$LATE_NODE" "$LATE_AT" "$LATE_EXPECT" "$LATE_MINUTES" <<'PY' || late_status=$?
import datetime, re, sys
work, nodes, x, at, expect, minutes = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], int(sys.argv[6])
def stamp(line):
    return line[1:27]
def ts(st):
    return datetime.datetime.strptime(st, "%Y-%m-%d %H:%M:%S.%f")
def header_round(line):
    m = re.search(r"=====+ R-([0-9']+)\.", line)
    return int(m.group(1).replace("'", "")) if m else None
def num(s):
    return int(s.replace("'", ""))
lines = open(f"{work}/n{x}/node.log", errors="replace").read().splitlines()
start = None
for l in lines:
    m = re.search(r"Last written sequence = ([0-9']+)", l)
    if m and num(m.group(1)) >= at:
        start = stamp(l)
        break
if start is None:
    print(f"LATE RESULT: n{x} never reached block {at}")
    sys.exit(1)
last = next(stamp(l) for l in reversed(lines) if l.startswith("[2"))
end_t = min(ts(start) + datetime.timedelta(minutes=minutes), ts(last))
end = end_t.strftime("%Y-%m-%d %H:%M:%S.%f")
def inside(l):
    return start <= stamp(l) <= end
dropped = {num(m.group(1)) for l in lines if inside(l) for m in [re.search(r"round table R-([0-9']+) dropped until requested", l)] if m}
asks = [l for l in lines if inside(l) and "not received" in l and ": asking " in l]
asks_stage3 = sum(1 for l in asks if "after stage 3" in l)
gray = sum(1 for l in lines if inside(l) and "OWN KEY gray-listed" in l)
mine_start = {}
for l in lines:
    r = header_round(l)
    if r is not None and inside(l):
        mine_start.setdefault(r, ts(stamp(l)))
started = {}
counts = []
for i in range(1, nodes + 1):
    if i == x:
        continue
    n = 0
    for l in open(f"{work}/n{i}/node.log", errors="replace"):
        r = header_round(l)
        if r is not None and start <= l[1:27] <= end:
            started.setdefault(r, []).append(ts(l[1:27]))
            n += 1
    counts.append(n)
counts.sort()
med = counts[len(counts) // 2] if counts else 0
behind = []
for r in sorted(dropped):
    if r in mine_start and started.get(r):
        o = sorted(started[r])
        behind.append((mine_start[r] - o[len(o) // 2]).total_seconds())
missed = sum(1 for r in dropped if r not in mine_start)
behind.sort()
def pct(v, p):
    return v[min(len(v) - 1, int(len(v) * p))] if v else None
print(f"LATE: n{x} {start} -> {end}: {len(dropped)} round tables held back, {len(asks)} asks ({asks_stage3} after stage 3), "
      f"{gray} own gray-listings, {len(mine_start)} rounds started against a median of {med}, {missed} held-back rounds never started")
print(f"LATE: seconds behind the others' start of a held-back round: median {pct(behind, 0.5)}, p90 {pct(behind, 0.9)}, max {behind[-1] if behind else None}")
if expect == "official":
    print(f"LATE RESULT: n{x}: baseline (official behaviour), not judged")
    sys.exit(0)
problems = []
if len(dropped) < 10:
    problems.append(f"only {len(dropped)} round tables held back: the fault did not act")
if not asks:
    problems.append("the node never asked for a late round package")
if med and len(mine_start) * 100 < med * 75:
    problems.append(f"{len(mine_start)} rounds against a median of {med}")
if behind and pct(behind, 0.5) > 1.0:
    problems.append(f"median {pct(behind, 0.5):.2f} s behind the others on held-back rounds")
if gray * 20 > max(len(dropped), 20):
    problems.append(f"{gray} own gray-listings for {len(dropped)} held-back rounds")
print(f"LATE RESULT: n{x}: " + ("PASS" if not problems else "PROBLEMS: " + "; ".join(problems)))
sys.exit(1 if problems else 0)
PY
    [ "$late_status" -eq 0 ] || { echo "FAIL: n$LATE_NODE did not get its late round packages in time"; exit 1; }
fi

# ROUND_LAG_NONE: a healthy network has no ROUND LAG and no network reset
if [ "$ROUND_LAG_NONE" = 1 ]; then
    none_bad=0
    for i in $(seq 1 "$NODES"); do
        log="$WORK/n$i/node.log"
        lag=$(grep -a 'ROUND LAG:' "$log" 2>/dev/null | grep -vc 'test ' || true)
        resets=$(grep -ac 'TRANSPORT> network reset' "$log" 2>/dev/null || true)
        episodes=$(grep -ac 'detect round lag' "$log" 2>/dev/null || true)
        echo "ROUND LAG NONE: n$i: $lag ROUND LAG warning(s), $resets network reset(s), $episodes lag line(s)"
        [ "$lag" -eq 0 ] && [ "$resets" -eq 0 ] || none_bad=1
    done
    [ "$none_bad" -eq 0 ] || { echo "FAIL: a ROUND LAG or a network reset in a healthy network"; exit 1; }
    echo "ROUND LAG NONE RESULT: PASS (no ROUND LAG, no network reset on $NODES nodes)"
fi

# INFLATED_ROUNDS_AT: the round lag one peer claimed was seen and logged, never taken for a ROUND LAG
if [ "$INFLATED_ROUNDS_AT" -gt 0 ]; then
    status=0; wait "$INFLATED_PID" 2>/dev/null || status=$?
    cat "$WORK/inflated-rounds.log"
    [ "$status" -eq 0 ] || { echo "FAIL: inflated_rounds.py could not keep its connection to n$INFLATED_ROUNDS_NODE"; exit 1; }
    log="$WORK/n$INFLATED_ROUNDS_NODE/node.log"
    seen=$(awk -v f="$inflated_from" 'substr($0, 2, 19) >= f' "$log" | grep -ac 'detect round lag' || true)
    unconfirmed=$(awk -v f="$inflated_from" 'substr($0, 2, 19) >= f' "$log" | grep -a 'detect round lag' | grep -ac '; 0 of ' || true)
    # the lines of the test settings (CS_TEST_ROUNDLAG) are no warning
    lag=$(grep -a 'ROUND LAG:' "$log" | grep -vc 'test ' || true)
    resets=$(grep -ac 'TRANSPORT> network reset' "$log" || true)
    echo "INFLATED ROUNDS RESULT: n$INFLATED_ROUNDS_NODE logged $seen lagging round(s) ($unconfirmed with no neighbour ahead), $lag ROUND LAG warning(s), $resets network reset(s)"
    [ "$seen" -ge 10 ] || { echo "FAIL: n$INFLATED_ROUNDS_NODE did not see the inflated rounds (the test sent nothing it read)"; exit 1; }
    [ "$lag" -eq 0 ] && [ "$resets" -eq 0 ] || { echo "FAIL: one peer with inflated rounds made n$INFLATED_ROUNDS_NODE see a ROUND LAG or reset its network"; exit 1; }
fi

# network identity for clients: GetNodeInfo on the diag port of every node, the same networkUuid on
# all the nodes of this build and communityVersion from their VERSION file
community=$(for i in $(seq 1 "$ALL_NODES"); do alt_node "$i" || echo "$i"; done | paste -sd, -)
python3 "$HERE/diag_info.py" "$ALL_NODES" "$CI_VERSION" --community "$community" \
    || { echo "FAIL: GetNodeInfo did not report the network identity"; exit 1; }

if [ -n "$CONTRACTS_PID" ]; then
    # every node, a joining one too, is at TARGET_SEQ: contracts.py may compare the states now
    touch "$WORK/contracts-final"
    # its own deadline: TIMEOUT_MIN is for reaching the target, and contracts.py still waits 60 s
    # and reads every node after it
    final_deadline=$(( $(date +%s) + 600 ))
    while kill -0 "$CONTRACTS_PID" 2>/dev/null && [ "$(date +%s)" -lt "$final_deadline" ]; do sleep 5; done
    if kill -0 "$CONTRACTS_PID" 2>/dev/null; then
        kill "$CONTRACTS_PID" 2>/dev/null || true
        cat "$WORK/contracts.log"
        echo "FAIL: contracts.py did not finish its final checks within 10 min of the target"
        exit 1
    fi
    contracts_status=0
    wait "$CONTRACTS_PID" || contracts_status=$?
    cat "$WORK/contracts.log"
    # an executor left running by a killed node keeps the port its successor needs
    if grep -l 'Address already in use' "$WORK"/n*/executor.log 2>/dev/null; then
        echo "FAIL: an executor could not bind its port (an orphan executor of a killed node)"
        exit 1
    fi
    for i in $(seq 1 "$NODES"); do
        echo "n$i executor: $(cat "$WORK/n$i"/log/*.txt 2>/dev/null | grep -ac . || true) log lines, $(grep -aci "SmartContractGet\|exception" "$WORK/n$i/node.log" 2>/dev/null || true) node log lines on SmartContractGet/exceptions"
    done
    if [ "$contracts_status" -ne 0 ]; then
        # the executor logs to log/executor-log-<day>.txt in its working directory (its logback.xml)
        tail -n 40 "$WORK"/n1/log/*.txt 2>/dev/null || true
        echo "FAIL: contract deploys or calls failed"
        exit 1
    fi
elif [ "$CONTRACTS" = "1" ]; then
    echo "FAIL: contracts.py never started"
    exit 1
fi

if [ -n "$TOKENS_PID" ]; then
    tokens_deadline=$(( $(date +%s) + 900 ))
    while kill -0 "$TOKENS_PID" 2>/dev/null && [ "$(date +%s)" -lt "$tokens_deadline" ]; do sleep 5; done
    if kill -0 "$TOKENS_PID" 2>/dev/null; then
        kill "$TOKENS_PID" 2>/dev/null || true
        cat "$WORK/tokens.log"
        echo "FAIL: tokens.py did not finish within 15 min of the target"
        exit 1
    fi
    tokens_status=0
    wait "$TOKENS_PID" || tokens_status=$?
    cat "$WORK/tokens.log"
    [ "$tokens_status" -eq 0 ] || { echo "FAIL: token checks failed"; exit 1; }
elif [ "$TOKENS" = "1" ]; then
    echo "FAIL: tokens.py never started (TOKENS=1 needs CONTRACTS=1 and FUND=1)"
    exit 1
fi

if [ -n "$SAMPLES_PID" ]; then
    samples_deadline=$(( $(date +%s) + 1200 ))
    while kill -0 "$SAMPLES_PID" 2>/dev/null && [ "$(date +%s)" -lt "$samples_deadline" ]; do sleep 5; done
    if kill -0 "$SAMPLES_PID" 2>/dev/null; then
        kill "$SAMPLES_PID" 2>/dev/null || true
        cat "$WORK/sample-contracts.log"
        echo "FAIL: the sample contracts did not finish within 20 min of the target"
        exit 1
    fi
    samples_status=0
    wait "$SAMPLES_PID" || samples_status=$?
    cat "$WORK/sample-contracts.log"
    [ "$samples_status" -eq 0 ] || { echo "FAIL: sample contract checks failed"; exit 1; }
elif [ "$SAMPLE_CONTRACTS" = "1" ]; then
    echo "FAIL: sample_contracts.sh never started (SAMPLE_CONTRACTS=1 needs CONTRACTS=1 and FUND=1)"
    exit 1
fi

if [ "$CHECKPOINT_AHEAD_AT" -gt 0 ]; then
    [ "${ca_done:-0}" = 1 ] || { echo "FAIL: the checkpoint-ahead test did not run (fewer than 2 checkpoints)"; exit 1; }
    after=$(tail -n +"$((ca_lines + 1))" "$WORK/n$CHECKPOINT_AHEAD_NODE/node.log")
    grep -aq 'is ahead of the blocks on disk, moving it to' <<<"$after" \
        || { echo "FAIL: n$CHECKPOINT_AHEAD_NODE set no checkpoint aside"; exit 1; }
    echo "checkpoint-ahead test: n$CHECKPOINT_AHEAD_NODE set $(grep -ac 'is ahead of the blocks on disk, moving it to' <<<"$after") checkpoint(s) aside in $ca_restarts failed start(s), then caught up"
fi
if [ "$APPLY_FAIL_AT" -gt 0 ]; then
    after=$(tail -n +"$((af_lines + 1))" "$WORK/n$APPLY_FAIL_NODE/node.log")
    grep -aq "failed to apply to the caches" <<<"$after" || { echo "FAIL: n$APPLY_FAIL_NODE never hit the injected failure"; exit 1; }
    ! grep -aq "Pool already present" <<<"$after" || { echo "FAIL: n$APPLY_FAIL_NODE offered a stored block again"; exit 1; }
    ! grep -aq "caches for QUICK START saved" <<<"$(awk '/failed to apply to the caches/{f=1} f' <<<"$after" | awk '/QUICK START!/{exit} {print}')" \
        || { echo "FAIL: n$APPLY_FAIL_NODE saved its caches after the failure"; exit 1; }
    echo "apply-fail test: n$APPLY_FAIL_NODE stopped without a checkpoint and caught up after a restart"
fi
if [ -n "${API_LOAD_PID:-}" ]; then
    kill -TERM "$API_LOAD_PID" 2>/dev/null || true
    wait "$API_LOAD_PID" 2>/dev/null || true
    API_LOAD_PID=
    stats=$(cat "$WORK/api_load.stats" 2>/dev/null || echo "calls=0 errors=0")
    echo "api load: $stats"
    load_calls=$(sed -nE 's/.*calls=([0-9]+).*/\1/p' <<<"$stats")
    [ "${load_calls:-0}" -ge 1000 ] || { echo "FAIL: the API load made only ${load_calls:-0} calls"; tail -20 "$WORK/api_load.log"; exit 1; }
fi

if [ -n "$FUND_PID" ]; then
    fund_status=0
    wait "$FUND_PID" || fund_status=$?
    cat "$WORK/fund.log"
    if [ "$fund_status" -ne 0 ]; then
        echo "FAIL: funding or transfers failed"
        exit 1
    fi
fi

if [ "$CRASH_NODE" -gt 0 ]; then
    echo "crash test: n$CRASH_NODE was killed $crashes time(s); it skipped $(grep -ah 'is not on this chain' "$WORK/n$CRASH_NODE"/*.log | wc -l) checkpoint(s) as not on the chain and logged $(grep -ah "Couldn't save block" "$WORK/n$CRASH_NODE"/*.log | wc -l) failed block saves"
    if [ "$crashes" -lt "$CRASH_TIMES" ]; then
        echo "FAIL: only $crashes of $CRASH_TIMES kills happened before the target sequence"
        exit 1
    fi
fi
if [ -n "$DB_BACKEND" ] || [ -n "$NODE_STORAGE" ]; then
    for i in $(seq 1 "$ALL_NODES"); do
        used=$(grep -ah 'block database: ' "$WORK/n$i"/*.log | tail -1 | sed 's/.*block database: //' || true)
        if official_node "$i"; then used="berkeleydb (official node)"; fi
        echo "n$i block database: $used"
        if [ -n "$NODE_STORAGE" ] && [ "${used%% *}" != "${STORE_BACKEND[$i]}" ]; then
            echo "FAIL: n$i was to run on ${STORE_BACKEND[$i]}"; exit 1
        fi
    done
fi

if [ "$DISK_FULL_NODE" -gt 0 ]; then
    echo "disk-full test: n$DISK_FULL_NODE logged $(grep -ah "Couldn't save block" "$WORK/n$DISK_FULL_NODE"/*.log | wc -l) failed block saves"
fi

if [ "$MIN_STAKE" -gt 0 ] && [ "$RESTART_AT" -gt 0 ]; then
    # order 22 lands well before the restart: once applied live, once more after the quick start
    applied=$(grep -ah "MinStakeValue changed to" "$WORK/n$NODES"/*.log | wc -l)
    echo "special orders: n$NODES applied order 22 $applied time(s)"
    if [ "$applied" -lt 2 ]; then
        echo "FAIL: n$NODES lost special order 22 across its quick start"
        exit 1
    fi
fi

# a crashed node left a core file: print where it stopped
for core in "$WORK"/core.* "$WORK"/n*/core*; do
    [ -f "$core" ] || continue
    echo "core dump $core:"
    # the binary of the node whose process left it (core.<name>.<pid>)
    core_bin=$BIN
    for i in $(seq 1 "$ALL_NODES"); do [ "${PIDS[$i]:-}" != "${core##*.}" ] || core_bin=$(bin_of "$i"); done
    gdb -q -batch -ex "bt 40" "$core_bin" "$core" 2>/dev/null | grep -E '^#' | head -n 40
done

for p in $PRUNED_NODES; do
    echo "pruned storage: n$p logged:"
    { grep -ah "pruned storage" "$WORK/n$p"/node.log || true; } | sed 's/^/  /' | tail -n 8
    # file by file, for the pruned node and a full one: block records, hash index, logs, environment
    for i in 1 "$p"; do
        echo "  n$i block DB $(du -sh "$WORK/n$i/db" 2>/dev/null | cut -f1): $(cd "$WORK/n$i/db" && du -k * 2>/dev/null | sort -k2 | awk '{printf "%s=%sK ", $2, $1}')"
        # LMDB caches: block hashes (seqdb, hashdb) and the transaction index (indexdb)
        echo "  n$i caches $(du -sh "$WORK/n$i/caches" 2>/dev/null | cut -f1): $(cd "$WORK/n$i/caches" 2>/dev/null && du -sk * 2>/dev/null | sort -k2 | awk '{printf "%s=%sK ", $2, $1}')"
    done
    if ! grep -aq "pruned storage: blocks before .* removed" "$WORK/n$p"/node.log; then
        echo "FAIL: n$p never pruned its storage"
        exit 1
    fi
done

# checkpoints of this build hold their last sequence: the correction for earlier builds stays unused
for i in $(seq 1 "$ALL_NODES"); do
    n=$(cat "$WORK/n$i"/*.log | grep -ac "but its caches already hold block" || true)
    if [ "${n:-0}" -gt 0 ]; then echo "n$i loaded $n checkpoint(s) one block behind their caches"; fi
done
if [ "$SNAPSHOT_AT" -gt 0 ]; then
    if [ "$SNAPSHOT_CORRUPT" = 1 ]; then
        grep -aq 'SLOW START' "$WORK/n$JOIN_NODE"/node.log || { echo "FAIL: n$JOIN_NODE did not sync from block 0"; exit 1; }
        echo "snapshot test: n$JOIN_NODE synced from block 0 after the truncated snapshot"
    else
        grep -aq 'Caches for QUICK START loaded successfully' "$WORK/n$JOIN_NODE"/node.log \
            || { echo "FAIL: n$JOIN_NODE did not start from the snapshot"; exit 1; }
        read -r snap_seq snap_digest < <(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m["seq"], m["state_digest"])' "$WORK/n$JOIN_NODE/snapshot.json")
        [[ "$snap_seq" =~ ^[0-9]+$ && "$snap_digest" =~ ^[0-9A-Fa-f]{64}$ ]] || { echo "FAIL: bad snapshot.json"; exit 1; }
        # the start-up digest: a checkpoint saved at shutdown labels it one block higher (S + 1)
        got=$(grep -a -m1 -E "STATE DIGEST #($snap_seq|$((snap_seq + 1))) " "$WORK/n$JOIN_NODE"/node.log | sed -E 's/.*STATE DIGEST #[0-9]+ ([0-9A-Fa-f]+).*/\1/' || true)
        [ "${got,,}" = "${snap_digest,,}" ] || { echo "FAIL: n$JOIN_NODE start-up digest ${got:-none} differs from the snapshot's $snap_digest"; exit 1; }
        echo "snapshot test: n$JOIN_NODE started from the snapshot at block $snap_seq with its digest $got"
    fi
fi
if [ "$JOIN_FETCH" = p2p ] && [ "$JOIN_EXPECT" = fallback ]; then
    jdir="$WORK/n$JOIN_NODE"
    jlog="$jdir/node.log"
    fail_join() {
        echo "FAIL: n$JOIN_NODE $1"
        { grep -a 'SNAPSHOT' "$jlog" || true; } | tail -40
        exit 1
    }
    # the fallback: no agreement in fetch_wait, the line naming the manual ways out, then block 0
    grep -aq 'SNAPSHOT: started with an empty database after' "$jlog" || fail_join "did not fall back to syncing from block 0"
    grep -aq -- '--download-snapshot' "$jlog" || fail_join "never logged the manual way out (--download-snapshot)"
    ! grep -aq 'SNAPSHOT: started from block ' "$jlog" || fail_join "started from a snapshot although too few sources served one"
    for f in snapshot.json snapshot.verified snapshot.mismatch snapshot-tmp db/.importing; do
        [ ! -e "$jdir/$f" ] || fail_join "has $f after the fallback"
    done
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 'SNAPSHOT: empty database' "$jlog" | sed 's/.*SNAPSHOT: //')"
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 'SNAPSHOT: started with an empty database' "$jlog" | sed 's/.*SNAPSHOT: //')"
elif [ "$JOIN_FETCH" = p2p ]; then
    jdir="$WORK/n$JOIN_NODE"
    jlog="$jdir/node.log"
    fail_join() {
        echo "FAIL: n$JOIN_NODE $1"
        { grep -a 'SNAPSHOT' "$jlog" || true; } | tail -40
        exit 1
    }
    S=$({ grep -a -m1 'SNAPSHOT: started from block ' "$jlog" || true; } | sed -E 's/.*started from block ([0-9]+).*/\1/')
    [ -n "$S" ] || fail_join "did not start from a snapshot fetched from its neighbours"
    # the agreed group: "SNAPSHOT: block S hash … digest … : N sources (keys …)", without a reason
    agreed=$({ grep -a -E "SNAPSHOT: block $S hash [0-9a-f.]+ digest [0-9a-f.]+ : [0-9]+ sources \(keys[^)]*\)$" "$jlog" || true; } | tail -1)
    agreed_n=$(sed -E 's/.* : ([0-9]+) sources.*/\1/' <<<"$agreed")
    [ "${agreed_n:-0}" -ge "$JOIN_MIN_SOURCES" ] || fail_join "agreed on block $S with ${agreed_n:-no} sources, $JOIN_MIN_SOURCES needed"
    for line in "SNAPSHOT: fetched block $S" "SNAPSHOT: importing block $S" "SNAPSHOT: imported block $S" \
                "Caches for QUICK START loaded successfully" "SNAPSHOT: snapshot.json verified at block $S"; do
        grep -aqF "$line" "$jlog" || fail_join "never logged '$line'"
    done
    grep -aqE "STATE DIGEST #$S [0-9A-Fa-f]+ wallets [0-9]+ checkpoint loaded" "$jlog" || fail_join "did not quick-start from qs/$S"
    for f in snapshot.verified snapshot.sources.json snapshot.json; do [ -f "$jdir/$f" ] || fail_join "has no $f"; done
    for f in snapshot-tmp db/.importing snapshot.mismatch; do [ ! -e "$jdir/$f" ] || fail_join "still has $f"; done
    # the digest of the agreed snapshot is the joiner's at its quick start
    read -r snap_seq snap_digest < <(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m["seq"], m["state_digest"])' "$jdir/snapshot.json")
    [ "$snap_seq" = "$S" ] || fail_join "snapshot.json is for block $snap_seq, not $S"
    got=$(grep -a -m1 -E "STATE DIGEST #$S " "$jlog" | sed -E 's/.*STATE DIGEST #[0-9]+ ([0-9A-Fa-f]+).*/\1/' || true)
    [ "${got,,}" = "${snap_digest,,}" ] || fail_join "start-up digest ${got:-none} differs from the snapshot's $snap_digest"
    # only nodes that announce snapshots are asked, and every source had a known address
    serving_keys=""
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do serving_keys="$serving_keys ${KEYS[$((i - 1))]}"; done
    for k in $({ grep -a -oE 'SNAPSHOT: asking [1-9A-HJ-NP-Za-km-z]+ for its manifest' "$jlog" || true; } | awk '{print $3}' | sort -u); do
        [[ " $serving_keys " == *" $k "* ]] || fail_join "asked $k, which does not serve, for a manifest"
    done
    unknown=$({ grep -a -oE '[0-9]+ not counted: address unknown' "$jlog" || true; } | awk '$1 > 0' | wc -l)
    [ "$unknown" -eq 0 ] || fail_join "counted no address for some sources ($unknown lines)"
    sources=$(python3 -c 'import json,sys; print(" ".join(s["key"] + "@" + s["address"] for s in json.load(open(sys.argv[1]))))' "$jdir/snapshot.sources.json")
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 'SNAPSHOT: empty database' "$jlog" | sed 's/.*SNAPSHOT: //')"
    echo "p2p join: n$JOIN_NODE agreed: $(sed 's/.*SNAPSHOT: //' <<<"$agreed")"
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 "SNAPSHOT: fetched block $S" "$jlog" | sed 's/.*SNAPSHOT: //')"
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 "SNAPSHOT: imported block $S" "$jlog" | sed 's/.*SNAPSHOT: //')"
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 -E "STATE DIGEST #$S .* checkpoint loaded" "$jlog" | sed 's/.*STATE DIGEST/STATE DIGEST/')"
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 'SNAPSHOT: snapshot.json verified' "$jlog" | sed 's/.*SNAPSHOT: //'); $(cat "$jdir/snapshot.verified")"
    echo "p2p join: n$JOIN_NODE $(grep -a -m1 'SNAPSHOT: started from block' "$jlog" | sed 's/.*SNAPSHOT: //'); sources: $sources"
    key8() { echo "${KEYS[$(($1 - 1))]:0:8}"; }
    if [ "$JOIN_KILL_DURING_FETCH" = 1 ]; then
        [ "${join_kills:-0}" -ge 2 ] || fail_join "was killed ${join_kills:-0} times, 2 expected (during the fetch and the import)"
        grep -aq 'SNAPSHOT: removed the files of an interrupted import' "$jdir/stdout.log" || fail_join "never removed the files of the killed import"
        grep -aq 'left by an interrupted fetch' "$jlog" || fail_join "never removed snapshot-tmp/ of the killed fetch"
        echo "p2p join: n$JOIN_NODE killed during the fetch and the import, cleaned up and joined"
    fi
    if [ "$FORGE_NODE" -gt 0 ]; then
        grep -aqE "SNAPSHOT: minority: .*$(key8 "$FORGE_NODE")" "$jlog" || fail_join "never logged n$FORGE_NODE's forged snapshot as a minority"
        ! grep -q "$(key8 "$FORGE_NODE")" <<<"$agreed" || fail_join "agreed on a group with n$FORGE_NODE's forged snapshot"
        echo "p2p join: n$FORGE_NODE's forged digest: $(grep -a -m1 "SNAPSHOT: minority: .*$(key8 "$FORGE_NODE")" "$jlog" | sed 's/.*SNAPSHOT: //')"
    fi
    if [ "$CORRUPT_NODE" -gt 0 ]; then
        ck=${KEYS[$((CORRUPT_NODE - 1))]}
        grep -aq "SNAPSHOT: rejected piece .* from $ck" "$jlog" || fail_join "never rejected a corrupt piece of n$CORRUPT_NODE"
        grep -aq "SNAPSHOT: source $ck .*not asked again" "$jlog" || fail_join "kept asking n$CORRUPT_NODE after its corrupt pieces"
        echo "p2p join: n$CORRUPT_NODE: $(grep -ac "SNAPSHOT: rejected piece .* from $ck" "$jlog") corrupt piece(s) rejected, then not asked again"
    fi
    if [ -n "$SNAPSHOT_LATE_SERVE_NODES" ]; then
        if [ "$JOIN_FALLBACK" = wait ]; then
            grep -aq 'Waiting for more sources (fetch_fallback=wait)' "$jlog" || fail_join "never logged that it waits for more sources"
        fi
        for i in ${SNAPSHOT_LATE_SERVE_NODES//,/ }; do
            grep -aq 'SNAPSHOT: serving block' "$WORK/n$i/node.log" || fail_join "n$i never served after its restart with serve=on"
            if [ "$JOIN_SOURCES" = file ]; then
                grep -aq "SNAPSHOT: asking ${KEYS[$((i - 1))]} for its manifest" "$jlog" || fail_join "never asked n$i, listed in snapshot_sources.txt"
            fi
        done
        echo "p2p join: n$JOIN_NODE waited for the late serving node(s) $SNAPSHOT_LATE_SERVE_NODES"
    fi
    joiner_key=${KEYS[$((JOIN_NODE - 1))]}
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do
        served=$({ grep -a "SNAPSHOT: served block $S to $joiner_key" "$WORK/n$i/node.log" || true; } | tail -1 | sed 's/.*SNAPSHOT: //')
        echo "p2p join: n$i ${served:-served part of the snapshot or nothing (a source logs only a complete download)}"
    done
    if [ "$BIN_ALT_OFFICIAL" = 1 ]; then
        # the official nodes never see the snapshot messages: the joiner asks only nodes that announce them
        for i in $(seq 2 2 "$NODES"); do
            ! grep -aqiE 'unknown message type|unknown.*type (40|41|42|43)\b' "$WORK/n$i"/*.log \
                || fail_join "sent n$i (official) a message it does not know"
        done
    fi
fi
if [ "$STORAGE_SWITCH_AT" -gt 0 ]; then
    # no "tail | grep -q" under pipefail: grep -q stops at the first match and tail fails on SIGPIPE
    sw=$STORAGE_SWITCH_NODE
    if [ -n "$SWITCH_TO_PRUNED" ]; then
        after5=$(tail -n +"$((switch_lines5 + 1))" "$WORK/n$SWITCH_TO_PRUNED/node.log")
        grep -aq 'pruned storage: blocks before .* removed' <<<"$after5" \
            || { echo "FAIL: n$SWITCH_TO_PRUNED did not prune after switching to pruned storage"; exit 1; }
    fi
    # the node now full must still start from the block its last pruning left, and prune no more
    after6=$(tail -n +"$((switch_lines6 + 1))" "$WORK/n$sw/node.log")
    oldest_after=$(grep -a -m1 'oldest block stored is' <<<"$after6" | sed -E 's/.*stored is //' | tr -d "'" || true)
    [ -n "$pruned_before" ] && [ "$oldest_after" = "$pruned_before" ] \
        || { echo "FAIL: n$sw had pruned up to ${pruned_before:-none}, its oldest block after the switch is ${oldest_after:-none}"; exit 1; }
    ! grep -aq 'pruned storage: blocks before .* removed' <<<"$after6" \
        || { echo "FAIL: n$sw kept pruning as a full node"; exit 1; }
    echo "storage switch: ${SWITCH_TO_PRUNED:+n$SWITCH_TO_PRUNED pruned after the switch; }n$sw, now full, keeps its oldest block $oldest_after and prunes no more"
fi
# backward sync under load: the consensus while the trusted n6 backfills, against the two minutes
# after it (both after the restart of the storage switch); BACKFILL_MEASURE=report only prints
if [ "$BACKFILL_MEASURE" != 0 ] && [ "$STORAGE_SWITCH_AT" -gt 0 ]; then
    python3 - "$WORK/n1/node.log" "$WORK/n6/node.log" "$BACKFILL_MEASURE" <<'PY' || { echo "FAIL: the consensus slowed down while n6 backfilled"; exit 1; }
import re, sys, datetime
stamp = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)\]")
def t(line):
    m = stamp.match(line)
    return datetime.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S.%f").replace(tzinfo=datetime.timezone.utc).timestamp() if m else None
def read(path):
    rounds, seqs, lines = [], [], []
    for line in open(path, errors="replace"):
        x = t(line)
        if x is None:
            continue
        if " R-" in line and "=====" in line:
            rounds.append(x)
        elif "Last written sequence = " in line:
            m = re.search(r"Last written sequence = ([0-9']+)", line)
            if m:
                seqs.append((x, int(m.group(1).replace("'", ""))))
        if "BACKFILL: " in line:
            lines.append((x, line.strip()))
    return rounds, seqs, lines
def stats(rounds, seqs, a, b):
    r = sorted(y - x for x, y in zip(rounds, rounds[1:]) if a <= x < b)
    s = [q for x, q in seqs if a <= x < b]
    rate = (s[-1] - s[0]) / (b - a) if len(s) > 1 else 0.0
    p95 = r[int(0.95 * (len(r) - 1))] if r else 0.0
    return rate, p95, (max(r) if r else 0.0), len(r)
judge = sys.argv[3] == "1"
n1 = read(sys.argv[1])
n6 = read(sys.argv[2])
first = next((x for x, l in n6[2] if "full node with blocks" in l), None)
end = next((x for x, l in n6[2] if "full history stored" in l), None)
if first is None or end is None:
    print("FAIL: n6 did not backfill")
    sys.exit(1)
# the requests start once n6 is in sync after its restart: the first "resumed", if it paused
start = next((x for x, l in n6[2] if x >= first and "BACKFILL: resumed" in l), first)
done_line = next(l for x, l in n6[2] if "full history stored" in l)
m = re.search(r"longest turn (\d+) ms", done_line)
longest = int(m.group(1)) if m else -1
print(f"backfill under load: n6 fetched for {end - start:.1f} s: {done_line.split('BACKFILL: ')[1]}")
ok = True
for name, (rounds, seqs, _) in (("n1", n1), ("n6", n6)):
    # every round that starts from the first request to 60 s later, against the two minutes after
    during = stats(rounds, seqs, start, max(end, start + 60))
    after = stats(rounds, seqs, end + 30, end + 150)
    print(f"backfill under load: {name}: while backfilling {during[0]:.2f} blocks/s, round p95 {during[1]:.2f} s, longest {during[2]:.2f} s "
          f"({during[3]} rounds); after {after[0]:.2f} blocks/s, round p95 {after[1]:.2f} s, longest {after[2]:.2f} s ({after[3]} rounds)")
    if not judge or during[3] < 10 or after[3] < 10:
        continue
    if during[0] < 0.8 * after[0]:
        print(f"FAIL: {name}: block rate {100 * (1 - during[0] / after[0]):.0f} % lower while backfilling (20 % allowed)")
        ok = False
    if during[1] > 1.5 * after[1]:
        print(f"FAIL: {name}: round time p95 {100 * (during[1] / after[1] - 1):.0f} % higher while backfilling (50 % allowed)")
        ok = False
if judge and longest > 250:
    print(f"FAIL: n6 held the processor thread {longest} ms in one turn (250 ms allowed)")
    ok = False
sys.exit(0 if ok else 1)
PY
fi
# backward sync: each full node that started above block 0 fetched the older blocks from its peers,
# refused none, ends with block 0 stored, and holds the same blocks as n1 (every 100th, over the API)
for i in $BACKFILL_NODES; do
    blog="$WORK/n$i/node.log"
    if grep -aq 'BACKFILL: full node with blocks' "$blog"; then
        grep -aq 'BACKFILL: full history stored' "$blog" \
            || { echo "FAIL: n$i did not finish backward sync"; { grep -a 'BACKFILL' "$blog" || true; } | tail -20; exit 1; }
        if [ -z "$BACKFILL_TAMPER" ]; then
            ! grep -aq 'BACKFILL: block .* rejected' "$blog" || { echo "FAIL: n$i refused blocks of honest peers"; grep -a 'rejected' "$blog" | head -5; exit 1; }
        fi
        last_status=$(grep -a 'Last written sequence = ' "$blog" | tail -1)
        [[ "$last_status" == *"oldest stored = 0"* ]] || { echo "FAIL: n$i last status line: $last_status"; exit 1; }
    elif grep -aq 'pruned storage: oldest block stored is' "$blog"; then
        echo "FAIL: n$i started above block 0 and did not start backward sync"; exit 1
    else
        # a snapshot from full sources holds every block from 0 (snapshot_blocks covers the chain)
        echo "backward sync: n$i holds the chain from block 0, nothing to fetch"
    fi
    s1=$(seq_of 1); si=$(seq_of "$i")
    bhead=$(( ${s1:-0} < ${si:-0} ? ${s1:-0} : ${si:-0} ))
    (cd "$HERE" && python3 blockhashes.py --head "$bhead" --step "$([ "$BACKFILL_COMPARE_ALL" = 1 ] && echo 1 || echo 100)" \
        "1:$(api_port 1)" "$i:$(api_port "$i")") \
        || { echo "FAIL: n$i holds other blocks than n1 after backward sync"; exit 1; }
    if grep -aq 'BACKFILL: full node with blocks' "$blog"; then
        echo "backward sync: n$i $(grep -a -m1 'BACKFILL: full node with blocks' "$blog" | sed 's/.*BACKFILL: //'); $(grep -a -m1 'BACKFILL: full history stored' "$blog" | sed 's/.*BACKFILL: //')"
    fi
done
if [ -n "$BACKFILL_NODE" ]; then
    b=$BACKFILL_NODE
    blog="$WORK/n$b/node.log"
    fail_bf() { echo "FAIL: n$b $1"; { grep -a 'BACKFILL\|trxIndex: re-indexed' "$blog" || true; } | tail -30; exit 1; }
    if [ "$BACKFILL_HISTORY" = 1 ]; then
        [ "$bf_mid_checked" = 1 ] || fail_bf "was never caught fetching to compare its histories midway"
        (cd "$HERE" && python3 compare_histories.py "$WORK" "$NODES" "$MASTER_PUB" "$(api_port 1)" "$(api_port "$b")") \
            | sed 's/^/backward sync: at the end: /' || fail_bf "holds other histories than n1"
        # the index is rebuilt once at the first start from a snapshot (the stored blocks only); after
        # the backfill started it is the online index, never the rebuild
        ! grep -aq 'Inconsistent transaction index' "$blog" || fail_bf "found an inconsistent transaction index"
        since=$(sed -n '/BACKFILL: full node with blocks/,$p' "$blog")
        ! grep -aq 'trxIndex: rebuilding' <<<"$since" || fail_bf "rebuilt its transaction index after the backfill started"
    fi
    if [ -n "$BACKFILL_CRASH" ]; then
        [ "$bf_step" -eq "${#BF_STEPS[@]}" ] || fail_bf "went through $bf_step of the ${#BF_STEPS[@]} steps of BACKFILL_CRASH before it finished"
        # every start resumed below the block the one before started from
        starts=$({ grep -a 'BACKFILL: full node with blocks' "$blog" || true; } | sed -E 's/.*with blocks ([0-9]+)\.\..*/\1/' | tr '\n' ' ')
        prev=""
        for f in $starts; do
            [ -z "$prev" ] || [ "$f" -lt "$prev" ] || fail_bf "started again from block $f after a start from $prev"
            prev=$f
        done
        if [[ ",$BACKFILL_CRASH," == *",unindexed,"* ]]; then
            grep -aq 'trxIndex: re-indexed 1 backfilled blocks' "$blog" || fail_bf "did not index again the block a crash left unindexed"
        fi
        echo "backward sync: n$b went through $BACKFILL_CRASH, started from blocks $starts$(grep -a -m1 'trxIndex: re-indexed' "$blog" | sed 's/.*trxIndex:/;/')"
    fi
    if [ -n "$BACKFILL_TAMPER" ]; then
        for entry in ${BACKFILL_TAMPER//,/ }; do
            want=$([ "${entry#*:}" = signature ] && echo 'rejected (signatures' || echo 'rejected (hash)')
            grep -aqF "$want" "$blog" || fail_bf "never logged '$want' for n${entry%%:*}'s altered blocks"
            grep -aqF "peer ${KEYS[$((${entry%%:*} - 1))]} sent a block that does not verify" "$blog" \
                || fail_bf "did not leave n${entry%%:*} out"
        done
        echo "backward sync: n$b refused $(grep -ac 'BACKFILL: block .* rejected' "$blog") altered blocks and left their peers out"
    fi
    if [ "$SYNCRO_ROUND" -gt 0 ]; then
        grep -aq 'answers with AwaitAnswer' "$blog" || fail_bf "never saw AwaitAnswer, with special order 35 active"
        dups=$({ grep -a 'refused a request as a duplicate' "$blog" || true; } | sed -E 's/.*peer ([1-9A-HJ-NP-Za-km-z]+) .*/\1/' | sort | uniq -c | awk '$1 > 1' | wc -l)
        [ "$dups" -eq 0 ] || fail_bf "got DuplicatedRequest more than once from $dups peers"
        echo "backward sync: order 35: $(grep -ac 'answers with AwaitAnswer' "$blog") peers paced, $(grep -ac 'refused a request as a duplicate' "$blog") duplicates"
    fi
fi
if [ "$CONVERT_AT" -gt 0 ]; then
    for i in 4 6; do
        want=$([ "$i" = 4 ] && echo lmdb || echo rocksdb)
        [ "$(cat "$WORK/n$i/db/.backend" 2>/dev/null)" = "$want" ] || { echo "FAIL: n$i db/.backend is not $want"; exit 1; }
        [ ! -e "$WORK/n$i/db/.convert" ] || { echo "FAIL: n$i still has db/.convert"; exit 1; }
        [ ! -e "$WORK/n$i/db/blockchain.db" ] || { echo "FAIL: n$i still has its BerkeleyDB files"; exit 1; }
        grep -aq 'conversion done' "$WORK/n$i/stdout.log" || { echo "FAIL: n$i did not finish its conversion"; exit 1; }
    done
    grep -aq "resuming the conversion .* below block $(( n6last - 99 ))\$" "$WORK/n6/stdout.log" || { echo "FAIL: n6 did not resume its conversion midway"; exit 1; }
    [ "$(grep -ac "resuming the conversion .* below block $n6first\$" "$WORK/n6/stdout.log")" -ge 1 ] || { echo "FAIL: n6 did not resume a fully converted database"; exit 1; }
    grep -aq 'finishing without it' "$WORK/n6/stdout.log" || { echo "FAIL: n6 did not finish without its damaged berkeleydb database"; exit 1; }
    for i in 4 6; do
        # QUICK START! goes to node.log (the file sink), not stdout.log; only the part since the restart
        lines_var="convert_lines$i"
        after=$(tail -n +"$(( ${!lines_var} + 1 ))" "$WORK/n$i/node.log")
        grep -aq 'QUICK START!' <<<"$after" || { echo "FAIL: n$i did not quick-start after the conversion"; exit 1; }
    done
    echo "convert test: n4 now lmdb, n6 now rocksdb (resumed after a kill), both quick-started"
fi
if [ "$TERM_KILL_NODE" -gt 0 ]; then
    [ "$term_kills" -eq "$TERM_KILL_TIMES" ] || { echo "FAIL: only $term_kills of $TERM_KILL_TIMES term-kills ran"; exit 1; }
    [ "$term_kill_during_save" -gt 0 ] || { echo "FAIL: no SIGKILL landed before n$TERM_KILL_NODE saved its caches"; exit 1; }
    echo "term-kill test: n$TERM_KILL_NODE was killed $term_kills time(s) while stopping, $term_kill_during_save before its caches were saved"
fi
if [ "$HASHDB_DAMAGE_AT" -gt 0 ]; then
    [ "${hashdb_damaged:-0}" = 1 ] || { echo "FAIL: the hashdb test did not run"; exit 1; }
    after=$(tail -n +"$((hashdb_lines + 1))" "$WORK/n$HASHDB_DAMAGE_NODE/node.log")
    grep -aq 'blockHashes rebuilt from the stored blocks' <<<"$after" \
        || { echo "FAIL: n$HASHDB_DAMAGE_NODE did not rebuild its block hashes databases"; exit 1; }
    since=$(awk '/blockHashes rebuilt from the stored blocks/{found=NR} END{print found}' <<<"$after")
    failures=$(tail -n +"$((since + 1))" <<<"$after" | grep -ac 'block hashes database exception' || true)
    [ "${failures:-0}" -eq 0 ] || { echo "FAIL: n$HASHDB_DAMAGE_NODE logged $failures block hashes failures after the rebuild"; exit 1; }
    echo "hashdb test: n$HASHDB_DAMAGE_NODE $(grep -a 'blockHashes rebuilt from the stored blocks' <<<"$after" | tail -1 | sed 's/.*blockHashes/blockHashes/'), no failure since"
fi
if [ "$INDEX_LOSS_AT" -gt 0 ]; then
    [ "${index_lost:-0}" = 1 ] || { echo "FAIL: the index loss test did not run on n$INDEX_LOSS_NODE"; exit 1; }
    after=$(tail -n +"$((index_lines + 1))" "$WORK/n$INDEX_LOSS_NODE/node.log")
    grep -aq 'QUICK START!' <<<"$after" || { echo "FAIL: n$INDEX_LOSS_NODE did not quick-start without its index"; exit 1; }
    grep -aq 'trxIndex rebuilt from the stored blocks' <<<"$after" \
        || { echo "FAIL: n$INDEX_LOSS_NODE did not rebuild its transaction index"; exit 1; }
    echo "index loss test: n$INDEX_LOSS_NODE quick-started and rebuilt its index: $(grep -a -m1 'trxIndex rebuilt from the stored blocks' <<<"$after" | sed 's/.*trxIndex/trxIndex/')"
fi
# every node started from an empty db/: the start-up check must have stayed silent there (it prints
# "block database:" only on a backend mismatch, a resume or --convert-only); n4 and n6 of the
# convert test are checked up to their conversion only
for i in $(seq 1 "$ALL_NODES"); do
    first_start=$(awk '/conversion done|resuming the conversion/{exit} {print}' "$WORK/n$i/stdout.log")
    if [ "$CONVERT_AT" -eq 0 ] || { [ "$i" != 4 ] && [ "$i" != 6 ]; }; then
        ! grep -aq 'block database:' <<<"$first_start" || { echo "FAIL: n$i printed a block database message on a normal start"; exit 1; }
    fi
done

# the round statistics of a node that applied a block twice no longer match its blockchain
for i in $(seq 1 "$ALL_NODES"); do
    n=$(cat "$WORK/n$i"/*.log | grep -ac "counted transactions is different" || true)
    if [ "${n:-0}" -gt 0 ]; then echo "n$i logged \"counted transactions is different\" $n time(s)"; fi
done

# every node logs "STATE DIGEST #<seq> <hex> wallets <n>"; at a sequence logged by several nodes the
# digests must be identical
python3 - "$WORK" "$ALL_NODES" "$FUND" "$NODES" "$({ [ "$SNAPSHOT_AT" -gt 0 ] || [ "$JOIN_FETCH" = p2p ]; } && echo 1 || echo 0)" "$BIN_ALT_OFFICIAL" "$(part_held_nodes)" <<'PY'
import collections, glob, re, sys
work, nodes, funded = sys.argv[1], int(sys.argv[2]), sys.argv[3] == "1"
# official nodes (the even ones with BIN_ALT_OFFICIAL) log no digest: their blocks are compared below
official = {i for i in range(2, nodes + 1, 2)} if sys.argv[6] == "1" else set()
# community nodes holding the fork after a partition (FORK HELD): on the other chain, compared among
# themselves, and not expected to reach block 1000
held = {int(x) for x in sys.argv[7].split()}
# a node that joins from a snapshot (imported or fetched over p2p) starts past block 1000: only the
# initial nodes log it
initial = int(sys.argv[4]) if int(sys.argv[5]) > 0 else nodes
initial -= len([i for i in official | held if i <= initial])
seen = collections.defaultdict(dict)
for i in range(1, nodes + 1):
    if i in official:
        continue
    for path in glob.glob(f"{work}/n{i}/*.log"):
        for m in re.finditer(r"STATE DIGEST #(\d+) ([0-9a-fA-F]+) wallets (\d+)", open(path, errors="replace").read()):
            seen[int(m.group(1))][i] = (m.group(2).lower(), int(m.group(3)))
ok = True
for seq in sorted(seen):
    for group, name in ((set(seen[seq]) - held, ""), (set(seen[seq]) & held, " (nodes holding the fork)")):
        if not group:
            continue
        values = {seen[seq][i] for i in group}
        status = "OK" if len(values) == 1 else "MISMATCH"
        if len(values) != 1:
            ok = False
        print(f"STATE DIGEST #{seq}{name}: {status} ({len(group)} nodes) {sorted(values)[:3]}")
got = len(set(seen.get(1000, {})) - held)
if initial > 0 and got < initial:
    print(f"FAIL: expected a STATE DIGEST #1000 from all {initial} nodes, got {got}")
    ok = False
if funded and 1000 in seen and max(w for _, w in seen[1000].values()) <= 2:
    print("FAIL: funding did not change the wallet state by block 1000")
    ok = False
sys.exit(0 if ok else 1)
PY
# CONTRACT_DICE: the block of the two plays at once is one where official nodes following the rounds
# live charge a payout fee to another player than this build. n1 (live) and the joining node (which
# synced it) must both log the EMITTED FEE RULE warning for it; the balances of the players were
# compared on every node by contracts.py, the state digests above
if [ "$CONTRACTS" = 1 ] && [ "$CONTRACT_DICE" = 1 ]; then
    dice_block=$(cat "$WORK/dice-block" 2>/dev/null || true)
    [[ "$dice_block" =~ ^[0-9]+$ ]] || { echo "FAIL: no block with the two Dice plays at once (${dice_block:-no file})"; exit 1; }
    dice_fmt=$(python3 -c 'import sys; print(f"{int(sys.argv[1]):,}".replace(",", "\x27"))' "$dice_block")
    required="1"
    if [ "$JOIN_PRUNED_AT" -gt 0 ] && [ "${SNAPSHOT_AT:-0}" -eq 0 ] && [ "$JOIN_FETCH" != p2p ] && ! alt_node "$JOIN_NODE"; then
        required="1 $JOIN_NODE"
    fi
    line="dice: block $dice_block (two plays at once), EMITTED FEE RULE logged by"
    for i in $(seq 1 "$ALL_NODES"); do
        alt_node "$i" && continue
        if grep -aq "EMITTED FEE RULE: block $dice_fmt " "$WORK/n$i/node.log" 2>/dev/null; then
            line+=" n$i"
        elif [[ " $required " == *" $i "* ]]; then
            echo "$line"
            echo "FAIL: n$i did not log EMITTED FEE RULE for block $dice_block"
            exit 1
        fi
    done
    echo "$line"
    grep -a -m1 "EMITTED FEE RULE: block $dice_fmt " "$WORK/n1/node.log" | cut -c1-600
    # the joiner synced the block: its state digests after it are n1's (a mismatch failed above already;
    # without a digest after the block, the players' balances compared by contracts.py are the check)
    if [[ "$required" == *" "* ]]; then
        python3 - "$WORK" "$JOIN_NODE" "$dice_block" <<'PY' || exit 1
import glob, re, sys
work, joiner, block = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
def digests(i):
    out = {}
    for path in glob.glob(f"{work}/n{i}/*.log"):
        for m in re.finditer(r"STATE DIGEST #(\d+) ([0-9a-fA-F]+) wallets (\d+)", open(path, errors="replace").read()):
            out[int(m.group(1))] = m.group(2).lower()
    return out
live, synced = digests(1), digests(joiner)
common = sorted(s for s in set(live) & set(synced) if s > block)
if not common:
    print(f"dice: no state digest after block {block} on both n1 and n{joiner}; the players' balances are the check")
    sys.exit(0)
bad = [s for s in common if live[s] != synced[s]]
print(f"dice: state digests of n1 (live) and n{joiner} (synced block {block}) at {common}: {'equal' if not bad else 'DIFFERENT at ' + str(bad)}")
sys.exit(1 if bad else 0)
PY
    fi
fi
# the other joining nodes: each started from a snapshot (or fell back, as JOIN_EXPECT says)
for i in $EXTRA_JOINERS; do
    log_i="$WORK/n$i/node.log"
    if [ "$JOIN_EXPECT" = fallback ]; then
        grep -aq 'SNAPSHOT: started with an empty database after' "$log_i" || { echo "FAIL: n$i did not fall back to block 0"; exit 1; }
    else
        grep -aq 'SNAPSHOT: started from block ' "$log_i" || { echo "FAIL: n$i did not start from a snapshot"; { grep -a 'SNAPSHOT' "$log_i" || true; } | tail -20; exit 1; }
        grep -aq 'SNAPSHOT: snapshot.json verified' "$log_i" || { echo "FAIL: n$i did not verify its snapshot"; exit 1; }
    fi
    [ ! -e "$WORK/n$i/snapshot.mismatch" ] || { echo "FAIL: n$i has snapshot.mismatch"; exit 1; }
    echo "p2p join: n$i $({ grep -a -m1 'SNAPSHOT: started' "$log_i" || true; } | sed 's/.*SNAPSHOT: //' | cut -c1-120)"
done

# the consensus while the snapshots are served: n1's block rate and round times in the same number of
# seconds before the joins and after they started
if [ "$STRESS_WINDOW" -gt 0 ] && [ -n "${join_started:-}" ]; then
    python3 - "$WORK/n1/node.log" "$join_started" "$STRESS_WINDOW" "$STRESS_RATE_DROP" "$STRESS_ROUND_RISE" <<'PY' || { echo "FAIL: the consensus slowed down while snapshots were served"; exit 1; }
import re, sys, datetime, statistics
log, start, window = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
max_drop, max_rise = float(sys.argv[4]), float(sys.argv[5])
stamp = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)\]")
def t(line):
    m = stamp.match(line)
    return datetime.datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S.%f").replace(tzinfo=datetime.timezone.utc).timestamp() if m else None
rounds, seqs = [], []
for line in open(log, errors="replace"):
    if " R-" in line and "=====" in line:
        x = t(line)
        if x is not None:
            rounds.append(x)
    elif "Last written sequence = " in line:
        x = t(line)
        m = re.search(r"Last written sequence = ([0-9']+)", line)
        if x is not None and m:
            seqs.append((x, int(m.group(1).replace("'", ""))))
def rate_in(a, b):
    s = [q for x, q in seqs if a <= x < b]
    return (s[-1] - s[0]) / (b - a) if len(s) > 1 else 0.0
def window_stats(a, b):
    r = [y - x for x, y in zip(rounds, rounds[1:]) if a <= x < b]
    # the median of the one-minute rates (at least 3 parts): a single slow minute, e.g. a burst of
    # lost packets, moves the median far less than the rate over the whole window
    parts = max(3, (b - a) // 60)
    step = (b - a) / parts
    rate = statistics.median(rate_in(a + k * step, a + (k + 1) * step) for k in range(parts))
    r.sort()
    p95 = r[int(0.95 * (len(r) - 1))] if r else 0.0
    return rate, p95, len(r)
base = window_stats(start - window, start)
load = window_stats(start, start + window)
print(f"consensus: before the joins {base[0]:.2f} blocks/s (median minute), round p95 {base[1]:.2f} s ({base[2]} rounds); "
      f"while serving {load[0]:.2f} blocks/s, round p95 {load[1]:.2f} s ({load[2]} rounds)")
ok = base[2] > 10 and load[2] > 10 and base[0] > 0 and base[1] > 0
if not ok:
    print("FAIL: too few rounds in a window to compare")
    sys.exit(1)
drop, rise = 100 * (1 - load[0] / base[0]), 100 * (load[1] / base[1] - 1)
print(f"consensus: block rate {-drop:+.1f} % ({max_drop:g} % fall allowed), round p95 {rise:+.1f} % ({max_rise:g} % rise allowed)")
if drop > max_drop:
    print(f"FAIL: block rate fell by {drop:.0f} % ({max_drop:g} % allowed)")
    ok = False
if rise > max_rise:
    print(f"FAIL: round time p95 rose by {rise:.0f} % ({max_rise:g} % allowed)")
    ok = False
sys.exit(0 if ok else 1)
PY
fi

if [ "$OFFICIAL_STOP_AT" -gt 0 ]; then
    [ "$off_done" -eq 2 ] || off_fail="${off_fail:+$off_fail; }the official nodes were never stopped"
    [ "$off_caught" -gt 0 ] || off_fail="${off_fail:+$off_fail; }the official nodes never reached the community head of their restart"
    # what the official nodes made of the blocks written without them
    for i in $OFFICIAL_NODES; do
        echo "official stop: n$i logged $(grep -ac "Pool Signatures aren't valid" "$WORK/n$i/node.log" || true) invalid pool signatures," \
            "$(grep -ac 'confirmations are not OK' "$WORK/n$i/node.log" || true) refused confirmations," \
            "$(grep -ac 'NODE> Bootstrap on' "$WORK/n$i/node.log" || true) bootstraps"
    done
    if [ -n "$off_fail" ]; then echo "FAIL: official stop: $off_fail"; exit 1; fi
fi

if [ "$OFFICIAL_PARTITION_AT" -gt 0 ]; then
    reorg_report
    [ "$part_done" -eq 2 ] || part_fail="${part_fail:+$part_fail; }the partition never ended"
    if [ "$part_done" -eq 2 ]; then
        ports=""
        for i in $COMMUNITY_NODES $OFFICIAL_NODES; do
            ports="$ports --port $(api_port "$i")"
            ! fork_held_after_partition "$i" || ports="$ports --held-port $(api_port "$i")"
        done
        (cd "$HERE" && python3 partition.py report --community "$WORK/partition-community.txt" --official "$WORK/partition-official.txt" $ports) \
            || part_fail="${part_fail:+$part_fail; }the nodes did not all keep the blocks of one side (or a node holding the fork did not keep the other one)"
    fi
    for i in $COMMUNITY_NODES $OFFICIAL_NODES; do
        echo "partition: n$i logged $(grep -ac 'NODE> Bootstrap on' "$WORK/n$i/node.log" || true) bootstraps," \
            "$(grep -ac 'COMMUNITY BOOTSTRAP: \(starting\|taking\)' "$WORK/n$i/node.log" || true) community tables started or taken"
    done
    [ "$RESOLVE_FORK_AFTER" != 1 ] || echo "RESOLVE FORK: cut back to the official chain:$([ -n "$part_resolved" ] && printf ' n%s' $part_resolved || echo ' none'); $part_restart_fail start(s) right after a cut stopped with an error and were repeated"
    if [ -n "$part_fail" ]; then echo "FAIL: partition: $part_fail"; exit 1; fi
fi
if [ -n "$rediscovery_fail" ]; then echo "FAIL: rediscovery: $rediscovery_fail"; exit 1; fi

# official nodes: the same block hashes as n1 (every 100th sequence up to the lowest head)
if [ "$BIN_ALT_OFFICIAL" = 1 ]; then
    ports=""
    head=""
    for i in $(seq 1 "$ALL_NODES"); do
        # a node holding the fork after a partition is on the other chain (checked above)
        ! fork_held_after_partition "$i" || continue
        ports="$ports $i:$(api_port "$i")"
        s=$(seq_of "$i"); s=${s:-0}
        if [ -z "$head" ] || [ "$s" -lt "$head" ]; then head=$s; fi
    done
    # pruned nodes, and a node that joined from a snapshot, lack the oldest blocks
    partial=$(for i in $PRUNED_NODES $({ [ "$JOIN_FETCH" = p2p ] || [ "$SNAPSHOT_AT" -gt 0 ]; } && echo "$JOIN_NODE" $EXTRA_JOINERS); do echo "$i"; done | sort -u | paste -sd, -)
    (cd "$HERE" && python3 blockhashes.py --head "$head" --partial "$partial" --step "$([ "$OFFICIAL_STOP_AT" -gt 0 ] || [ "$OFFICIAL_PARTITION_AT" -gt 0 ] && echo 1 || echo 100)" $ports) \
        || { echo "FAIL: official and community nodes hold different blocks"; exit 1; }
fi

# two blocks of one sequence: a node kept its own block while the round went on on the writer's
# (csnode/src/blockchain.cpp updateLastBlock logs it), a fork that nothing reconciles
forks=$(grep -al 'this node keeps its own (fork)' "$WORK"/n*/node.log 2>/dev/null | sed -E 's#.*/(n[0-9]+)/node.log#\1#' \
    | while read -r n; do fork_held_after_partition "${n#n}" || echo "$n"; done | tr '\n' ' ' || true)
if [ -n "$forks" ]; then
    grep -ah 'this node keeps its own (fork)' "$WORK"/n*/node.log | head -5
    echo "FAIL: fork, nodes on another block of the same sequence: $forks"
    exit 1
fi

# chain reorganisations: how deep each node unwound on its own (community nodes log one line per
# finished rollback episode). In a normal run the guard must never stop a reorg and no competing block
# may be refused (a refusal leaves a lagging node waiting for the operator, FORK HELD).
# DEEP_ROLLBACK_EXPECTED=1 is for a scenario that provokes either on purpose.
[ "$reorg_reported" = 1 ] || reorg_report
guarded=$(grep -al 'LONGEST-CHAIN GUARD: a competing chain' "$WORK"/n*/node.log 2>/dev/null | sed -E 's#.*/(n[0-9]+)/node.log#\1#' | tr '\n' ' ' || true)
if [ "${DEEP_ROLLBACK_EXPECTED:-0}" != 1 ]; then
    if [ -n "$guarded" ]; then
        grep -ah 'LONGEST-CHAIN GUARD' "$WORK"/n*/node.log | head -3
        echo "FAIL: the automatic rollback bound stopped a reorg in a normal run on: $guarded"
        exit 1
    fi
    if [ "$refused" -gt 0 ]; then
        grep -ah 'is not authenticated by this node.s confidants' "$WORK"/n*/node.log | head -3
        echo "FAIL: $refused competing block(s) refused in a normal run (set DEEP_ROLLBACK_EXPECTED=1 for a scenario that provokes it)"
        exit 1
    fi
fi

# COMMUNITY_BOOTSTRAP=default: every node of this build armed the fallback from its list file, with the
# default wait, at each start
if [ "$COMMUNITY_BOOTSTRAP" = default ]; then
    for i in $(seq 1 "$NODES"); do
        alt_node "$i" && continue
        armed=$(grep -ac "COMMUNITY BOOTSTRAP: fallback armed, [0-9]* keys from [^ ]*community_bootstrap.txt.*, wait $COMMUNITY_STALL_DEFAULT min" "$WORK/n$i/node.log" || true)
        [ "$armed" -gt 0 ] || { grep -a 'COMMUNITY BOOTSTRAP: fallback' "$WORK/n$i/node.log" | head -2 || true; echo "FAIL: n$i did not log the fallback armed from community_bootstrap.txt"; exit 1; }
    done
    echo "community bootstrap: $(grep -a 'COMMUNITY BOOTSTRAP: fallback armed' "$WORK"/n*/node.log | head -1 | sed -E 's/.*(COMMUNITY BOOTSTRAP: fallback armed, [0-9]+ keys)[^,]*(, wait [0-9]+ min).*/\1\2/') on every node of this build"
fi
# the community bootstrap fallback in a network that never lost its official nodes: never used once
# the network has blocks. A network whose regular start never succeeded (no node stored block 1, e.g.
# 49 mixed nodes where the late official confidants are neighbours of almost no one) may be started
# by it: a node may act only before it stored any block
if { [ "$COMMUNITY_BOOTSTRAP" = config ] || [ "$COMMUNITY_BOOTSTRAP" = default ]; } && [ "$OFFICIAL_STOP_AT" -eq 0 ] && [ "$OFFICIAL_PARTITION_AT" -eq 0 ]; then
    used=$(grep -alE 'COMMUNITY BOOTSTRAP: (starting|taking)' "$WORK"/n*/node.log 2>/dev/null | sed -E 's#.*/(n[0-9]+)/node.log#\1#' | tr '\n' ' ' || true)
    if [ -z "$used" ]; then
        echo "community bootstrap: never used ($(grep -ah 'NODE> Bootstrap on' "$WORK"/n*/node.log | wc -l) regular bootstrap lines on all nodes)"
    else
        # per node that acted: was a block stored before its first start or take of a community table?
        late=""
        for n in $used; do
            before=$(awk '/COMMUNITY BOOTSTRAP: (starting|taking)/ { exit } /Last written sequence = [1-9]/ { print "yes"; exit }' "$WORK/$n/node.log" || true)
            [ -z "$before" ] || late="$late$n "
        done
        grep -aEh 'COMMUNITY BOOTSTRAP: (starting|taking)' "$WORK"/n*/node.log | head -3 || true
        [ -z "$late" ] || { echo "FAIL: the community bootstrap acted on ${late}after the network had blocks, with no official node stopped"; exit 1; }
        echo "community bootstrap: started a network whose regular start never succeeded, on $used(no block stored before)"
    fi
fi
if [ "$OFFICIAL_PARTITION_AT" -gt 0 ]; then
    held_end=$(part_held_nodes)
    if [ -n "${held_end// /}" ]; then
        echo "PARTITION RESULT: one chain on every node that does not hold the fork (all blocks compared); $(printf 'n%s ' $held_end)hold the fork on the other side, COMMUNITY_BOOTSTRAP=$COMMUNITY_BOOTSTRAP"
    else
        echo "PARTITION RESULT: one chain: every node holds the same blocks (all compared), COMMUNITY_BOOTSTRAP=$COMMUNITY_BOOTSTRAP"
    fi
fi
[ "$OFFICIAL_STOP_AT" -eq 0 ] || echo "OFFICIAL STOP RESULT: one chain: every node holds the same blocks (all compared), COMMUNITY_BOOTSTRAP=$COMMUNITY_BOOTSTRAP"

# a network still restarting at the end is stuck, even if it reached the target before (a bootstrap
# round, R-x.1 and up, that never gives way to R-(x+1).0): the last three round headers of n1
# (n1, or the first node that does not hold the fork after a partition)
ref=1
while fork_held_after_partition "$ref" && [ "$ref" -lt "$NODES" ]; do ref=$((ref + 1)); done
stuck=$(grep -a ' R-[0-9'"'"']*\.[0-9]* ' "$WORK/n$ref/node.log" | tail -3 | grep -vc '\.0 ' || true)
[ "$stuck" -lt 3 ] || { echo "FAIL: the network ended stuck in a bootstrap round ($(grep -a ' R-[0-9'"'"']*\.[0-9]* ' "$WORK/n$ref/node.log" | tail -1 | sed -E 's/.*(R-[^ ]*).*/\1/'))"; exit 1; }

# who signs the blocks, per node and, with mixed binaries, per binary (node 1's API, needs FUND=1)
if [ "$FUND" = "1" ]; then
    (cd "$HERE" && python3 signers.py "$WORK" "$NODES" "$(( $(seq_of 1) - 1 ))" $([ -n "$BIN_ALT" ] && echo --alt-even)) || true
fi

# who took part in consensus: trusted per round (from n1's round headers) and how many nodes were
# trusted at least once (a node logs TRUSTED [index] in the rounds it is trusted in)
per_round=$(grep -ah 'Trusted count:' "$WORK/n1/node.log" | sed -E 's/.*Trusted count: ([0-9]+).*/\1/' | sort -n | uniq -c \
    | awk '{printf "%s%s trusted in %s rounds", sep, $2, $1; sep=", "}' || true)
ever=0
for i in $(seq 1 "$ALL_NODES"); do
    grep -aq 'TRUSTED \[' "$WORK/n$i/node.log" && ever=$((ever + 1))
done
echo "consensus: $per_round; $ever of $ALL_NODES nodes were trusted at least once (initial confidants: $TRUSTED_NODES)"
if [ "$LOW_STAKE_NODES" -gt 0 ]; then
    # once stake counts (StartingDPOS, moved by DPOS_AT; 100 rounds of margin for the order to land),
    # a node below the minimum stake must never be trusted
    from=$((DPOS_AT + 100))
    low_trusted=0
    for i in $(seq $((NODES - LOW_STAKE_NODES + 1)) "$NODES"); do
        # rounds print with digit groups (R-1'234.0)
        n=$(grep -a 'TRUSTED \[' "$WORK/n$i/node.log" | sed -E "s/.*R-([0-9']+)\..*/\1/" | tr -d "'" | awk -v f="$from" '$1 > f' | wc -l || true)
        [ "$n" -eq 0 ] || { echo "n$i (low stake) was trusted in $n rounds after round $from"; low_trusted=$((low_trusted + 1)); }
    done
    [ "$low_trusted" -eq 0 ] || { echo "FAIL: nodes below the minimum stake were elected trusted"; exit 1; }
    echo "stake: none of the $LOW_STAKE_NODES nodes below the minimum stake was trusted after round $from"
fi
if [ -n "$SNAPSHOT_SERVE_NODES" ]; then
    # every serving node built the snapshot of a checkpoint and serves it (the build follows the
    # checkpoint at 1'000 on a thread of low priority: a minute at most)
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do
        for _ in $(seq 1 60); do grep -aq 'SNAPSHOT: serving block' "$WORK/n$i/node.log" && break; sleep 1; done
        built=$({ grep -a 'SNAPSHOT: built block' "$WORK/n$i/node.log" || true; } | tail -1 | sed -E 's/.*(built block [0-9]+[^,]*, [^,]*, [^,]*).*/\1/')
        serving=$({ grep -a 'SNAPSHOT: serving block' "$WORK/n$i/node.log" || true; } | tail -1 | sed -E 's/.*SNAPSHOT: //')
        [ -n "$built" ] && [ -n "$serving" ] || { echo "FAIL: n$i did not build and serve a snapshot"; { grep -a 'SNAPSHOT' "$WORK/n$i/node.log" || true; } | tail -5; exit 1; }
        echo "snapshot: n$i $built; $serving"
    done
    # known_peers.json is written at a clean stop: stop one node of this build that does not serve
    observer=0
    # the joining node too: with every odd node serving and official even nodes it is the only one left
    for i in $(seq 1 "$ALL_NODES"); do
        [[ ",$SNAPSHOT_SERVE_NODES," == *",$i,"* ]] && continue
        [ -n "$BIN_ALT" ] && [ $((i % 2)) -eq 0 ] && continue
        observer=$i; break
    done
    [ "$observer" -gt 0 ] || { echo "FAIL: no node left to read the capabilities from"; exit 1; }
    kill -TERM "${PIDS[$observer]}" 2>/dev/null || true
    for _ in $(seq 1 60); do kill -0 "${PIDS[$observer]}" 2>/dev/null || break; sleep 1; done
    kill -0 "${PIDS[$observer]}" 2>/dev/null && { echo "FAIL: n$observer did not stop in 60 s"; exit 1; }
    wait "${PIDS[$observer]}" 2>/dev/null || true
    [ -f "$WORK/n$observer/known_peers.json" ] || { echo "FAIL: n$observer wrote no known_peers.json"; exit 1; }
    serving=""
    late=""
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do
        # a late serving node announced the capability only at its restart: peers refresh the value from
        # its own datagrams (p2p fork, plan P9), so it must be seen too (listed apart in the output)
        if [[ ",$SNAPSHOT_LATE_SERVE_NODES," == *",$i,"* ]]; then late="$late,${KEYS[$((i - 1))]}"; else serving="$serving ${KEYS[$((i - 1))]}"; fi
    done
    python3 - "$WORK/n$observer/known_peers.json" "$late" $serving <<'PY' || { echo "FAIL: snapshot capability not announced as expected"; exit 1; }
import json, sys
peers = {p["id"]: p for p in json.load(open(sys.argv[1]))}
late = set(k for k in sys.argv[2].split(",") if k)
serving = set(sys.argv[3:])
bad = [k for k in serving if peers.get(k, {}).get("capabilities") != 1]
late_bad = [k for k in late if peers.get(k, {}).get("capabilities") != 1]
extra = [k for k, p in peers.items() if k not in serving and k not in late and p["capabilities"] != 0]
community = sum(1 for p in peers.values() if p["minor"] > 0)
print(f"capabilities: {len(peers)} known peers, {len(serving) - len(bad)} of {len(serving)} serving nodes announce snapshots, "
      f"{len(late) - len(late_bad)} of {len(late)} late serving nodes do since their restart, "
      f"{len(extra)} others do, {community} announce a community version")
sys.exit(1 if bad or late_bad or extra else 0)
PY
    PIDS[$observer]=""
fi
if [ "$JOIN_SURVEY" = 1 ]; then
    [ "$JOIN_FETCH" = p2p ] || { echo "JOIN_SURVEY needs JOIN_FETCH=p2p"; exit 1; }
    sdir="$WORK/n$JOIN_NODE"
    fail_survey() { echo "FAIL: survey from n$JOIN_NODE: $1"; tail -n 20 "$sdir/survey.txt" "$sdir/survey.err" 2>/dev/null || true; exit 1; }
    # the folder's node must be stopped: it holds db/.lock and the p2p port
    kill -TERM "${PIDS[$JOIN_NODE]}" 2>/dev/null || true
    for _ in $(seq 1 120); do kill -0 "${PIDS[$JOIN_NODE]}" 2>/dev/null || break; sleep 1; done
    kill -0 "${PIDS[$JOIN_NODE]}" 2>/dev/null && fail_survey "the node did not stop"
    wait "${PIDS[$JOIN_NODE]}" 2>/dev/null || true
    rm -f "$sdir/known_peers.json"
    (cd "$sdir" && timeout 240 "$BIN" --db-path db --config-file config.ini --survey-snapshots 60 </dev/null > survey.txt 2> survey.err) \
        || fail_survey "the survey run failed or took more than 240 s"
    grep -aq '^SURVEY end groups=' "$sdir/survey.txt" || fail_survey "no summary line"
    ngroups=$(sed -nE 's/^SURVEY end groups=([0-9]+) .*/\1/p' "$sdir/survey.txt")
    [ "${ngroups:-0}" -ge 1 ] || fail_survey "no snapshot declared"
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do
        grep -aq "^SURVEY group .*sources=.*${KEYS[$((i - 1))]}@" "$sdir/survey.txt" || fail_survey "n$i, which serves, is in no group"
    done
    # the file is a node's own: the log, the pidfile and the chain are untouched; known_peers.json is fresh
    [ -s "$sdir/known_peers.json" ] || fail_survey "known_peers.json was not written at the stop"
    python3 "$HERE/../known-hosts/snapshot_sources.py" "$sdir/survey.txt" "$sdir/known_peers.json" "$sdir/survey-out" || fail_survey "snapshot_sources.py failed"
    for i in ${SNAPSHOT_SERVE_NODES//,/ }; do
        grep -q " ${KEYS[$((i - 1))]}\$" "$sdir/survey-out/snapshot_sources.txt" || fail_survey "snapshot_sources.txt does not list n$i"
    done
    ! grep -aq 'SNAPSHOT: importing\|SNAPSHOT: fetched block' "$sdir/survey.err" "$sdir/survey.txt" || fail_survey "the survey fetched or imported a snapshot"
    echo "survey: $(grep -a '^SURVEY end' "$sdir/survey.txt"); $(grep -vc '^#' "$sdir/survey-out/snapshot_sources.txt") source(s) listed"
    PIDS[$JOIN_NODE]=""
fi
echo "PASS: $ALL_NODES nodes reached sequence $TARGET_SEQ with matching state digests"
