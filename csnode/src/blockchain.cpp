#include <base58.h>
#include <chrono>
#include <cstdlib>
#include <algorithm>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <csdb/currency.hpp>
#include <lib/system/hash.hpp>
#include <lib/system/logger.hpp>
#include <lib/system/utils.hpp>
#include <limits>

#include <csnode/blockchain.hpp>
#include <csnode/blockhashes.hpp>
#include <csnode/blockverifier.hpp>
#include <csnode/blocktakeover.hpp>
#include <csnode/conveyer.hpp>
#include <csnode/datastream.hpp>
#include <csnode/fee.hpp>
#include <csnode/nodeutils.hpp>
#include <csnode/node.hpp>
#include <csnode/transactionsindex.hpp>
#include <csnode/transactionsiterator.hpp>
#include <csnode/configholder.hpp>
#include <solver/smartcontracts.hpp>

#include <boost/filesystem.hpp>


using namespace cs;
namespace fs = boost::filesystem;

namespace {
const char* cachesPath = "./caches";
const char* kLogPrefix = "BLOCKCHAIN: ";
} // namespace

BlockChain::BlockChain(csdb::Address genesisAddress, csdb::Address startAddress, bool recreateIndex)
: good_(false)
, dbLock_()
, genesisAddress_(genesisAddress)
, startAddress_(startAddress)
, walletIds_(new WalletsIds)
, walletsCacheStorage_(new WalletsCache(*walletIds_))
, cacheMutex_() {
    createCachesPath();
    walletsCacheUpdater_ = walletsCacheStorage_->createUpdater();
    blockHashes_ = std::make_unique<cs::BlockHashes>(cachesPath);
    cachedBlocks_ = std::make_unique<cs::PoolCache>(cachesPath);
    trxIndex_ = std::make_unique<cs::TransactionsIndex>(*this, cachesPath, recreateIndex);
}

BlockChain::~BlockChain() {}

void BlockChain::releaseHashDbs() {
    if (blockHashes_) {
        blockHashes_->close();
        blockHashes_.reset();
    }
    std::error_code ec;
    std::filesystem::remove_all(std::filesystem::path(cachesPath) / "hashdb", ec);
    std::filesystem::remove_all(std::filesystem::path(cachesPath) / "seqdb", ec);
}

void BlockChain::reopenHashDbs() {
    if (!blockHashes_) {
        blockHashes_ = std::make_unique<cs::BlockHashes>(cachesPath);
    }
}

void BlockChain::subscribeToSignals() {
    // the order of two following calls matters
    cs::Connector::connect(&storage_.readBlockEvent(), trxIndex_.get(), &TransactionsIndex::onReadFromDb);
    cs::Connector::connect(&storage_.readBlockEvent(), this, &BlockChain::onReadFromDB);
    cs::Connector::connect(&storage_.readingStartedEvent(), trxIndex_.get(), &TransactionsIndex::onStartReadFromDb);
    cs::Connector::connect(&storage_.readingStartedEvent(), this, &BlockChain::onStartReadFromDB);

    cs::Connector::connect(&storage_.readingStoppedEvent(), trxIndex_.get(), &TransactionsIndex::onDbReadFinished);
}

bool BlockChain::bindSerializationManToCaches(
    cs::CachesSerializationManager* serializationManPtr,
    std::set<cs::PublicKey>& initialConfidants
) {
    if (!serializationManPtr) {
        cserror() << "NO SERIALIZATION MANAGER PROVIDED!";
        return false;
    }

    serializationManPtr_ = serializationManPtr;

    serializationManPtr_->bind(*this, initialConfidants);
    serializationManPtr_->bind(*walletsCacheStorage_);
    serializationManPtr_->bind(*walletIds_);

    return true;
}

bool BlockChain::tryQuickStart(
    cs::CachesSerializationManager* serializationManPtr,
    std::set<cs::PublicKey>& initialConfidants
) {
    cslog() << "Try QUICK START...";
    if (!bindSerializationManToCaches(serializationManPtr, initialConfidants)) {
        return false;
    }

    std::set<cs::PublicKey> reserveConf;
    for (auto it : initialConfidants) {
        reserveConf.insert(it);
    }
    // trust the caches only if their head is still the block this node has at that sequence
    cs::Sequence loadedHead = 0;
    bool ok = serializationManPtr_->load([this, &loadedHead](const cs::CheckpointHead& head) {
        if (!cs::isCheckpointOnChain(head, [this](cs::Sequence seq) { return blockHashes_->find(seq).to_binary(); })) {
            cswarning() << "QUICK START: checkpoint head #" << head.sequence << " is not on this chain, skip it";
            return false;
        }
        // the caches must hold the state the checkpoint was saved with (no file: saved by an earlier build)
        if (const auto saved = serializationManPtr_->getLoadedDigest(); saved.has_value()) {
            const auto loaded = checkpointDigest();
            if (loaded != *saved) {
                // no "STATE DIGEST #" here: scripts take the digest of a block from lines with that prefix
                cserror() << "QUICK START: checkpoint #" << head.sequence << " declares state "
                          << cs::Utils::byteStreamToHex(saved->digest.data(), saved->digest.size()) << " (" << saved->wallets << " wallets)"
                          << ", its caches hold " << cs::Utils::byteStreamToHex(loaded.digest.data(), loaded.digest.size())
                          << " (" << loaded.wallets << " wallets)"
                          << (loaded.settings != saved->settings ? " and other consensus settings" : "") << ", skip it";
                return false;
            }
        }
        loadedHead = head.sequence;
        return true;
    });

    if (ok) {
        cslog() << "Caches for QUICK START loaded successfully!";
        if (loadedHead != 0) {
            const auto loaded = checkpointDigest();
            cslog() << cs::stateDigestLine(loadedHead, loaded.digest, loaded.wallets) << " checkpoint loaded";
        }
        // The caches hold the head block. A live checkpoint of an earlier build was saved before
        // recordBlock advanced lastSequence_ to that block, so it reads one less: reading the database
        // from there would apply the head block a second time and change the balances.
        if (loadedHead != 0 && loadedHead == lastSequence_ + 1) {
            cswarning() << "QUICK START: checkpoint #" << loadedHead << " recorded last sequence " << lastSequence_.load()
                        << ", but its caches already hold block " << loadedHead << ": continue after it";
            lastSequence_ = loadedHead;
        }
    } else {
        cswarning() << "Could not load caches for QUICK START, continue with slow start :(";
        for (auto it : reserveConf) {
            initialConfidants.insert(it);
        }
    }

    return ok;
}

bool BlockChain::init(
    const std::string& path,
    cs::CachesSerializationManager* serializationManPtr,
    std::set<cs::PublicKey>& initialConfidants,
    cs::Sequence newBlockchainTop
  ) {
    cs::Connector::connect(&this->removeBlockEvent, trxIndex_.get(), &TransactionsIndex::onRemoveBlock);

    lastSequence_ = 0;
    bool successfulQuickStart = false;

    if (newBlockchainTop == cs::kWrongSequence) {
        // the index alone does not need a slow start: quick-start from the checkpoint, then rebuild the
        // index from the stored blocks (a pruned node could not slow-start at all, its old blocks are
        // gone). A slow start stays the way when there is no usable checkpoint.
        if (trxIndex_->recreate() || !trxIndex_->isReady() || trxIndex_->looksEmpty()) {
            successfulQuickStart = tryQuickStart(serializationManPtr, initialConfidants);
            if (successfulQuickStart) {
                cswarning() << "trxIndex needs rebuild — QUICK START, then rebuild it from the stored blocks";
                trxIndex_->deferRebuild();
            }
            else {
                cswarning() << "trxIndex needs rebuild — no usable checkpoint, slow-start will populate it";
                if (!trxIndex_->recreate()) {
                    trxIndex_->forceRebuild();
                }
            }
        }
        else {
            successfulQuickStart = tryQuickStart(serializationManPtr, initialConfidants);
            if (!successfulQuickStart && trxIndex_->recreate()) {
                cslog() << "Cannot use QUICK START, trxIndex has to be recreated";
            }
        }
    }

    cs::Sequence firstBlockToReadInDatabase = 0;
    if (successfulQuickStart) {
        if (lastSequence_ != 0) {
            firstBlockToReadInDatabase = lastSequence_ + 1;
            if (!trxIndex_->rebuildDeferred()) {
                trxIndex_->pinFloor(lastSequence_.load());
            }
            emit successfullQuickStartEvent(csdb::Amount(blockRewardIntegral_, blockRewardFraction_), csdb::Amount(miningCoefficientIntegral_, miningCoefficientFraction_), miningOn_, stakingOn_, TimeMinStage1_);
        }

        csinfo() << "QUICK START! lastSequence_   is " << lastSequence_.load();
        csinfo() << "QUICK START! first block to read in database is " << firstBlockToReadInDatabase;
    }
    else {
        cslog() << "SLOW START...";
    }

    cslog() << kLogPrefix << "Trying to open DB...";

    size_t totalLoaded = 0;
    bool checkTrxIndexRecreate = true;

    csdb::Storage::OpenCallback progress = [&](const csdb::Storage::OpenProgress& progress) {
        if (stop_) {
            cslog() << kLogPrefix << "shutdown requested, aborting slow start at "
                    << WithDelimiters(progress.poolsProcessed);
            return true;
        }
        if (checkTrxIndexRecreate) {
          checkTrxIndexRecreate = false;
          if (trxIndex_->recreate() && successfulQuickStart && !trxIndex_->rebuildDeferred()) {
              cslog() << "Blockchain: TrxIndex must be recreated, cancel QUICK START... Restart NODE, please";
              trxIndex_->invalidate();
              return true;
          }
        }

        totalLoaded = progress.poolsProcessed;
        if (totalLoaded % 1000 == 0) {
            std::cout << '\r' << WithDelimiters(progress.poolsProcessed) << std::flush;
        }
        return false;
    };

    const auto& storageCfg = cs::ConfigHolder::instance().config()->getStorageSettings();
    // LMDB reuses the space of pruned blocks; BerkeleyDB's Recno never does ([storage] db_backend)
    cslog() << kLogPrefix << "block database: " << storageCfg.dbBackend
            << (storageCfg.dbBackend == "lmdb" ? " in " + path + "/lmdb" : std::string{});
    // --resolve-fork: the storage cuts the chain only if the block at the fork point is the recorded one
    if (newBlockchainTop != cs::kWrongSequence && resolveForkSeq_ == newBlockchainTop) {
        storage_.set_truncate_check(resolveForkHash_);
    }
    truncationRefused_ = false;
    truncationNoCheckpoint_ = false;
    if (newBlockchainTop != cs::kWrongSequence && serializationManPtr != nullptr) {
        // a storage that does not start at block 0 can start after the cut only from a checkpoint
        storage_.set_truncate_needs_checkpoint(serializationManPtr->hasCheckpointAtOrBelow(newBlockchainTop));
    }
    if (!storage_.open(path, progress, newBlockchainTop, firstBlockToReadInDatabase,
                       storageCfg.asyncWriteQueueSize, storageCfg.writeBatchSize,
                       static_cast<uint64_t>(storageCfg.rocksdbBlockCacheMb) << 20,
                       static_cast<uint64_t>(storageCfg.rocksdbMemtableMb) << 20,
                       storageCfg.dbBackend)) {
        cserror() << kLogPrefix << "Couldn't open database at " << path;
        truncationRefused_ = storage_.last_error() == csdb::Storage::TruncateMismatch;
        truncationNoCheckpoint_ = storage_.last_error() == csdb::Storage::TruncateNoCheckpoint;
        if (truncationRefused_ || truncationNoCheckpoint_) {
            cserror() << kLogPrefix << storage_.last_error_message();
        }
        checkpointAheadOfBlocks_ = successfulQuickStart && storage_.last_error() == csdb::Storage::StartAfterLastBlock;
        if (checkpointAheadOfBlocks_) {
            cserror() << kLogPrefix << "the QUICK START checkpoint continues after the last block on disk ("
                      << storage_.last_error_message() << ")";
        }
        return false;
    }
    if (const auto first = storage_.first_sequence(); first != std::numeric_limits<cs::Sequence>::max()) {
        firstStoredSeq_ = first;
        if (first > 0) {
            cslog() << kLogPrefix << "pruned storage: oldest block stored is " << WithDelimiters(first);
        }
    }

    if (newBlockchainTop != cs::kWrongSequence) {
        if (trxIndex_) trxIndex_->trimToFloor(newBlockchainTop);
        dropStateAboveTop(newBlockchainTop, serializationManPtr);
        // the operator truncated: the rollback episode and FORK HELD end here
        const std::string dir = cs::forkguard::stateDirFor(path);
        cs::forkguard::clearForkRecord(dir);
        cs::forkguard::clearEpisode(dir);
        cs::forkguard::clearApprovedBranch(dir);
        if (resolveForkSeq_ == newBlockchainTop && !resolveCompetingHash_.empty()) {
            // --resolve-fork with an exact fork point: the recorded competing block right after it is
            // the one approved branch. Normally the node simply syncs it forward from the fork point;
            // the approval only lets that very branch replace a block stored above the fork point
            // again before it arrives. Nothing else is relaxed.
            // It is also preferred once: until the node is past it, no other block is stored at that
            // height (neighbours still on the abandoned branch would sync it back on top of the cut).
            cs::forkguard::ApprovedBranch branch;
            branch.forkPoint = newBlockchainTop;
            branch.seq = newBlockchainTop + 1;
            branch.hash = resolveCompetingHash_;
            // the abandoned block as the chain held it right above the cut (its confidants vouch for its
            // children); the record's hash only when the chain had nothing there
            const auto& nextBinary = storage_.truncated_next();
            if (!nextBinary.empty()) {
                const csdb::Pool next = csdb::Pool::from_binary(cs::Bytes(nextBinary));
                if (next.is_valid() && next.sequence() == newBlockchainTop + 1) {
                    branch.abandonedHash = next.hash().to_string();
                    branch.abandonedConfidants = next.confidants();
                }
            }
            if (branch.abandonedHash.empty()) {
                branch.abandonedHash = resolveAbandonedHash_;
            }
            if (branch.abandonedHash == resolveCompetingHash_) {
                branch.abandonedHash.clear();
                branch.abandonedConfidants.clear();
            }
            branch.peerKey = resolvePeerKey_;
            branch.untilUnix = static_cast<int64_t>(std::time(nullptr)) + cs::forkguard::kPreferenceSeconds;
            cs::forkguard::saveApprovedBranch(dir, branch);
        }
        return true;
    }

    cslog() << "\rDB is opened, loaded " << WithDelimiters(totalLoaded) << " blocks";

    if (storage_.last_hash().is_empty()) {
        csdebug() << "Last hash is empty...";
        if (storage_.size()) {
            cserror() << "failed!!! Delete the Database!!! It will be restored from nothing...";
            return false;
        }
        if (successfulQuickStart) {
            serializationManPtr_->clear();
        }
        // a new database: the rollback-bound files of a previous one (removed db/) do not apply
        cs::forkguard::clearAll(cs::forkguard::stateDirFor(path));
        writeGenesisBlock();
    }
    else {
        if (!postInitFromDB(successfulQuickStart)) {
            return false;
        }
    }

    // backward sync writes the index and the block hashes of a block before the block itself: a
    // stop in between leaves the bottom edge to repair, before the checks below would take it for
    // damage. Only on a node whose index has a backfill floor; the others have nothing to repair
    if (!stop_ && !storage_.last_hash().is_empty() && trxIndex_->backfillFloor() != cs::kWrongSequence) {
        const auto load = [this](cs::Sequence seq) { return storage_.pool_load(seq); };
        if (!trxIndex_->rebuildDeferred()) {
            trxIndex_->repairBackfillFloor(firstStoredSeq_.load(), load);
        }
        blockHashes_->repairBottom(firstStoredSeq_.load(), lastSequence_.load(), load);
    }

    if (trxIndex_->rebuildDeferred()) {
        const bool rebuilt = trxIndex_->rebuildFrom(firstStoredSeq_.load(), lastSequence_.load(),
            [this](cs::Sequence seq) { return storage_.pool_load(seq); },
            [this] { return stop_.load(); });
        if (!rebuilt) {
            cslog() << kLogPrefix << "shutdown requested, the transaction index is rebuilt at the next start";
        }
    }

    // the block hashes databases are caches of the stored blocks: rebuild them when a failure asked
    // for it, or when they no longer match the stored range
    if (!stop_ && !storage_.last_hash().is_empty()) {
        const cs::Sequence first = firstStoredSeq_.load();
        const cs::Sequence last = lastSequence_.load();
        const bool requested = blockHashes_->rebuildRequested();
        if (requested || !blockHashes_->consistentWith(first, last, [this](cs::Sequence seq) { return storage_.pool_load(seq).hash(); })) {
            cswarning() << kLogPrefix << "block hashes databases " << (requested ? "failed before" : "do not match the stored blocks")
                        << ": rebuilding them";
            blockHashes_->rebuild(first, last,
                [this](cs::Sequence seq) { return storage_.pool_load(seq); },
                [this] { return stop_.load(); });
        }
    }

    if (!successfulQuickStart && !stop_ && serializationManPtr_) {
        serializationManPtr_->setCompletedFromGenesis();
    }

    // the longest-chain guard's files next to the database: a rollback episode (and FORK HELD) that
    // was running when the node stopped goes on with the same reference
    setGuardStateDir(cs::forkguard::stateDirFor(path));

    good_ = true;
    blocksToBeRemoved_ = totalLoaded - 1; // any amount to remave after start
    return true;
}

// The chain was cut at `top` at start-up (--set-bc-top, --resolve-fork): the storage no longer has
// the blocks above it, so neither may what describes them. The block hashes databases forget them
// (else a checkpoint above the top would still look "on this chain"), and every quick-start
// checkpoint above the top goes (the shutdown checkpoint qs/0 was saved at the old head: the next
// start would load it and then stop, its blocks being gone). The next start quick-starts from the
// highest checkpoint at or below the top, or slow-starts.
void BlockChain::dropStateAboveTop(cs::Sequence top, cs::CachesSerializationManager* serializationManPtr) {
    size_t hashes = 0;
    if (blockHashes_) {
        hashes = blockHashes_->removeAbove(top, storage_.truncated_last());
        blockHashes_->flush();
    }
    size_t checkpoints = 0;
    if (serializationManPtr != nullptr) {
        checkpoints = serializationManPtr->dropAbove(top);
    }
    cslog() << kLogPrefix << "chain cut at #" << WithDelimiters(top) << ": " << hashes << " block hash(es) and "
            << checkpoints << " quick-start checkpoint(s) above it removed";
}

bool BlockChain::isGood() const {
    return good_;
}

void BlockChain::flushIndexes() {
    if (trxIndex_) {
        trxIndex_->flush();
    }
}

bool BlockChain::isTrxIndexReady() const {
    return !trxIndex_ || trxIndex_->isReady();
}

cs::Sequence BlockChain::getFirstStoredSequence() const {
    return firstStoredSeq_;
}

void BlockChain::schedulePruning(cs::Sequence checkpointSeq) {
    const auto& sto = cs::ConfigHolder::instance().config()->getStorageSettings();
    if (sto.pruneKeepBlocks == 0 || checkpointSeq < sto.checkpointEvery + sto.pruneKeepBlocks) {
        return;
    }
    // the previous periodic checkpoint and the blocks just before it stay, should this one be unusable
    const cs::Sequence target = checkpointSeq - sto.checkpointEvery - sto.pruneKeepBlocks;
    if (target > pruneUpTo_) {
        pruneUpTo_ = target;
        cslog() << kLogPrefix << "pruned storage: blocks before " << WithDelimiters(target) << " will be removed";
    }
}

void BlockChain::pruneStep() {
    constexpr cs::Sequence kBlocksPerStep = 64;
    cs::Sequence from = firstStoredSeq_;
    if (from >= pruneUpTo_) {
        return;
    }
    const cs::Sequence end = std::min(pruneUpTo_, from + kBlocksPerStep);
    {
        // the storage's pool cache is not thread safe: every storage call holds dbLock_, as the API
        // threads do when they load blocks. The compaction below needs no lock: only the engine is touched
        std::lock_guard lock(dbLock_);
        std::vector<csdb::PoolHash> hashes;
        hashes.reserve(end - from);
        for (cs::Sequence seq = from; seq < end; ++seq) {
            // the block itself tells which transaction index entries it owns
            const csdb::Pool pool = storage_.pool_load(seq);
            csdb::PoolHash hash = pool.is_valid() ? pool.hash() : blockHashes_->find(seq);
            if (pool.is_valid() && trxIndex_) {
                trxIndex_->onPruneBlock(pool);
            }
            if (hash.is_empty()) {
                csdebug() << kLogPrefix << "pruned storage: block " << seq << " not found";
            }
            else {
                hashes.push_back(hash);
            }
        }
        // the whole step in one storage transaction where the engine allows it (LMDB)
        if (!hashes.empty() && !storage_.pool_prune_batch(hashes)) {
            // the blocks are there but could not be removed now (e.g. the storage is short of buffer
            // cache during a fast sync): keep them and retry this step with the next block
            cswarning() << kLogPrefix << "pruned storage: blocks " << from << ".." << end - 1 << " not removed yet, will retry";
            return;
        }
        for (; from < end; ++from) {
            // getHashBySequence() then answers an empty hash, as for any block not stored
            blockHashes_->remove(from);
        }
        firstStoredSeq_ = from;
    }
    if (from == pruneUpTo_) {
        const bool compacted = storage_.compact();
        cslog() << kLogPrefix << "pruned storage: blocks before " << WithDelimiters(from) << " removed"
                << (compacted ? ", storage compacted" : ", storage compaction failed");
    }
}

BlockChain::BackfillAnchor BlockChain::getBackfillAnchor() const {
    std::lock_guard lock(dbLock_);
    return backfillAnchorLocked();
}

BlockChain::BackfillAnchor BlockChain::backfillAnchorLocked() const {
    const cs::Sequence first = firstStoredSeq_;
    if (first == 0 || !storage_.isOpen()) {
        return BackfillAnchor{};
    }
    if (backfillAnchor_.first == first && !backfillAnchor_.prevHash.is_empty()) {
        return backfillAnchor_;
    }
    BackfillAnchor anchor;
    anchor.first = first;
    const csdb::Pool pool = storage_.pool_load(first);
    if (pool.is_valid()) {
        anchor.prevHash = pool.previous_hash();
        backfillAnchor_ = anchor;
    }
    return anchor;
}

bool BlockChain::storeBackfilledBlock(const csdb::Pool& pool) {
    const cs::Sequence seq = pool.sequence();
    {
        // the caller verified the block against the one above it: checked once more, it costs a
        // comparison and keeps a mistake of the caller out of the storage
        std::lock_guard lock(dbLock_);
        const BackfillAnchor anchor = backfillAnchorLocked();
        if (!pool.is_valid() || anchor.prevHash.is_empty() || seq + 1 != anchor.first || pool.hash() != anchor.prevHash) {
            cserror() << "BACKFILL: block " << seq << " is not the block below the first stored block "
                      << anchor.first << ", not stored";
            return false;
        }
    }

    // the index first and outside dbLock_: it reads the wallet cache, whose lock is never taken
    // while dbLock_ is held. Only the processor thread writes the index, as for the live blocks
    const bool firstFloor = trxIndex_->backfillFloor() == cs::kWrongSequence;
    bool crashUnindexed = false;
#ifdef CREDITS_TESTNET
    // test-network builds only: ./testnet-backfill-crash-unindexed stores this block without its
    // index entries and stops the node at once, as a crash between the two writes would leave it
    // (ci/testnet/run.sh BACKFILL_CRASH): the next start must index it again
    if (std::ifstream marker("testnet-backfill-crash-unindexed"); marker) {
        marker.close();
        std::remove("testnet-backfill-crash-unindexed");
        crashUnindexed = true;
    }
#endif
    if (!crashUnindexed) {
        trxIndex_->indexBackfilledBlock(pool);
    }
    if (firstFloor) {
        // the start-up repairs run only where the index holds a backfill floor: the first one goes
        // to disk before any block is stored, or a power cut before the first flushBackfill could
        // keep the blocks and lose the floor, and leave them unindexed
        trxIndex_->flush();
    }

    std::lock_guard lock(dbLock_);
    if (firstStoredSeq_ != seq + 1) {
        cswarning() << "BACKFILL: the first stored block moved to " << firstStoredSeq_.load() << ", block " << seq << " not stored";
        return false;
    }
    blockHashes_->update(pool);
    mergeNonEmptyBlock(pool);
    bool stored = false;
    try {
        stored = storage_.pool_save_backfill(pool);
    }
    catch (const std::exception& e) {
        // as saveDeferredBlock: an engine that needs recovery until a restart stops the node
        cserror() << "BACKFILL: block " << seq << " cannot be stored, the database must be recovered: " << e.what()
                  << "; stopping the node";
        Node::stopOnError();
        return false;
    }
    if (!stored) {
        cswarning() << "BACKFILL: block " << seq << " not stored: " << storage_.last_error_message();
        return false;
    }
    firstStoredSeq_ = seq;
    backfillAnchor_ = BackfillAnchor{seq, pool.previous_hash()};
    if (crashUnindexed) {
        trxIndex_->flush();
        blockHashes_->flush();
        storage_.flush();
        cserror() << "BACKFILL: TESTNET build: block " << seq << " stored without its index entries, stopping at once";
        std::_Exit(9);
    }
    if (seq == 1 && uuid_ == 0) {
        // as recordBlock does: a node from a snapshot has read no block 1 so far
        uuid_ = uuidFromBlock(pool);
        csdebug() << kLogPrefix << "UUID = " << uuid_;
    }
    csdebug() << "BACKFILL: block " << seq << " stored";
    return true;
}

bool BlockChain::flushBackfill() {
    // no dbLock_, as for the flushes of a live checkpoint: the engines sync on their own
    trxIndex_->flush();
    blockHashes_->flush();
    return storage_.flush();
}

uint64_t BlockChain::uuid() const {
    return uuid_;
}

void BlockChain::onStartReadFromDB(cs::Sequence lastWrittenPoolSeq) {
    if (lastWrittenPoolSeq > 0) {
        cslog() << kLogPrefix << "start reading blocks from DB, " 
                << "last is " << WithDelimiters(lastWrittenPoolSeq);
    }
}

void BlockChain::onReadFromDB(csdb::Pool block, bool* shouldStop) {
    auto blockSeq = block.sequence();
    lastSequence_ = blockSeq;
    if (blockSeq == 1) {
        cs::Lock lock(dbLock_);
        uuid_ = uuidFromBlock(block);
        csdebug() << kLogPrefix << "UUID = " << uuid_;
    }

    if (!updateWalletIds(block, *walletsCacheUpdater_.get())) {
        cserror() << kLogPrefix << "updateWalletIds() failed on block #" << block.sequence();
        *shouldStop = true;
    }
    else {
        if (!blockHashes_->onNextBlock(block)) {
            cserror() << kLogPrefix << "blockHashes_->onReadBlock(block) failed on block #" << block.sequence();
            *shouldStop = true;
        }
        else {
            if (block.transactions_count() > 0) {
                const auto block_time = BlockChain::getBlockTime(block);
                for (auto& t : block.transactions()) {
                    t.set_time(block_time);
                }
            }
            updateNonEmptyBlocks(block);
            walletsCacheUpdater_->loadNextBlock(block, block.confidants(), *this);
            recordSpecialOrders(block);
        }
    }

    if (serializationManPtr_ && blockSeq && !*shouldStop) {
        const auto& sto = cs::ConfigHolder::instance().config()->getStorageSettings();
        const auto every = sto.checkpointEvery > 0 ? sto.checkpointEvery : kQuickStartSaveCachesInterval;
        const auto now = std::chrono::steady_clock::now();
        const bool byCount = (every > 0 && blockSeq % every == 0);
        const bool byTime = (sto.checkpointEveryMinutes > 0
            && now - lastCheckpointWallClock_ >= std::chrono::minutes(sto.checkpointEveryMinutes));
        if (byCount || byTime) {
            cslog() << kLogPrefix << "slow start: saving checkpoint at block " << WithDelimiters(blockSeq);
            trxIndex_->flush();
            // the checkpoint must not get ahead of the blocks on disk
            storage_.flush();
            cs::CheckpointHead head;
            head.sequence = blockSeq;
            head.head_hash = block.hash().to_binary();
            head.prev_hash = block.previous_hash().to_binary();
            const auto digest = checkpointDigest();
            if (serializationManPtr_->save(blockSeq, head, digest)) {
                cslog() << cs::stateDigestLine(blockSeq, digest.digest, digest.wallets) << " checkpoint";
                serializationManPtr_->pruneCheckpoints(sto.checkpointKeep);
                lastCheckpointWallClock_ = now;
                if (byCount) {
                    schedulePruning(blockSeq);  // carried out once blocks are applied live, not while the storage is read
                }
            }
            else {
                cserror() << kLogPrefix << "slow start: cannot save checkpoint at " << blockSeq;
            }
        }
    }
}

inline void BlockChain::updateNonEmptyBlocks(const csdb::Pool& pool) {
    const auto transactionsCount = pool.transactions_count();

    if (transactionsCount > 0) {
        totalTransactionsCount_ += transactionsCount;

        if (lastNonEmptyBlock_.transCount && pool.sequence() != lastNonEmptyBlock_.poolSeq) {
            previousNonEmpty_[pool.sequence()] = lastNonEmptyBlock_;
        }

        lastNonEmptyBlock_.poolSeq = pool.sequence();
        lastNonEmptyBlock_.transCount = static_cast<uint32_t>(transactionsCount);
    }
}

// The map links each non-empty block to the previous one. A node from a snapshot inherits a map
// that covers the whole chain (its lineage synced from block 0), so a backfilled block is found
// linked already; where the map has a gap, the block goes in between its neighbours
void BlockChain::mergeNonEmptyBlock(const csdb::Pool& pool) {
    const auto transactionsCount = pool.transactions_count();
    if (transactionsCount == 0) {
        return;
    }
    const cs::Sequence seq = pool.sequence();
    const NonEmptyBlockData block{seq, static_cast<uint32_t>(transactionsCount)};

    // the lowest non-empty block known above this one, which must name it as its previous
    cs::Sequence above = cs::kWrongSequence;
    const auto next = previousNonEmpty_.upper_bound(seq);
    if (next != previousNonEmpty_.end()) {
        const cs::Sequence previous = next->second.poolSeq;
        if (previous == seq) {
            return;
        }
        if (previous < seq) {
            previousNonEmpty_.emplace(seq, next->second);
            next->second = block;
            return;
        }
        if (previous >= next->first) {
            return;   // not a previous block: left alone
        }
        above = previous;    // the oldest block of the map, which has no entry of its own
    }
    else if (lastNonEmptyBlock_.transCount > 0 && lastNonEmptyBlock_.poolSeq > seq) {
        above = lastNonEmptyBlock_.poolSeq;
    }
    if (above != cs::kWrongSequence) {
        previousNonEmpty_.emplace(above, block);
    }
}

bool BlockChain::postInitFromDB(bool successfulQuickStart) {
    auto func = [](const cs::PublicKey& key, const WalletData& wallet) {
        double bal = wallet.balance_.to_double();
        if (bal < -std::numeric_limits<double>::min()) {
            csdebug() << kLogPrefix << "Wallet with negative balance (" << bal << ") detected: "
                      << cs::Utils::byteStreamToHex(key.data(), key.size()) << " ("
                      << EncodeBase58(key.data(), key.data() + key.size()) << ")";
        }
        return true;
    };
    walletsCacheStorage_->iterateOverWallets(func);
    if (successfulQuickStart) {
        emit stopReadingBlocksEvent(totalTransactionsCount_, successfulQuickStart);
    }
    return true;
}

csdb::PoolHash BlockChain::getLastHash() const {
    std::lock_guard lock(dbLock_);

    if (deferredBlock_.is_valid()) {
        return deferredBlock_.hash().clone();
    }

    return storage_.last_hash();
}

std::string BlockChain::getLastTimeStamp() const {
    std::lock_guard<decltype(dbLock_)> l(dbLock_);

    if (deferredBlock_.is_valid()) {
        if (deferredBlock_.user_field_ids().count(kFieldTimestamp) > 0) {
            return deferredBlock_.user_field(kFieldTimestamp).value<std::string>();
        }
        else {
            return std::string("0");
        }
    }
    else {
        return getLastBlock().user_field(kFieldTimestamp).value<std::string>();
    }
}

cs::Bytes BlockChain::getLastRealTrusted() const {
    std::lock_guard<decltype(dbLock_)> l(dbLock_);

    if (deferredBlock_.is_valid()) {
        return cs::Utils::bitsToMask(deferredBlock_.numberTrusted(), deferredBlock_.realTrusted());
    }
    else {
        return cs::Utils::bitsToMask(getLastBlock().numberTrusted(), getLastBlock().realTrusted());
    }
}

void BlockChain::writeGenesisBlock() {
    cswarning() << kLogPrefix << "Adding the genesis block";

    csdb::Pool genesis;
    csdb::Transaction transaction;

    std::string strAddr = "5B3YXqDTcWQFGAqEJQJP3Bg1ZK8FFtHtgCiFLT5VAxpe";
#ifdef CREDITS_TESTNET
    // test-network builds only: genesis funds go to a key the test network holds
    if (const char* key = std::getenv("CS_TESTNET_GENESIS_KEY"); key != nullptr && *key != '\0') {
        strAddr = key;
        cswarning() << kLogPrefix << "TESTNET build: genesis funds go to " << strAddr;
    }
#endif
    std::vector<uint8_t> pub_key;
    DecodeBase58(strAddr, pub_key);

    csdb::Address test_address = csdb::Address::from_public_key(pub_key);
    transaction.set_target(test_address);
    transaction.set_source(genesisAddress_);
    transaction.set_currency(csdb::Currency(1));
    transaction.set_amount(csdb::Amount(249'471'071, 0));
    transaction.set_max_fee(csdb::AmountCommission(0.0));
    transaction.set_counted_fee(csdb::AmountCommission(0.0));
    transaction.set_innerID(0);

    genesis.add_transaction(transaction);

    genesis.set_previous_hash(csdb::PoolHash());
    genesis.set_sequence(0);
    addNewWalletsToPool(genesis);

    csdebug() << kLogPrefix << "Genesis block completed ... trying to save";

    /*ignored =*/ finalizeBlock(genesis, true, cs::PublicKeys{});
    /*ignored =*/ applyBlockToCaches(genesis);
    deferredBlock_ = genesis;
    emit storeBlockEvent(deferredBlock_);

    csdebug() << genesis.hash().to_string();

    //uint32_t bSize;
    //auto p = genesis.to_byte_stream(bSize);
    //csdebug() << "Genesis" << cs::Utils::byteStreamToHex(p, bSize);
}

void BlockChain::iterateOverWallets(const std::function<bool(const cs::PublicKey&, const cs::WalletsCache::WalletData&)> func) {
    std::lock_guard lock(cacheMutex_);
    walletsCacheStorage_->iterateOverWallets(func);
}

#ifdef MONITOR_NODE
void BlockChain::iterateOverWriters(const std::function<bool(const cs::PublicKey&, const cs::WalletsCache::TrustedData&)> func) {
    std::lock_guard lock(cacheMutex_);
    walletsCacheStorage_->iterateOverWriters(func);
}

void BlockChain::applyToWallet(const csdb::Address& addr, const std::function<void(const cs::WalletsCache::WalletData&)> func) {
    std::lock_guard lock(cacheMutex_);
    auto pub = getAddressByType(addr, BlockChain::AddressType::PublicKey);
    auto wd = walletsCacheUpdater_->findWallet(pub.public_key());

    func(*wd);
}
#endif

size_t BlockChain::getSize() const {
    std::lock_guard lock(dbLock_);
    const auto storageSize = storage_.size();
    return deferredBlock_.is_valid() ? (storageSize + 1) : storageSize;
}

csdb::Pool BlockChain::loadBlock(const csdb::PoolHash& ph) const {
    if (ph.is_empty()) {
        return csdb::Pool{};
    }

    std::lock_guard l(dbLock_);

    if (deferredBlock_.hash() == ph) {
        return deferredBlock_.clone();
    }

    return storage_.pool_load(ph);
}

csdb::Pool BlockChain::loadBlock(const cs::Sequence sequence) const {
    std::lock_guard lock(dbLock_);

    if (deferredBlock_.is_valid() && deferredBlock_.sequence() == sequence) {
        // deferredBlock already composed:
        return deferredBlock_.clone();
    }
    if (sequence > getLastSeq()) {
        return csdb::Pool{};
    }
    return storage_.pool_load(sequence);
}

csdb::Pool BlockChain::loadBlockForSync(const cs::Sequence sequence) const {
    if (uncertainLastBlockFlag_ && uncertainSequence_ == sequence) {
        return csdb::Pool{};
    }
    else {
        return loadBlock(sequence);
    }
}

csdb::Pool BlockChain::loadBlockMeta(const csdb::PoolHash& ph, size_t& cnt) const {
    std::lock_guard lock(dbLock_);

    if (deferredBlock_.hash() == ph) {
        return deferredBlock_.clone();
    }

    return storage_.pool_load_meta(ph, cnt);
}

csdb::Transaction BlockChain::loadTransaction(const csdb::TransactionID& transId) const {
    std::lock_guard l(dbLock_);
    csdb::Transaction transaction;

    if (deferredBlock_.is_valid() && deferredBlock_.sequence() == transId.pool_seq()) {
        transaction = deferredBlock_.transaction(transId).clone();
        transaction.set_time(BlockChain::getBlockTime(deferredBlock_));
    }
    else {
        transaction = storage_.transaction(transId).clone();
        auto tmp = storage_.pool_load(transId.pool_seq());
        transaction.set_time(BlockChain::getBlockTime(tmp));
    }

    return transaction;
}

// Longest-chain guard: bound the depth of an automatic rollback while adopting a competing chain.
// A competing chain that asks us to unwind more than the configured bound of own blocks is either a
// deliberate network switch (a human must confirm it) or a chain that should not be followed:
// in both cases the safe local action is to stop unwinding and wait for the operator. The depth is
// measured against a fixed reference (the head when the episode started), not a counter that forward
// progress could reset, so alternating removals and appends cannot creep past it; the reference is
// kept in reorg-episode.json, so a restart does not reset it either. It is called from inside
// removeLastBlock() and compromiseLastBlock(), so every automatic removal is bounded whatever the
// caller, and rollbackHighWater_ is captured at the first removal from any path.
bool BlockChain::guardAutoRollback() {
    beginRollbackEpisode();

    // after --resolve-fork, never unwind to or below the fork point the operator cut the chain at
    if (approvedBranch_.has_value() && lastSequence_.load() <= approvedBranch_->forkPoint) {
        recordForkHeld("depth");
        return false;
    }

    // operator override: accept a deliberate deep switch ([params] allow_deep_rollback or the
    // CS_ALLOW_DEEP_ROLLBACK environment variable), for one completed episode
    if (deepRollbackApproved()) {
        deepOverrideUsed_ = true;  // spent when this episode completes
        return true;
    }
    const auto* config = cs::ConfigHolder::instance().config();
    const uint64_t maxDepth = (config != nullptr) ? config->maxAutoRollbackDepth()
                                                  : Consensus::MaxAutoRollbackDepth;
    if (maxDepth == 0) {
        return true; // max_auto_rollback=0: no depth bound (the authority gate still applies)
    }

    // refuse the removal that would take the head below the floor (no wraparound when near genesis)
    const cs::Sequence tip = lastSequence_.load();
    if (rollbackHighWater_ > maxDepth && tip <= rollbackHighWater_ - maxDepth) {
        recordForkHeld("depth");
        return false;
    }
    return true;
}

void BlockChain::beginRollbackEpisode() {
    if (rollbackEpisode_) {
        return;
    }
    const cs::Sequence tip = lastSequence_.load();
    rollbackEpisode_ = true;
    rollbackHighWater_ = tip; // the head we had before this rollback episode began
    rollbackLowWater_ = tip;
    deepOverrideUsed_ = false;
    cs::forkguard::saveEpisode(guardStateDir_, {rollbackHighWater_});
}

void BlockChain::onHeadAdvanced() {
    if (pendingHold_.has_value() && lastSequence_.load() != pendingHold_->head) {
        pendingHold_.reset();  // a refused block that did not stop the chain: no FORK HELD
    }
    // the rollback episode ends only once the chain climbs back strictly above the head it had when
    // the episode began, so the depth cannot creep past the limit by alternating removals and appends
    // below that head
    if (!rollbackEpisode_ || lastSequence_.load() <= rollbackHighWater_) {
        return;
    }
    rollbackEpisode_ = false;
    // one line per finished episode: how deep the node actually unwound (measured in CI)
    cslog() << kLogPrefix << "rollback episode ended: unwound " << (rollbackHighWater_ - rollbackLowWater_)
            << " block(s) below #" << WithDelimiters(rollbackHighWater_);
    if (deepOverrideUsed_ && !deepOverrideSpent_) {
        deepOverrideSpent_ = true;
        cserror() << kLogPrefix << "LONGEST-CHAIN GUARD: allow_deep_rollback (or CS_ALLOW_DEEP_ROLLBACK) has served "
                  << "one completed rollback episode and is now OFF until the node restarts. Remove it from "
                  << "config.ini (or the environment) now: left on, it would lift the bound again at the next start.";
    }
    deepOverrideUsed_ = false;
    cs::forkguard::clearEpisode(guardStateDir_);
    std::optional<cs::forkguard::ForkRecord> keep;
    bool wasHeld = false;
    {
        std::lock_guard l(guardMutex_);
        if (forkRecord_.has_value()) {
            wasHeld = forkRecord_->held;
            forkRecord_->held = false;
            if (forkRecord_->hasDismissal()) {
                keep = forkRecord_;  // the dismissed branch stays refused and quiet
            }
            else {
                forkRecord_.reset();
            }
        }
    }
    if (keep.has_value()) {
        cs::forkguard::saveForkRecord(guardStateDir_, *keep);
    }
    else {
        cs::forkguard::clearForkRecord(guardStateDir_);
    }
    if (wasHeld) {
        cswarning() << kLogPrefix << "FORK HELD cleared: the chain is back above #" << WithDelimiters(rollbackHighWater_);
    }
}

cs::forkguard::ForkRecord BlockChain::buildForkRecord(const char* reason) {
    cs::forkguard::ForkRecord r;
    {
        std::lock_guard l(guardMutex_);
        if (forkRecord_.has_value()) {
            r = *forkRecord_;  // keeps an earlier dismissal: that branch stays dismissed
        }
    }
    r.held = true;
    r.reason = reason;
    r.sinceUnix = static_cast<int64_t>(std::time(nullptr));
    r.highWater = rollbackEpisode_ ? rollbackHighWater_ : lastSequence_.load();
    const cs::Sequence tip = lastSequence_.load();
    r.ourHead = tip;
    r.ourHeadHash = getHashBySequence(tip).to_string();
    // the fork point: the highest of our blocks the competing chain can share
    cs::Sequence candidate = tip;
    bool candidateExcluded = true;  // without a competing block, our head is the one disputed
    r.forkPointExact = false;
    r.competingSeq = 0;
    r.competingHash.clear();
    if (competing_.has_value() && competing_->seq > 0) {
        r.competingSeq = competing_->seq;
        r.competingHash = competing_->hash.to_string();
        candidate = std::min<cs::Sequence>(competing_->seq - 1, tip);
        if (candidate + 1 == competing_->seq) {
            // the competing block names its previous block: ours at that height is shared or not
            r.forkPointExact = !competing_->previous.is_empty() && getHashBySequence(candidate) == competing_->previous;
            candidateExcluded = !r.forkPointExact;
        }
        else {
            candidateExcluded = false;  // nothing known about our block at that height
        }
    }
    r.forkPoint = (candidateExcluded && candidate > 0) ? candidate - 1 : candidate;
    r.forkPointHash = getHashBySequence(r.forkPoint).to_string();
    // our block right after the fork point: the branch a cut there abandons
    r.ourNextHash = r.forkPoint + 1 <= tip ? getHashBySequence(r.forkPoint + 1).to_string() : std::string{};
    r.peerKey.clear();
    r.peerAddress.clear();
    r.peerHeight = 0;
    if (syncSource_.has_value()) {
        const auto& key = syncSource_->first;
        r.peerKey = EncodeBase58(key.data(), key.data() + key.size());
        r.peerHeight = syncSource_->second;
        if (peerAddressResolver_) {
            r.peerAddress = peerAddressResolver_(key);
        }
    }
    return r;
}

bool BlockChain::recordForkHeld(const char* reason) {
    const std::string competingHash = competing_.has_value() ? competing_->hash.to_string() : std::string{};
    const std::string competingPrev = competing_.has_value() ? competing_->previous.to_string() : std::string{};
    {
        std::lock_guard l(guardMutex_);
        if (forkRecord_.has_value() && forkRecord_->hasDismissal() && competing_.has_value() &&
            forkRecord_->inDismissedBranch(competingHash, competingPrev)) {
            // a branch the operator dismissed: still refused, never FORK HELD again. The branch is
            // followed by its hashes only through blocks vouched for by our confidants, so blocks
            // anyone can forge never grow (or evict from) that list.
            bool grew = false;
            if (competing_->vouched) {
                const size_t before = forkRecord_->branchHashes.size();
                forkRecord_->addBranchHash(competingHash);
                grew = forkRecord_->branchHashes.size() != before;
            }
            const auto now = std::chrono::steady_clock::now();
            if (lastDismissedLog_ == std::chrono::steady_clock::time_point{} || now - lastDismissedLog_ >= std::chrono::hours(1)) {
                lastDismissedLog_ = now;
                csinfo() << kLogPrefix << "competing branch at #" << WithDelimiters(forkRecord_->dismissedSeq) << " ("
                         << forkRecord_->dismissedHash << ") dismissed by the operator on "
                         << cs::forkguard::utcTime(forkRecord_->dismissedUnix) << "; still refused (block #"
                         << WithDelimiters(competing_->seq) << ")";
            }
            if (grew) {
                cs::forkguard::saveForkRecord(guardStateDir_, *forkRecord_);
            }
            return false;
        }
        if (syncSource_.has_value()) {
            // the peers that sent refused blocks: candidates for the fork point search
            const auto& key = syncSource_->first;
            refusedPeers_.erase(std::remove(refusedPeers_.begin(), refusedPeers_.end(), key), refusedPeers_.end());
            refusedPeers_.insert(refusedPeers_.begin(), key);
            if (refusedPeers_.size() > 4) {
                refusedPeers_.resize(4);
            }
        }
        if (forkRecord_.has_value() && forkRecord_->held) {
            return true; // one record per episode: the first refusal
        }
    }
    if (std::string(reason) == "authority") {
        // any sync reply can carry a block not vouched for by our confidants (a peer on a minority
        // branch): the block is refused at once, but FORK HELD (files, banner, healthcheck) is
        // reported only if the head stays where it was (promotePendingHold), so that it does not flap
        if (!pendingHold_.has_value()) {
            pendingHold_ = PendingHold{buildForkRecord(reason), lastSequence_.load(), std::chrono::steady_clock::now(), 0};
        }
        return true;
    }
    holdFork(buildForkRecord(reason));
    return true;
}

void BlockChain::holdFork(cs::forkguard::ForkRecord r) {
    pendingHold_.reset();
    beginRollbackEpisode();  // FORK HELD ends with the episode
    r.highWater = rollbackHighWater_;
    {
        std::lock_guard l(guardMutex_);
        forkRecord_ = r;
        refusedLine_ = cs::forkguard::RepeatedLine{};  // a new episode: its first refusal gets a line at once
    }
    cs::forkguard::saveForkRecord(guardStateDir_, r);

    const auto* config = cs::ConfigHolder::instance().config();
    const uint64_t maxDepth = (config != nullptr) ? config->maxAutoRollbackDepth() : Consensus::MaxAutoRollbackDepth;
    if (r.reason == "depth") {
        cserror() << kLogPrefix << "LONGEST-CHAIN GUARD: a competing chain requires rolling back more than "
                  << maxDepth << " of our own confirmed blocks (reference head #" << WithDelimiters(rollbackHighWater_)
                  << ", now #" << WithDelimiters(r.ourHead) << "). Keeping our chain: FORK HELD, operator review required.";
    }
    else if (r.reason == "authority") {
        cserror() << kLogPrefix << "a competing block #" << WithDelimiters(r.competingSeq)
                  << " is not vouched for by this node's confidants and the head has not moved since. Keeping our chain: "
                  << "FORK HELD, operator review required.";
    }
    else {
        cserror() << kLogPrefix << "the fork record " << cs::forkguard::kForkFile << " could not be read: keeping our "
                  << "chain, FORK HELD, operator review required.";
    }
    cserror() << kLogPrefix << cs::forkguard::summary(r);
}

bool BlockChain::promotePendingHold(bool roundStarted) {
    if (!pendingHold_.has_value()) {
        return false;
    }
    if (lastSequence_.load() != pendingHold_->head) {
        pendingHold_.reset();  // the head moved: the refused block was no fork this node is stuck on
        return false;
    }
    if (roundStarted) {
        ++pendingHold_->rounds;
    }
    const bool stuck = pendingHold_->rounds >= 2 ||
                       std::chrono::steady_clock::now() - pendingHold_->since >= std::chrono::minutes(1);
    if (!stuck) {
        return false;
    }
    holdFork(pendingHold_->record);
    return true;
}

bool BlockChain::applyLocatedForkPoint(const cs::forkguard::ForkRecord& expected, cs::Sequence located,
                                       const std::string& hash, bool deeper, const std::string& peerKey, bool verified,
                                       const std::string& nextHash) {
    // our block at the located point must still be the one the search compared (read before the lock:
    // the hash lookups take the storage lock)
    if (!deeper && (hash.empty() || located > lastSequence_.load() || getHashBySequence(located).to_string() != hash)) {
        cswarning() << kLogPrefix << "fork point search: block #" << WithDelimiters(located)
                    << " changed since the search compared it, the record is left as it was";
        return false;
    }
    // our block right after the located point: the branch a cut there abandons
    const std::string ourNext = (!deeper && located + 1 <= lastSequence_.load()) ? getHashBySequence(located + 1).to_string()
                                                                                 : std::string{};
    cs::forkguard::ForkRecord r;
    {
        std::lock_guard l(guardMutex_);
        if (!forkRecord_.has_value() || !forkRecord_->held || forkRecord_->located ||
            forkRecord_->sinceUnix != expected.sinceUnix || forkRecord_->forkPoint != expected.forkPoint ||
            forkRecord_->competingHash != expected.competingHash) {
            return false;  // another record (or none) by now: the answer is for a fork no longer held
        }
        forkRecord_->located = true;
        forkRecord_->upperBound = forkRecord_->forkPoint;
        forkRecord_->locatedWith = peerKey;
        if (deeper) {
            forkRecord_->deeper = true;
            forkRecord_->deeperThan = located;
        }
        else {
            forkRecord_->locatedPoint = located;
            forkRecord_->locatedHash = hash;
            forkRecord_->locatedVerified = verified;
            forkRecord_->ourNextHash = ourNext;
            // the competing branch's first block, as verified: the block --resolve-fork then prefers
            forkRecord_->locatedNextHash = verified ? nextHash : std::string{};
            if (verified) {
                // the other branch provably continues from our block there: that is the fork point
                forkRecord_->forkPoint = located;
                forkRecord_->forkPointHash = hash;
                forkRecord_->forkPointExact = true;
            }
        }
        r = *forkRecord_;
    }
    cs::forkguard::saveForkRecord(guardStateDir_, r);
    if (deeper) {
        cserror() << kLogPrefix << "fork point search: a peer's block already differs from ours at #" << WithDelimiters(located)
                  << ", " << (r.upperBound - located) << " blocks below the upper bound #" << WithDelimiters(r.upperBound)
                  << " (not verified): the fork may be deeper; --resolve-fork still cuts at the upper bound";
    }
    else if (verified) {
        cswarning() << kLogPrefix << "fork point search: the last common block is #" << WithDelimiters(located) << " ("
                    << hash << "), verified, located from the upper bound #" << WithDelimiters(r.upperBound)
                    << "; --resolve-fork now cuts there";
    }
    else {
        cswarning() << kLogPrefix << "fork point search: a peer's blocks place the last common block at #"
                    << WithDelimiters(located) << ", but its next block could not be verified against our confidants: "
                    << "a hint only. --resolve-fork cuts at the upper bound #" << WithDelimiters(r.upperBound)
                    << "; --resolve-fork --to-located at #" << WithDelimiters(located);
    }
    cserror() << kLogPrefix << cs::forkguard::summary(r);
    return true;
}

bool BlockChain::dismissFork() {
    cs::forkguard::ForkRecord r;
    {
        std::lock_guard l(guardMutex_);
        if (!forkRecord_.has_value() || !forkRecord_->held) {
            return false;
        }
        forkRecord_->held = false;
        forkRecord_->dismissedUnix = static_cast<int64_t>(std::time(nullptr));
        // the first block of that branch after the fork point, as far as this node has seen it
        forkRecord_->dismissedSeq = forkRecord_->competingSeq;
        forkRecord_->dismissedHash = forkRecord_->competingHash;
        forkRecord_->addBranchHash(forkRecord_->competingHash);
        if (!forkRecord_->hasDismissal()) {
            // no competing block known (a bad-hash reply): nothing to recognise it by, just clear it
            forkRecord_.reset();
            r.held = false;
        }
        else {
            r = *forkRecord_;
        }
    }
    if (r.hasDismissal()) {
        cs::forkguard::saveForkRecord(guardStateDir_, r);
        cswarning() << kLogPrefix << "FORK HELD dismissed by the operator: keeping this chain; the competing branch at #"
                    << WithDelimiters(r.dismissedSeq) << " (" << r.dismissedHash << ") stays refused";
    }
    else {
        cs::forkguard::clearForkRecord(guardStateDir_);
        cswarning() << kLogPrefix << "FORK HELD dismissed by the operator: keeping this chain";
    }
    return true;
}

bool BlockChain::checkDismissTrigger() {
    if (guardStateDir_.empty()) {
        return false;
    }
    namespace fs = std::filesystem;
    std::error_code ec;
    const fs::path trigger = fs::path(guardStateDir_) / cs::forkguard::kDismissTrigger;
    if (!fs::exists(trigger, ec)) {
        return false;
    }
    const bool dismissed = dismissFork();
    if (!dismissed) {
        cslog() << kLogPrefix << "the " << cs::forkguard::kDismissTrigger << " file is there but no fork is held: nothing to dismiss";
    }
    fs::remove(trigger, ec);
    if (ec) {
        cserror() << kLogPrefix << "cannot remove " << trigger.string() << ": " << ec.message();
    }
    return dismissed;
}

bool BlockChain::mayUnwindLastBlock() {
    // the start-up integrity repair removes blocks of this node's own database that failed the hash
    // check (cacheLastBlocks, incorrectBlocks_): a local repair, not a network reorg, so not bounded
    return integrityRepair_ || guardAutoRollback();
}

bool BlockChain::forkHeld() const {
    std::lock_guard l(guardMutex_);
    return forkRecord_.has_value() && forkRecord_->held;
}

std::optional<cs::forkguard::ForkRecord> BlockChain::forkHeldRecord() const {
    std::lock_guard l(guardMutex_);
    if (forkRecord_.has_value() && forkRecord_->held) {
        return forkRecord_;
    }
    return std::nullopt;
}

std::optional<cs::forkguard::ForkRecord> BlockChain::forkRecord() const {
    std::lock_guard l(guardMutex_);
    return forkRecord_;
}

void BlockChain::setSyncSource(const cs::PublicKey& key, cs::Sequence announcedHeight) {
    syncSource_ = std::make_pair(key, announcedHeight);
}

void BlockChain::clearSyncSource() {
    syncSource_.reset();
}

void BlockChain::setPeerAddressResolver(std::function<std::string(const cs::PublicKey&)> resolver) {
    peerAddressResolver_ = std::move(resolver);
}

std::vector<cs::PublicKey> BlockChain::recentRefusedPeers() const {
    std::lock_guard l(guardMutex_);
    return refusedPeers_;
}

void BlockChain::setResolveFork(cs::Sequence seq, const csdb::PoolHash& hash, const std::string& competingHash,
                                const std::string& abandonedHash, const std::string& peerKey) {
    resolveForkSeq_ = seq;
    resolveForkHash_ = hash;
    resolveCompetingHash_ = competingHash;
    resolveAbandonedHash_ = abandonedHash;
    resolvePeerKey_ = peerKey;
}

void BlockChain::setGuardStateDir(const std::string& dir) {
    guardStateDir_ = dir;
    const cs::Sequence tip = lastSequence_.load();
    bool corrupt = false;
    if (const auto e = cs::forkguard::loadEpisode(dir, &corrupt)) {
        if (tip <= e->highWater) {
            rollbackEpisode_ = true;
            rollbackHighWater_ = e->highWater;
            rollbackLowWater_ = tip;
            cswarning() << kLogPrefix << "rollback episode resumed: reference head #" << WithDelimiters(e->highWater)
                        << ", head #" << WithDelimiters(tip);
        }
        else {
            cs::forkguard::clearEpisode(dir);
        }
    }
    else if (corrupt) {
        // fail safe: an unreadable reference must not lift the bound, so a new episode starts here
        cserror() << kLogPrefix << cs::forkguard::kEpisodeFile << " in " << dir << " cannot be read: a rollback "
                  << "episode starts at the current head #" << WithDelimiters(tip) << " instead";
        rollbackEpisode_ = false;
        beginRollbackEpisode();
    }
    corrupt = false;
    if (auto r = cs::forkguard::loadForkRecord(dir, &corrupt)) {
        if (!rollbackEpisode_) {
            r->held = false;  // the chain is past that episode
        }
        if (r->held || r->hasDismissal()) {
            {
                std::lock_guard l(guardMutex_);
                forkRecord_ = *r;
            }
            if (r->held) {
                cserror() << kLogPrefix << cs::forkguard::summary(*r);
            }
            else {
                cs::forkguard::saveForkRecord(dir, *r);
            }
        }
        else {
            cs::forkguard::clearForkRecord(dir);
        }
    }
    else if (corrupt) {
        // the record is lost: report FORK HELD with what is known and keep refusing through the episode
        cserror() << kLogPrefix << cs::forkguard::kForkFile << " in " << dir << " cannot be read";
        {
            std::lock_guard l(guardMutex_);
            forkRecord_.reset();
        }
        cs::forkguard::ForkRecord r;
        r.reason = "unreadable";
        r.sinceUnix = static_cast<int64_t>(std::time(nullptr));
        r.ourHead = tip;
        r.ourHeadHash = getHashBySequence(tip).to_string();
        r.forkPoint = tip;  // unknown; no hash, so --resolve-fork refuses and the operator cuts by hand
        holdFork(r);
    }
    corrupt = false;
    approvedBranch_ = cs::forkguard::loadApprovedBranch(dir, &corrupt);
    if (corrupt) {
        cserror() << kLogPrefix << cs::forkguard::kApprovedFile << " in " << dir << " cannot be read: no branch is "
                  << "approved; removing it";
        cs::forkguard::clearApprovedBranch(dir);
    }
    resetAbandonedLine();
    if (approvedBranch_.has_value()) {
        cslog() << kLogPrefix << "branch approved with --resolve-fork: block #" << WithDelimiters(approvedBranch_->seq)
                << " (" << approvedBranch_->hash << ") after the fork point #" << WithDelimiters(approvedBranch_->forkPoint);
        if (approvedBranch_->preferring()) {
            cswarning() << kLogPrefix << "until the node is past block #" << WithDelimiters(approvedBranch_->seq)
                        << " it stores there only that block (the branch chosen with --resolve-fork), until "
                        << cs::forkguard::utcTime(approvedBranch_->untilUnix) << " at most"
                        << (approvedBranch_->peerKey.empty() ? std::string{} : ", asking " + approvedBranch_->peerKey + " first");
        }
        else if (!approvedBranch_->abandonedHash.empty()) {
            cswarning() << kLogPrefix << "the block chosen with --resolve-fork was not received in time; the abandoned block "
                        << approvedBranch_->abandonedHash << " stays refused at #" << WithDelimiters(approvedBranch_->seq)
                        << " until the operator acts again (--resolve-fork or --set-bc-top)";
        }
        checkApprovedBranch();
    }
    // a dismiss-fork file left while the node was stopped
    checkDismissTrigger();
}

void BlockChain::checkResolvePreference(int64_t nowUnix) {
    if (!approvedBranch_.has_value() || !approvedBranch_->expireIfDue(nowUnix)) {
        return;
    }
    if (approvedBranch_->abandonedHash.empty()) {
        cserror() << kLogPrefix << "the block #" << WithDelimiters(approvedBranch_->seq) << " (" << approvedBranch_->hash
                  << ") chosen with --resolve-fork was not received within " << cs::forkguard::kPreferenceSeconds / 60
                  << " minutes; the preference ends (no abandoned block is known to keep refusing). Check the chain "
                  << "with other nodes or the monitor";
        dropApprovedBranch("the preference timed out");
        return;
    }
    cs::forkguard::saveApprovedBranch(guardStateDir_, *approvedBranch_);
    resetAbandonedLine();
    cserror() << kLogPrefix << "the block #" << WithDelimiters(approvedBranch_->seq) << " (" << approvedBranch_->hash
              << ") chosen with --resolve-fork was not received within " << cs::forkguard::kPreferenceSeconds / 60
              << " minutes: the preference for it ends, but the abandoned block " << approvedBranch_->abandonedHash
              << " stays refused at that height until the operator acts again. Check the chain with other nodes or "
              << "the monitor, then run --resolve-fork or --set-bc-top <sequence> again";
}

const BlockChain::AbandonedLink* BlockChain::abandonedLink(const std::string& hash) const {
    if (hash.empty()) {
        return nullptr;
    }
    for (const auto& link : abandonedLine_) {
        if (link.hash == hash) {
            return &link;
        }
    }
    return nullptr;
}

bool BlockChain::inAbandonedLine(const std::string& hash) const {
    return abandonedLink(hash) != nullptr;
}

void BlockChain::learnAbandonedBlock(const csdb::Pool& block) {
    // the abandoned block itself, recognised by its hash: its confidants vouch for its children
    if (!abandonedLine_.empty() && abandonedLine_.front().confidants.empty() &&
        block.hash().to_string() == abandonedLine_.front().hash) {
        abandonedLine_.front().confidants = block.confidants();
    }
}

void BlockChain::extendAbandonedLine(const csdb::Pool& block) {
    // a block joins the line only if its round confirmations are signed by a majority of its parent's
    // confidants, the parent being in the line with known confidants: as the chain itself is linked, so
    // anyone can name a hash of the line, but nobody can fill the list without those confidants
    const auto* parent = abandonedLink(block.previous_hash().to_string());
    const std::string hash = block.hash().to_string();
    if (parent == nullptr || parent->confidants.empty() || abandonedLine_.size() >= kMaxAbandonedLine ||
        inAbandonedLine(hash) || !confirmedByConfidants(block, parent->confidants)) {
        return;
    }
    std::string reason;
    if (!cs::BlockVerifier::verifySignatures(block, reason)) {
        return;  // and signed by the confidants it names, as a synced block
    }
    abandonedLine_.push_back({hash, block.confidants()});
}

void BlockChain::resetAbandonedLine() {
    // only while the preference lasts: once it ends the node takes blocks as it did before
    abandonedLine_.clear();
    cacheDropPending_ = false;
    if (approvedBranch_.has_value() && approvedBranch_->preferring() && !approvedBranch_->abandonedHash.empty()) {
        abandonedLine_.push_back({approvedBranch_->abandonedHash, approvedBranch_->abandonedConfidants});
        cacheDropPending_ = true;  // the cleanup at the start of the preference
    }
}

size_t BlockChain::dropAbandonedFromCache() {
    if (!cacheDropPending_.exchange(false)) {
        return 0;
    }
    size_t removed = 0;
    cs::Lock lock(cachedBlocksMutex_);
    if (cachedBlocks_->isEmpty()) {
        return 0;
    }
    // ascending: a block built on one of the line goes, and joins the line if its parent's confidants
    // confirmed it, so that its own children go too
    for (const cs::Sequence seq : cachedBlocks_->keys()) {
        const auto data = cachedBlocks_->value(seq);
        if (!data.has_value() || !inAbandonedLine(data->pool.previous_hash().to_string())) {
            continue;
        }
        extendAbandonedLine(data->pool);
        cachedBlocks_->remove(seq);
        ++removed;
    }
    if (removed > 0) {
        cslog() << kLogPrefix << "dropped " << removed << " cached block(s) of the branch abandoned with --resolve-fork";
    }
    return removed;
}

void BlockChain::logBranchRefusal(const csdb::Pool& pool, const char* what) {
    ++branchRefusals_;
    const auto now = std::chrono::steady_clock::now();
    if (lastBranchRefusalLog_ == std::chrono::steady_clock::time_point{} || now - lastBranchRefusalLog_ >= std::chrono::minutes(1)) {
        lastBranchRefusalLog_ = now;
        std::string why = "it continues the branch abandoned with --resolve-fork";
        if (approvedBranch_.has_value()) {
            why = "after --resolve-fork the node takes at #" + std::to_string(approvedBranch_->seq) + " only the chosen block " +
                  approvedBranch_->hash +
                  (approvedBranch_->preferring() ? "" : " (preference timed out: the abandoned block stays refused)");
        }
        cswarning() << kLogPrefix << what << " #" << WithDelimiters(pool.sequence()) << " (" << pool.hash().to_string()
                    << ") refused: " << why << "; " << branchRefusals_ << " refused so far";
    }
}

bool BlockChain::refuseForApprovedBranch(const csdb::Pool& pool, const char* what) {
    logBranchRefusal(pool, what);
    return false;
}

void BlockChain::dropApprovedBranch(const char* why) {
    if (!approvedBranch_.has_value()) {
        return;
    }
    cslog() << kLogPrefix << "branch approved with --resolve-fork (block #" << WithDelimiters(approvedBranch_->seq)
            << "): " << why << "; the approval ends";
    approvedBranch_.reset();
    resetAbandonedLine();
    cs::forkguard::clearApprovedBranch(guardStateDir_);
}

void BlockChain::checkApprovedBranch() {
    if (!approvedBranch_.has_value()) {
        return;
    }
    const cs::Sequence tip = lastSequence_.load();
    if (tip < approvedBranch_->seq) {
        return;
    }
    if (getHashBySequence(approvedBranch_->seq).to_string() == approvedBranch_->hash) {
        dropApprovedBranch("the node follows it");
    }
    else if (tip > approvedBranch_->seq) {
        dropApprovedBranch("the node went on with another block at that height");
    }
}

bool BlockChain::deepRollbackEnvSet() {
    const char* v = std::getenv("CS_ALLOW_DEEP_ROLLBACK");
    return v != nullptr && *v != '\0';
}

bool BlockChain::deepRollbackApproved() const {
    if (deepOverrideSpent_) {
        return false;
    }
    const auto* config = cs::ConfigHolder::instance().config();
    return deepRollbackEnvSet() || (config != nullptr && config->allowDeepRollback());
}

// A competing block legitimately asks us to roll back only if it is vouched for by authority this node
// already recognises. We verify its round confirmations against the confidants of our own current last
// block, exactly as BlockVerifier does for a block arriving from the network. Checking the block against
// the confidants it declares itself (as a self-signature check would) proves nothing: any block
// names its own keys and signs for itself. A legitimate micro-fork passes, because the honest competing
// block at the same height was produced by the same deterministically elected trusted group whose keys
// confirm our last block; a block without confirmations from that group fails and never triggers an
// unwind. Bootstrap blocks carry no such confirmations and fail here; they go through
// isBootstrapAuthenticatedLocally() instead.
bool BlockChain::hasTrustedConfirmations(const csdb::Pool& competing) const {
    return confirmedByConfidants(competing, getLastBlock().confidants());
}

bool BlockChain::verifiesAfterOurBlock(const csdb::Pool& block) const {
    if (!block.is_valid() || block.sequence() < 2) {
        return false;
    }
    const csdb::Pool parent = loadBlock(block.sequence() - 1);
    if (!parent.is_valid() || block.previous_hash() != parent.hash()) {
        return false;
    }
    std::string reason;
    if (!cs::BlockVerifier::verifySignatures(block, reason)) {
        csdebug() << kLogPrefix << "block #" << block.sequence() << " signatures: " << reason;
        return false;
    }
    // a bootstrap block is refused here: it carries no confirmations to check
    return confirmedByConfidants(block, parent.confidants());
}

bool BlockChain::confirmedByConfidants(const csdb::Pool& competing, const std::vector<cs::PublicKey>& trustedConfidants) const {
    // Strict pre-checks for the unwind decision only; BlockVerifier::verifyConfirmations keeps the
    // exceptions it has for normal block validation (sequence < 2, one-entry masks), which must not be
    // enough to make this node unwind its own chain.
    const auto fail = [&competing](const char* why) {
        csdebug() << kLogPrefix << "competing block #" << competing.sequence()
                  << " not confirmed by our confidants: " << why;
        return false;
    };
    if (!competing.is_valid() || competing.sequence() < 2) {
        return fail("no confirmations to check");
    }
    // BlockVerifier::verifyConfirmations accepts a bootstrap block without checking any confirmation
    if (BlockChain::isBootstrap(competing)) {
        return fail("bootstrap block carries no confirmations");
    }
    if (competing.numberConfirmations() == 0 || competing.roundConfirmations().empty()) {
        return fail("no round confirmations");
    }
    const auto confMask = cs::Utils::bitsToMask(competing.numberConfirmations(), competing.roundConfirmationMask());
    if (confMask.size() <= 1 || confMask.size() != trustedConfidants.size()) {
        return fail("confirmation mask does not match our confidants");
    }
    const size_t confirming = NodeUtils::realTrustedValue(confMask);
    if (competing.roundConfirmations().size() != confirming) {
        return fail("confirmation count does not match its mask");
    }
    if (confirming * 2 <= trustedConfidants.size()) {
        return fail("fewer than a majority of our confidants confirm it");
    }
    std::string reason;
    if (!cs::BlockVerifier::verifyConfirmations(competing, trustedConfidants, reason)) {
        return fail(reason.c_str());
    }
    return true;
}

bool BlockChain::isBootstrapAuthenticatedLocally(const csdb::Pool& competing) const {
    std::string reason;
    if (!cs::BlockVerifier::verifySignatures(competing, reason)) {
        csdebug() << kLogPrefix << "bootstrap block #" << competing.sequence() << " signatures: " << reason;
        return false;
    }
    const auto& confidants = competing.confidants();
    if (confidants.empty()) {
        return false;
    }
    // a round table this node accepted itself (its bootstrap table was checked when it was taken)
    const auto& conveyer = cs::Conveyer::instance();
    if (conveyer.currentRoundTable().confidants == confidants) {
        return true;
    }
    const cs::RoundNumber current = conveyer.currentRoundNumber();
    for (cs::RoundNumber back = 0; back < 3 && back <= current; ++back) {
        const cs::RoundTable* table = conveyer.roundTable(current - back);
        if (table != nullptr && table->confidants == confidants) {
            return true;
        }
    }
    csdebug() << kLogPrefix << "bootstrap block #" << competing.sequence()
              << " names confidants of no round table this node accepted";
    return false;
}

bool BlockChain::competingBlockMayTriggerUnwind(const csdb::Pool& competing) const {
    if (deepRollbackApproved()) {
        return true; // operator path: a deliberate switch to a chain confirmed by other confidants
    }
    if (BlockChain::isBootstrap(competing)) {
        return isBootstrapAuthenticatedLocally(competing);
    }
    return hasTrustedConfirmations(competing);
}

// - remove the last block from the top of blockchain
// - remove pair (hash, sequence) from cache (blockHashes_)
// - decrement the last sequence by 1
// - undo all transactions / new wallets
void BlockChain::removeLastBlock() {
    if (blocksToBeRemoved_ == 0) {
        csmeta(csdebug) << kLogPrefix << "There are no blocks, allowed to be removed";
        return;
    }
    // longest-chain guard: every caller of removeLastBlock is an automatic reorg/sync removal or the
    // start-up integrity repair (the operator truncates with --set-bc-top / --resolve-fork, at start-up,
    // in the storage, not here), so bound the depth here, once, for all of the automatic ones. When the
    // limit is reached the block is kept and the caller sees its own last block unchanged; the node
    // reports FORK HELD until the episode ends or the operator truncates.
    if (!mayUnwindLastBlock()) {
        cswarning() << kLogPrefix << "longest-chain guard kept the last block, automatic rollback stopped";
        return;
    }
    //--blocksToBeRemoved_;
	cs::Sequence remove_seq = lastSequence_;
	csdb::PoolHash remove_hash = blockHashes_->find(remove_seq);
    csmeta(csdebug) << remove_seq;
    csdb::Pool pool{};

    {
        std::lock_guard lock(dbLock_);

        if (deferredBlock_.is_valid()) {
            pool = deferredBlock_;
            deferredBlock_ = csdb::Pool{};
        }
        else {
            pool = storage_.pool_remove_last();
        }
    }

    if (!pool.is_valid()) {
        csmeta(cserror) << kLogPrefix << "Error! Removed pool is not valid";

		if (remove_hash.is_empty()) {
			cserror() << kLogPrefix << "storage is corrupted, storage rescan is required, removed hash is empty";
			return;
		}
        csinfo() << kLogPrefix << "pool to be deleted is not valid, trying to use repair_remove";
		{
			std::lock_guard lock(dbLock_);
			if (!storage_.pool_remove_last_repair(remove_seq, remove_hash)) {
				cserror() << kLogPrefix << "storage is corrupted, storage rescan is required";
				return;
			}
		}

		cswarning() << kLogPrefix << "Wallets balances maybe invalidated, storage rescan required";
    }
    else {
        // just removed pool is valid

        if (!(remove_hash == pool.hash())) {
            cswarning() << kLogPrefix << "Hashes cache is corrupted, storage rescan is required: last: " 
                << remove_hash.to_string() << ", pool: " << pool.hash().to_string() 
                << ", total hashes: " << blockHashes_->size() 
                << ", total pools: " << getLastSeq() + 1ULL;
            remove_hash = pool.hash();
        }

        if (pool.sequence() == 0) {
            csmeta(cswarning) << kLogPrefix << "Attempt to remove Genesis block !!!!!";
            return;
        }

		// such operations are only possible on valid pool:
        totalTransactionsCount_ -= pool.transactions().size();
		walletsCacheUpdater_->loadNextBlock(pool, pool.confidants(), *this, true);
		// remove wallets exposed by the block
		removeWalletsInPoolFromCache(pool);
		// signal all subscribers, transaction index is still consistent up to removed block!
		emit removeBlockEvent(pool);

        if (lastNonEmptyBlock_.poolSeq == pool.sequence()) {
            lastNonEmptyBlock_ = previousNonEmpty_[lastNonEmptyBlock_.poolSeq];
            previousNonEmpty_.erase(pool.sequence());
        }
    }

    // to be sure, try to remove both sequence and hash
    if (!blockHashes_->remove(remove_seq)) {
        blockHashes_->remove(remove_hash);
    }
    --lastSequence_;
    if (rollbackEpisode_ && lastSequence_.load() < rollbackLowWater_) {
        rollbackLowWater_ = lastSequence_.load();
    }

    csmeta(csdebug) << kLogPrefix << "done";
}

bool BlockChain::compromiseLastBlock(const csdb::PoolHash& desired_hash) {
    csdb::Pool last_block = csdb::Pool{};
    {
        cs::Lock lock(dbLock_);

        if (deferredBlock_.is_valid()) {
            last_block = deferredBlock_.clone();
        }
    }
    if (!last_block.is_valid()) {
        cserror() << kLogPrefix << "can only compromise the deferred block, not flushed yet";
        uncertainLastBlockFlag_ = false;
        return false;
    }

    // longest-chain guard: marking the last block uncertain is the first step of an automatic unwind,
    // so it is bounded here too. Beyond the depth limit the block is kept and the caller falls through
    // to its keep-own-chain branch.
    if (!mayUnwindLastBlock()) {
        cswarning() << kLogPrefix << "longest-chain guard kept the last block, not compromising it";
        return false;
    }

    const auto seq = last_block.sequence();
    const auto current = last_block.hash();
    const auto desired = desired_hash;

    if (uncertainLastBlockFlag_ && seq != uncertainSequence_) {
        cswarning() << kLogPrefix << "change uncertain sequence from " << uncertainSequence_ << " to " << seq;
    }
    uncertainSequence_ = seq;
    if (uncertainLastBlockFlag_ && current != uncertainHash_) {
        cswarning() << kLogPrefix << "change uncertain hash from " << uncertainHash_.to_string() << " to " << current.to_string();
    }
    uncertainHash_ = current;
    if (uncertainLastBlockFlag_ && desired != desiredHash_) {
        cswarning() << kLogPrefix << "change desired hash from " << desiredHash_.to_string() << " to " << desired.to_string();
    }
    desiredHash_ = desired;

    uncertainLastBlockFlag_ = true;
    cslog() << kLogPrefix << "block " << WithDelimiters(uncertainSequence_) << ", hash " << uncertainHash_.to_string()
        << " is uncertain, desired hash " << desiredHash_.to_string();

    /*signal*/ uncertainBlock(uncertainSequence_);
    return true;
}

void BlockChain::updateLastTransactions(const std::vector<std::pair<cs::PublicKey, csdb::TransactionID>>& updates) {
    std::lock_guard l(cacheMutex_);
    walletsCacheUpdater_->updateLastTransactions(updates);
}

/*static*/
csdb::Address BlockChain::getAddressFromKey(const std::string& key) {
    if (key.size() == kPublicKeyLength) {
        csdb::Address res = csdb::Address::from_public_key(key.data());
        return res;
    }
    else {
        csdb::internal::WalletId id = *reinterpret_cast<const csdb::internal::WalletId*>(key.data());
        csdb::Address res = csdb::Address::from_wallet_id(id);
        return res;
    }
}

/*static*/
csdb::Address BlockChain::getAddressFromKey(const cs::Bytes& key) {
    if (key.size() == kPublicKeyLength) {
        csdb::Address res = csdb::Address::from_public_key(key);
        return res;
    }
    else {
        csdb::internal::WalletId id = *reinterpret_cast<const csdb::internal::WalletId*>(key.data());
        csdb::Address res = csdb::Address::from_wallet_id(id);
        return res;
    }
}

/*static*/
uint64_t BlockChain::getBlockTime(const csdb::Pool& block) noexcept {
    if (block.is_valid()) {
        if (block.user_field_ids().count(kFieldTimestamp) > 0) {
            std::string tmp = block.user_field(kFieldTimestamp).value<std::string>();
            try {
                return std::stoull(tmp);
            }
            catch (...) {
                csdebug() << kLogPrefix << "block " << WithDelimiters(block.sequence()) << " contains incorrect timestamp value " << tmp;
            }
        }
    }
    return 0;
}

void BlockChain::removeWalletsInPoolFromCache(const csdb::Pool& pool) {
    try {
        std::lock_guard lock(cacheMutex_);
        const csdb::Pool::NewWallets& newWallets = pool.newWallets();

        for (const auto& newWall : newWallets) {
            csdb::Address newWallAddress;
            if (!pool.getWalletAddress(newWall, newWallAddress)) {
                cserror() << kLogPrefix << "Wrong new wallet data";
                return;
            }
            if (!walletIds_->normal().remove(newWallAddress)) {
                cswarning() << kLogPrefix << "Wallet was not removed " << newWallAddress.to_string();
            }
        }

        for (const auto& it : pool.transactions()) {
            if (cs::SmartContracts::is_deploy(it)) {
                if (!walletIds_->normal().remove(it.target())) {
                    cswarning() << kLogPrefix << "Contract address was not removed: " << it.target().to_string();
                }
            }
        }

    }
    catch (std::exception& e) {
        cserror() << "Exc=" << e.what();
    }
    catch (...) {
        cserror() << "Exc=...";
    }
}

void BlockChain::logBlockInfo(csdb::Pool& pool) {
    const auto& trusted = pool.confidants();
    std::string realTrustedString;
    auto mask = cs::Utils::bitsToMask(pool.numberTrusted(), pool.realTrusted());
    for (auto i : mask) {
        realTrustedString = realTrustedString + "[" + std::to_string(static_cast<int>(i)) + "] ";
    }

    csdebug() << " trusted count " << trusted.size() << ", RealTrusted = " << realTrustedString;
    for (const auto& t : trusted) {
        csdebug() << "\t- " << cs::Utils::byteStreamToHex(t.data(), t.size());
    }
    csdebug() << " transactions count " << pool.transactions_count();
    if (pool.user_field_ids().count(kFieldTimestamp) > 0) {
        csdebug() << " time: " << pool.user_field(kFieldTimestamp).value<std::string>().c_str();
    }
    csdebug() << " previous hash: " << pool.previous_hash().to_string();
    csdebug() << " hash(" << pool.sequence() << "): " << pool.hash().to_string();
    csdebug() << " last storage size: " << getSize();
}

bool BlockChain::finalizeBlock(csdb::Pool& pool, bool isTrusted, cs::PublicKeys lastConfidants) {
    if (!pool.compose()) {
        csmeta(cserror) << kLogPrefix << "Couldn't compose block: " << pool.sequence();
        return false;
    }

    cs::Sequence currentSequence = pool.sequence();
    const auto& confidants = pool.confidants();
    const auto& signatures = pool.signatures();
    const auto& realTrusted = pool.realTrusted();
    if (currentSequence > 1) {
        csdebug() << kLogPrefix << "Finalize: starting confidants validation procedure (#" << currentSequence << "):";

        cs::Bytes trustedToHash;
        cs::ODataStream tth(trustedToHash);
        tth << currentSequence;
        tth << confidants;

        cs::Hash trustedHash = cscrypto::calculateHash(trustedToHash.data(), trustedToHash.size());

        const cs::Signatures& sigs = pool.roundConfirmations();
        const auto& confMask = cs::Utils::bitsToMask(pool.numberConfirmations(), pool.roundConfirmationMask());
        // for debugging only delete->
        csdebug() << kLogPrefix << "Mask size = " << confMask.size() << " for next confidants:";
        for (auto& it : lastConfidants) {
            csdebug() << cs::Utils::byteStreamToHex(it.data(), it.size());
        }
        // <-delete
        if (!BlockChain::isBootstrap(pool) && confMask.size() > 1) {
            if (!NodeUtils::checkGroupSignature(lastConfidants, confMask, sigs, trustedHash)) {
                csdebug() << kLogPrefix << "           The Confidants confirmations are not OK";
                return false;
            }
            else {
                csdebug() << kLogPrefix << "           The Confidants confirmations are OK";
            }
        }
        else {
            // TODO: add SS or bootstrap confidants PKey to the prevConfidants
        }
    }

    if (signatures.empty() && (!isTrusted || pool.sequence() != 0)) {
        csmeta(csdebug) << kLogPrefix << "The pool #" << pool.sequence() << " doesn't contain signatures";
        return false;
    }

    if (signatures.size() < static_cast<size_t>(cs::Utils::maskValue(realTrusted)) && !isTrusted && pool.sequence() != 0) {
        csmeta(csdebug) << kLogPrefix << "The number of signatures is insufficient";
        return false;
    }
    auto mask = cs::Utils::bitsToMask(pool.numberTrusted(), pool.realTrusted());

    // pool signatures check: start
    if (pool.sequence() > 0) {
        //  csmeta(csdebug) << "Pool Hash: " << cs::Utils::byteStreamToHex(pool.hash().to_binary().data(), pool.hash().to_binary().size());
        //  csmeta(csdebug) << "Prev Hash: " << cs::Utils::byteStreamToHex(pool.previous_hash().to_binary().data(), pool.previous_hash().to_binary().size());
        Hash tempHash;
        auto hash = pool.hash().to_binary();
        //csdebug() << "New pool " << pool.sequence() << ": " << cs::Utils::byteStreamToHex(pool.to_binary());
        std::copy(hash.cbegin(), hash.cend(), tempHash.data());
        if (NodeUtils::checkGroupSignature(confidants, mask, signatures, tempHash)) {
            csmeta(csdebug) << kLogPrefix << "The number of signatures is sufficient and all of them are OK";
        }
        else {
            cswarning() << kLogPrefix << "Some of Pool Signatures aren't valid. The pool will not be written to DB. It will be automatically written, when we get proper data";
            return false;
        }
    }
    else {
        csmeta(csdebug) << kLogPrefix << "Genesis block will be written without signatures verification";
    }
    // pool signatures check: end

    if (pool.transactions_count() > 0) {
        const auto block_time = BlockChain::getBlockTime(pool);
        for (auto& t : pool.transactions()) {
            t.set_time(block_time);
        }
    }

    csmeta(csdetails) << kLogPrefix << "last hash: " << pool.hash().to_string();
    return true;
}

bool BlockChain::applyBlockToCaches(const csdb::Pool& pool) {
    if (!walletsCacheUpdater_) {
        cserror() << "apply block to caches: wallets cache updater unitialized";
        return false;
    }

    csdebug() << kLogPrefix << "store block #" << pool.sequence() << " to chain, update wallets ids";
    updateWalletIds(pool, *walletsCacheUpdater_);

    // ATTENTION! Due to undesired side effect trxIndex_ must be updated prior to wallets caches
    // update transactions index
    trxIndex_->update(pool);

    // update wallet caches

    // former updateFromNextBlock(pool) method:
    try {
        std::lock_guard lock(cacheMutex_);
#ifdef CREDITS_TESTNET
        // test-network builds only: fail once on the block named in ./testnet-fail-apply, after the
        // transaction index and the wallet ids took it (ci/testnet/run.sh APPLY_FAIL_AT)
        if (std::ifstream marker("testnet-fail-apply"); marker) {
            cs::Sequence failAt = 0;
            if (marker >> failAt && failAt == pool.sequence()) {
                marker.close();
                std::remove("testnet-fail-apply");
                throw std::runtime_error("test: failure injected while applying block " + std::to_string(failAt));
            }
        }
#endif
        // currently block stores own round confidants, not next round:
        const auto& currentRoundConfidants = pool.confidants();
        walletsCacheUpdater_->loadNextBlock(pool, currentRoundConfidants, *this);

        if (!blockHashes_->onNextBlock(pool)) {
            cslog() << kLogPrefix << "Error updating block hashes storage";
        }

        // update non-empty block storage
        updateNonEmptyBlocks(pool);
        recordSpecialOrders(pool);
    }
    catch (std::exception & e) {
        cserror() << "apply block to caches, exception: " << e.what();
        return false;
    }
    catch (...) {
        cserror() << "apply block to caches, unexpected exception";
        return false;
    }

    pruneStep();

    return true;
}

// A live checkpoint is taken once the block is on disk, before the next block reaches the caches:
// then the caches, lastSequence_, the handlers of storeBlockEvent and the database all hold exactly
// this block, and a quick start from it continues with the next block in the database.
void BlockChain::saveLiveCheckpoint(const csdb::Pool& pool) {
    if (!serializationManPtr_ || !pool.sequence() || cachesTainted_) {
        return;
    }
    const auto& sto = cs::ConfigHolder::instance().config()->getStorageSettings();
    const auto every = sto.checkpointEvery > 0 ? sto.checkpointEvery : kQuickStartSaveCachesInterval;
    const auto now = std::chrono::steady_clock::now();
    const bool byCount = (every > 0 && pool.sequence() % every == 0);
    const bool byTime = (sto.checkpointEveryMinutes > 0
        && now - lastCheckpointWallClock_ >= std::chrono::minutes(sto.checkpointEveryMinutes));
    if (byCount || byTime) {
        trxIndex_->flush();
        // the checkpoint must not get ahead of the blocks on disk (RocksDB writes them asynchronously)
        if (!storage_.flush()) {
            cswarning() << kLogPrefix << "storage flush failed, no checkpoint at " << pool.sequence();
            return;
        }
        cs::CheckpointHead head;
        head.sequence = pool.sequence();
        head.head_hash = pool.hash().to_binary();
        head.prev_hash = pool.previous_hash().to_binary();
        const auto digest = checkpointDigest();
        if (serializationManPtr_->save(pool.sequence(), head, digest)) {
            cslog() << cs::stateDigestLine(pool.sequence(), digest.digest, digest.wallets) << " checkpoint";
            serializationManPtr_->pruneCheckpoints(sto.checkpointKeep);
            emit checkpointSavedEvent(pool.sequence());
            lastCheckpointWallClock_ = now;
            if (byCount) {
                schedulePruning(pool.sequence());
            }
        }
        else {
            cserror() << "Cannot save caches with version " << pool.sequence();
        }
    }
}

bool BlockChain::blockBytes(cs::Sequence sequence, cs::Bytes& out) const {
    std::lock_guard lock(dbLock_);
    return storage_.pool_bytes(sequence, out);
}

cs::Sequence BlockChain::pruneTarget() const {
    std::lock_guard lock(dbLock_);
    return pruneUpTo_;
}

cs::CheckpointDigest BlockChain::checkpointDigest() const {
    cs::CheckpointDigest result;
    const auto& wallets = multiWallets();
    result.digest = wallets.stateDigest();
    result.wallets = wallets.size();
    result.settings = consensusSettingsDigest();
    return result;
}

std::array<uint8_t, 32> BlockChain::consensusSettingsDigest() const {
    cs::Bytes data;
    cs::ODataStream<cs::Bytes> stream(data);
    stream << blockRewardIntegral_ << blockRewardFraction_ << miningCoefficientIntegral_ << miningCoefficientFraction_;
    stream << static_cast<uint8_t>(stakingOn_) << static_cast<uint8_t>(miningOn_) << TimeMinStage1_;
    const auto& pending = pendingConsensusSettings_;
    stream << pending.round << static_cast<uint8_t>(pending.stakingOn) << static_cast<uint8_t>(pending.miningOn);
    stream << pending.blockReward.integral() << pending.blockReward.fraction();
    stream << pending.miningCoefficient.integral() << pending.miningCoefficient.fraction();
    stream << startingDPOS_;
    stream << static_cast<uint32_t>(specialOrders_.size());
    for (const auto& [kind, payload] : specialOrders_) {
        stream << kind << payload;
    }
    const cs::Hash hash = cscrypto::calculateHash(data.data(), data.size());
    std::array<uint8_t, 32> result{};
    std::copy(hash.begin(), hash.end(), result.begin());
    return result;
}

csdb::PoolHash BlockChain::getHashBySequence(cs::Sequence seq) const {
    std::lock_guard lock(dbLock_);

    if (deferredBlock_.sequence() == seq) {
        return deferredBlock_.hash().clone();
    }

    csdb::PoolHash tmp = blockHashes_->find(seq);
    if (!tmp.is_empty()) {
        return tmp;
    }

    return storage_.pool_hash(seq);
}

cs::Sequence BlockChain::getSequenceByHash(const csdb::PoolHash& hash) const {
    std::lock_guard lock(dbLock_);
    
    if (deferredBlock_.hash() == hash) {
        return deferredBlock_.sequence();
    }

    cs::Sequence seq = blockHashes_->find(hash);
    if (seq != kWrongSequence) {
        return seq;
    }

    return storage_.pool_sequence(hash);
}

uint64_t BlockChain::getWalletsCountWithBalance() {
    std::lock_guard lock(cacheMutex_);

    uint64_t count = 0;
    auto proc = [&](const cs::PublicKey&, const WalletData& wallet) {
        constexpr csdb::Amount zero_balance(0);
        if (wallet.balance_ >= zero_balance) {
            count++;
        }
        return true;
    };
    walletsCacheStorage_->iterateOverWallets(proc);
    return count;
}

uint64_t BlockChain::getWalletsCount() const {
    std::lock_guard lock(cacheMutex_);
    return walletsCacheStorage_->getCount();
}

void BlockChain::getTransactions(Transactions& transactions, csdb::Address address, uint64_t offset, uint64_t limit) {
    for (auto trIt = cs::TransactionsIterator(*this, address); trIt.isValid(); trIt.next()) {
        if (offset > 0) {
            --offset;
            continue;
        }

        transactions.push_back(*trIt);
        transactions.back().set_time(BlockChain::getBlockTime(trIt.getPool()));

        if (--limit == 0)
            break;
    }
}

void BlockChain::getAccountRegTime(uint64_t& aTime, csdb::Address address) {
    const cs::Sequence firstBlock = 1U;
    for (auto trIt = cs::TransactionsIterator(*this, address); trIt.isValid(); trIt.next()) {
        aTime=BlockChain::getBlockTime(trIt.getPool());
    }
    if (aTime == 0) {
        aTime = getBlockTime(loadBlock(firstBlock));
    }
}

void BlockChain::getTransactionsUntill(Transactions& transactions, csdb::Address address, csdb::TransactionID id, uint16_t flagg) {
    for (auto trIt = cs::TransactionsIterator(*this, address); trIt.isValid(); trIt.next()) {
        if (id.pool_seq() + 1 > cs::Conveyer::instance().currentRoundNumber() 
            && id.pool_seq() > trIt->id().pool_seq()) {
            break;
        }
        if (id.pool_seq() < trIt->id().pool_seq() || (id.pool_seq() == trIt->id().pool_seq() && id.index() < trIt->id().index())) {
            if (flagg == 1) {
                bool match = false;
                if (trIt->target().is_public_key())
                {
                    if (trIt->target().public_key() == address.public_key()) {
                        match = true;
                    }
                }
                if (trIt->target().is_wallet_id())
                {
                    csdb::Address pKey;
                    findAddrByWalletId(trIt->target().wallet_id(), pKey);
                    if (pKey.public_key() == address.public_key()) {
                        match = true;
                    }
                }
                if(match)
                {
                    transactions.push_back(*trIt);
                    transactions.back().set_time(getBlockTime(trIt.getPool()));
                }
            }
            if (flagg ==2){
                bool match = false;
                if (trIt->source().is_public_key())
                {
                    if (trIt->source().public_key() == address.public_key()) {
                        match = true;
                    }
                }
                if (trIt->source().is_wallet_id())
                {
                    csdb::Address pKey;
                    findAddrByWalletId(trIt->source().wallet_id(), pKey);
                    if (pKey.public_key() == address.public_key()) {
                        match = true;
                    }
                }
                if (match)
                {
                    transactions.push_back(*trIt);
                    transactions.back().set_time(getBlockTime(trIt.getPool()));
                }
            }

            if (flagg == 3) {
                transactions.push_back(*trIt);
                transactions.back().set_time(getBlockTime(trIt.getPool()));
            }
        }
        //if (--limit == 0)
        //    break;
    }
}

bool BlockChain::updateWalletIds(const csdb::Pool& pool, WalletsCache::Updater& proc) {
    try {
        std::lock_guard lock(cacheMutex_);

        const csdb::Pool::NewWallets& newWallets = pool.newWallets();
        for (const auto& newWall : newWallets) {
            csdb::Address newWallAddress;
            if (!pool.getWalletAddress(newWall, newWallAddress)) {
                cserror() << kLogPrefix << "Wrong new wallet data";
                return false;
            }

            if (!insertNewWalletId(newWallAddress, newWall.walletId_, proc)) {
                cserror() << kLogPrefix << "Wallet was already added as new";
            }
        }
    }
    catch (std::exception& e) {
        cserror() << "Exc=" << e.what();
        return false;
    }
    catch (...) {
        cserror() << "Exc=...";
        return false;
    }

    return true;
}

bool BlockChain::insertNewWalletId(const csdb::Address& newWallAddress, WalletId newWalletId, WalletsCache::Updater&) {
    if (!walletIds_->normal().insert(newWallAddress, newWalletId)) {
        cserror() << kLogPrefix << "Cannot add new wallet";
        return false;
    }

    return true;
}

bool BlockChain::addNewWalletsToPool(csdb::Pool& pool) {
    csdebug() << kLogPrefix << "store block #" << pool.sequence() << " add new wallets to pool";

    csdb::Pool::NewWallets* newWallets = pool.newWallets();

    if (!newWallets) {
        cserror() << kLogPrefix << "Pool is read-only";
        return false;
    }

    newWallets->clear();

    std::map<csdb::Address, std::pair<WalletId, csdb::Pool::NewWalletInfo::AddressId>> addrsAndIds;

    csdb::Pool::Transactions& transactions = pool.transactions();
    for (size_t idx = 0; idx < transactions.size(); ++idx) {
        addrsAndIds[transactions[idx].source()].second = {idx, csdb::Pool::NewWalletInfo::AddressType::AddressIsSource};
        addrsAndIds[transactions[idx].target()].second = {idx, csdb::Pool::NewWalletInfo::AddressType::AddressIsTarget};
    }

    const auto& confidants = pool.confidants();
    size_t confWalletsIndexStart = transactions.size();
    for (size_t i = 0; i < confidants.size(); ++i) {
        addrsAndIds[csdb::Address::from_public_key(confidants[i])].second = {confWalletsIndexStart + i, csdb::Pool::NewWalletInfo::AddressType::AddressIsTarget};
    }

    addrsAndIds.erase(genesisAddress_);

    {
        std::lock_guard lock(cacheMutex_);
        walletIds_->normal().fillIds(addrsAndIds);
    }

    for (auto& addrAndId : addrsAndIds) {
        if (!addrAndId.first.is_public_key() || addrAndId.second.first == WalletsIds::kWrongWalletId || addrAndId.first == genesisAddress_) {
            continue;
        }
        newWallets->emplace_back(csdb::Pool::NewWalletInfo{addrAndId.second.second, addrAndId.second.first});
    }
    return true;
}

bool BlockChain::saveDeferredBlock() {
    try {
        return deferredBlock_.save();
    }
    catch (const std::exception& e) {
        // the storage can throw only when its engine is unusable until a restart (a BerkeleyDB
        // environment that needs recovery): stop, the next start recovers it and reads the blocks again
        cserror() << kLogPrefix << "block #" << deferredBlock_.sequence() << " cannot be stored, the database must be "
                  << "recovered: " << e.what() << "; stopping the node";
        Node::stopOnError();
        return false;
    }
}

void BlockChain::tryFlushDeferredBlock() {
    cs::Lock lock(dbLock_);
    if (deferredBlock_.is_valid() && deferredBlock_.is_read_only()) {
        Hash tempHash;
        auto hash = deferredBlock_.hash().to_binary();
        std::copy(hash.cbegin(), hash.cend(), tempHash.data());
        auto mask = cs::Utils::bitsToMask(deferredBlock_.numberTrusted(), deferredBlock_.realTrusted());
        if (NodeUtils::checkGroupSignature(deferredBlock_.confidants(), mask, deferredBlock_.signatures(), tempHash)) {
            deferredBlock_.set_storage(storage_);
            if (saveDeferredBlock()) {
                csdebug() << kLogPrefix << "block #" << WithDelimiters(deferredBlock_.sequence()) << " is flushed to DB";
                deferredBlock_ = csdb::Pool{};
            }
            else {
                cserror() << kLogPrefix << "Failed to flush block #" << WithDelimiters(deferredBlock_.sequence()) << " to DB";
            }
        }
    }
}

void BlockChain::close() {
    if (!storage_.isOpen()) {
        // never opened (a node stopped in its bootstrap mode, before init): no block to flush and no
        // state to save as a checkpoint
        stop_ = true;
        if (blockHashes_) {
            blockHashes_->close();
        }
        trxIndex_->close();
        return;
    }
    stop_ = true;
    tryFlushDeferredBlock();

    cs::CheckpointHead headInfo;
    if (serializationManPtr_) {
        const auto topSeq = getLastSeq();
        auto headHash = getHashBySequence(topSeq);
        if (!headHash.is_empty()) {
            headInfo.sequence = topSeq;
            headInfo.head_hash = headHash.to_binary();
            if (topSeq > 0) {
                auto prevHash = getHashBySequence(topSeq - 1);
                if (!prevHash.is_empty()) headInfo.prev_hash = prevHash.to_binary();
            }
        }
    }

    cs::Lock lock(dbLock_);
    // the caches hold the head block: they may only become a checkpoint if every block up to it is in
    // the database. Not so when the deferred block could not be flushed, or when blocks still wait for
    // a database that refuses writes (RocksDB with a full disk)
    const bool blocksOnDisk = !deferredBlock_.is_valid() && storage_.flush();
    storage_.close();
    cs::Connector::disconnect(&storage_.readBlockEvent(), this, &BlockChain::onReadFromDB);
    blockHashes_->close();
    trxIndex_->close();

    if (!serializationManPtr_) {
        csinfo() << "Blockchain: no serialization manager provided to save caches for QUICK START.";
        return;
    }

    if (cachesTainted_) {
        cswarning() << "Blockchain: the caches failed to apply a block, no caches saved for QUICK START.";
        return;
    }

    if (!blocksOnDisk) {
        cswarning() << "Blockchain: block " << headInfo.sequence << " is not in the database, no caches saved for QUICK START; "
                    << "the next start continues from an earlier checkpoint";
        return;
    }

    csinfo() << "Blockchain: try to save caches for QUICK START.";

    const auto digest = checkpointDigest();
    if (serializationManPtr_->save(0, headInfo, digest)) {
      csinfo() << "Blockchain: caches for QUICK START saved successfully.";
      cslog() << cs::stateDigestLine(headInfo.sequence, digest.digest, digest.wallets) << " checkpoint";
    }
    else {
      csinfo() << "~Blockchain: couldn't save caches for QUICK START.";
    }
}

bool BlockChain::getTransaction(const csdb::Address& addr, const int64_t& innerId, csdb::Transaction& result) const {
    for (auto it = cs::TransactionsIterator(*this, addr); it.isValid(); it.next()) {
        if (it->innerID() == innerId) {
            result = *it;
            return true;
        }
    }
    return false;
}

bool BlockChain::updateContractData(const csdb::Address& abs_addr, const cs::Bytes& data) const {
    cs::Lock lock(dbLock_);
    return storage_.update_contract_data(abs_addr, data);
}

bool BlockChain::getContractData(const csdb::Address& abs_addr, cs::Bytes& data) const {
    cs::Lock lock(dbLock_);
    return storage_.get_contract_data(abs_addr, data);
}

void BlockChain::createCachesPath() {
    fs::path dbPath(cachesPath);
    boost::system::error_code code;
    const auto res = fs::is_directory(dbPath, code);

    if (!res) {
        fs::create_directory(dbPath);
    }
}

bool BlockChain::findWalletData(const csdb::Address& address, WalletData& wallData, WalletId& id) const {
    if (address.is_wallet_id()) {
        id = address.wallet_id();
        return findWalletData(address.wallet_id(), wallData);
    }

    std::lock_guard lock(cacheMutex_);

    if (!walletIds_->normal().find(address, id)) {
        return false;
    }

    return findWalletData_Unsafe(id, wallData);
}

bool BlockChain::findWalletData(const csdb::Address& address, WalletData& wallData) const {
    if (address.is_wallet_id()) {
        return findWalletData(address.wallet_id(), wallData);
    }

    std::lock_guard lock(cacheMutex_);

    auto wallDataPtr = walletsCacheUpdater_->findWallet(address.public_key());
    if (wallDataPtr) {
        wallData = *wallDataPtr;
        return true;
    }
    return false;
}

bool BlockChain::findWalletData(WalletId id, WalletData& wallData) const {
    std::lock_guard lock(cacheMutex_);
    return findWalletData_Unsafe(id, wallData);
}

double BlockChain::getStakingCoefficient(StakingCoefficient coeff) {
    switch (coeff) {
    case StakingCoefficient::ThreeMonth:
        return 0.25;
    case StakingCoefficient::SixMonth:
        return 0.5;
    case StakingCoefficient::NineMonth:
        return 0.75;
    case StakingCoefficient::Anni:
        return 1;
    default:
        return 0.1;
    }
}

bool BlockChain::findWalletData_Unsafe(WalletId id, WalletData& wallData) const {
    auto pubKey = getAddressByType(csdb::Address::from_wallet_id(id), AddressType::PublicKey);
    auto wallDataPtr = walletsCacheUpdater_->findWallet(pubKey.public_key());

    if (wallDataPtr) {
        wallData = *wallDataPtr;
        return true;
    }

    return false;
}

bool BlockChain::findWalletId(const WalletAddress& address, WalletId& id) const {
    if (address.is_wallet_id()) {
        id = address.wallet_id();
        return true;
    }
    else if (address.is_public_key()) {
        std::lock_guard lock(cacheMutex_);
        return walletIds_->normal().find(address, id);
    }

    cserror() << kLogPrefix << "Wrong address";
    return false;
}

bool BlockChain::findAddrByWalletId(const WalletId id, csdb::Address& addr) const {
    if (!walletIds_->normal().findaddr(id, addr)) {
        return false;
    }

    return true;
}

bool BlockChain::checkForConsistency(csdb::Pool& pool, bool isNew) {
    if (pool.sequence() == 0) {
        return true;
    }
    if (pool.confidants().size() < pool.signatures().size()) {
        return false;
    }
    if (cs::Utils::maskValue(pool.realTrusted()) != pool.signatures().size()) {
        return false;
    }
    csdb::Pool tmp = pool.clone();
    if (isNew && !tmp.compose()) {
        csinfo() << kLogPrefix << "Check for consistency: can't compose block";
        return false;
    }

    cs::Bytes checking = tmp.to_binary();
    csdb::Pool tmpCopy = csdb::Pool::from_binary(std::move(checking));
    if (tmpCopy.sequence() == 0) {
        csinfo() << kLogPrefix << "Check for consistency: Failed to create correct binary representation of block #" << pool.sequence();
        return false;
    }

    if (isNew && tmpCopy.previous_hash() != getLastHash()) {
        csinfo() << kLogPrefix << "Check for consistency: block hash in pool #" << pool.sequence() << " doesn't correspond to the last one";
        return false;
    }
    if (!isNew && tmpCopy.previous_hash() != loadBlock(tmpCopy.sequence() - 1ULL).hash()) {
        csinfo() << kLogPrefix << "Check for consistency: block hash in pool #" << pool.sequence() << " doesn't correspond to the last one";
        return false;
    }

    return true;

}

std::string  BlockChain::printWalletCaches() {
    std::string res;
    csdb::Amount totalCheck{ 0 };
    res += ":\nLast block: " + std::to_string(lastSequence_) + "\n#.     Public Key:                                                    Balance:                    Delegated:  TrxsCount: LastTrxId:  TrxID: Heap:\n";
    int counter = 0;
    iterateOverWallets([&res, &counter, &totalCheck](const cs::PublicKey& addr, const cs::WalletsCache::WalletData& wd) {
        ++counter;
        res += std::to_string(counter) + ". " + cs::Utils::byteStreamToHex(addr.data(), addr.size()) + "   ";
        auto am = wd.balance_.to_string();
        totalCheck += wd.balance_ + wd.delegated_;
        res += am;
        for (size_t k = am.size(); k < 28; ++k) { // 28 positions are covered with " " to align digits
            res += " ";
        }
        auto deleg = wd.delegated_.to_string();
        res += deleg;
        //res += std::to_string(wd.transNum_) + "   ";
        //res += (wd.trxTail_.getLastTransactionId() > 1'000'000'000 ? "No" : std::to_string(wd.trxTail_.getLastTransactionId())) + "   ";
        //res += (wd.lastTransaction_.pool_seq() > 1'000'000'000 ? "No" : std::to_string(wd.lastTransaction_.pool_seq())) + "." + std::to_string(wd.lastTransaction_.index()) + "  ";
        //res += wd.trxTail_.printHeap();
        res += "\n";

        if (wd.delegateSources_ && !wd.delegateSources_->empty()) {
            int delCounter = 0;
            res += "    Delegate Sources(" + std::to_string(wd.delegateSources_->size()) + "):" + "\n";
            for (auto& it : *wd.delegateSources_) {
                ++delCounter;
                res += "        " + std::to_string(counter) + "." + std::to_string(delCounter) + " " + cs::Utils::byteStreamToHex(it.first.data(), it.first.size());
                int cnt = 0;
                for (auto& itt : it.second) {
                    if (cnt > 0) {
                        res += "                                                                            ";
                    }
                    res += "                      " + itt.amount.to_string() + "      " + std::to_string(itt.time) + "\n";
                    ++cnt;
                }
            }
        }
        if (wd.delegateTargets_ && !wd.delegateTargets_->empty()) {
            int delCounter = 0;
            res += "    Delegate Targets(" + std::to_string(wd.delegateTargets_->size()) + "):" + "\n";
            for (auto& it : *wd.delegateTargets_) {
                ++delCounter;
                res += "        " + std::to_string(counter) + "." + std::to_string(delCounter) + " " + cs::Utils::byteStreamToHex(it.first.data(), it.first.size());
                int cnt = 0;
                for (auto& itt : it.second) {
                    if (cnt > 0) {
                        res += "                                                                            ";
                    }
                    res += "                      " + itt.amount.to_string() + "      " + std::to_string(itt.time) + "\n";
                    ++cnt;
                }
            }
        }
        return true;

    });
    res += "---------------------------------------------------------\n";
    res += "Total: " + totalCheck.to_string();
    //csdebug() << res;
    return res;
}

std::optional<csdb::Pool> BlockChain::recordBlock(csdb::Pool& pool, bool isTrusted) {
    const auto last_seq = getLastSeq();
    const auto pool_seq = pool.sequence();

    csdebug() << kLogPrefix << "finish & store block #" << pool_seq << " to chain";

    if (cachesTainted_) {
        cserror() << kLogPrefix << "cannot record block #" << pool_seq << ": the caches failed to apply a block, the node stops";
        return std::nullopt;
    }

    if (last_seq + 1 != pool_seq) {
        cserror() << kLogPrefix << "cannot record block #" << pool_seq << " to chain, last sequence " << last_seq;
        return std::nullopt;
    }

    pool.set_previous_hash(getLastHash());
    if (!checkForConsistency(pool, true)) {
        csdebug() << kLogPrefix << "Pool #" << pool_seq << " failed the consistency check";
        return std::nullopt;
    }
    if (!checkForConsistency(deferredBlock_, false)) {
        csdebug() << kLogPrefix << "Pool #" << deferredBlock_.sequence() << " failed the consistency check";
        //emit stopNode(true);
        return std::nullopt;
    }

    constexpr cs::Sequence NoSequence = std::numeric_limits<cs::Sequence>::max();
    cs::Sequence flushed_block_seq = NoSequence;
    csdb::Pool flushedBlock;

    //if the block is not applied here, but the deferred block is already saved 
//we have situation when we try to save the deferred block anther time
//the pool counter was not incremented and we have to save this block again
    cs::PublicKeys lastConfidants;
    if (pool_seq > 1) {

        cs::Lock lock(dbLock_);

        if (deferredBlock_.sequence() + 1 == pool_seq) {
            lastConfidants = deferredBlock_.confidants();
        }
        else {
            lastConfidants = loadBlock(pool_seq - 1).confidants();
        }
    }

    if (!finalizeBlock(pool, isTrusted, lastConfidants)) {
        // an invalid pool has no hash: do not let hash() compute one from its empty binary
        const auto finalizeHash = pool.is_valid() ? pool.hash().to_binary() : cs::Bytes{};
        const auto finalizePrev = pool.previous_hash().to_binary();
        cswarning() << kLogPrefix << "the signatures of the block are insufficient or incorrect: #" << pool.sequence()
            << " hash " << (finalizeHash.empty() ? std::string("-") : cs::Utils::byteStreamToHex(finalizeHash.data(), finalizeHash.size()))
            << " prev " << (finalizePrev.empty() ? std::string("-") : cs::Utils::byteStreamToHex(finalizePrev.data(), finalizePrev.size()));
        setBlocksToBeRemoved(1U);
        return std::nullopt;
    }
    csdebug() << kLogPrefix << "The block is correct";

    // The deferred block goes to disk before this block changes the caches: if it cannot be saved
    // (e.g. the disk is full) the block is offered again later, and had the caches already taken it,
    // it would be applied to them a second time and the balances would diverge from the network.
    {
        cs::Lock lock(dbLock_);

        if (deferredBlock_.is_valid()) {

            deferredBlock_.set_storage(storage_);

            if (saveDeferredBlock()) {
                flushed_block_seq = deferredBlock_.sequence();
                if (uuid_ == 0 && flushed_block_seq == 1) {
                    uuid_ = uuidFromBlock(deferredBlock_);
                    csdebug() << kLogPrefix << "UUID = " << uuid_;
                }
                // on disk now: no longer deferred, so that it is never offered to the storage again
                // (a failure below would otherwise leave it "deferred" and every later save would be
                // refused as already present). Loads and the last hash now come from the storage.
                flushedBlock = deferredBlock_;
                deferredBlock_ = csdb::Pool{};
            }
            else {
                csmeta(cserror) << kLogPrefix << "Couldn't save block: " << deferredBlock_.sequence();
                return std::nullopt;
            }
        }
    }

    if (flushed_block_seq != NoSequence) {
        saveLiveCheckpoint(flushedBlock);
    }

    if (!applyBlockToCaches(pool)) {
        // the transaction index and the wallet ids already took the block and the wallet caches may
        // hold part of it: applying it again would count it twice. Stop, saving no checkpoint from
        // these caches; the next start quick-starts from the last good one and reads the blocks after it.
        cachesTainted_ = true;
        cserror() << kLogPrefix << "block #" << pool_seq << " failed to apply to the caches: stopping the node without "
                  << "saving a checkpoint; the next start reads the blocks again from the last checkpoint";
        Node::stopOnError();
        return std::nullopt;
    }
    //========================================

    if (flushed_block_seq != NoSequence) {
        csdebug() << "---------------------------- Flush block #" << flushed_block_seq << " to disk ---------------------------";
        csdebug() << "signatures amount = " << flushedBlock.signatures().size() << ", smartSignatures amount = " << flushedBlock.smartSignatures().size()
                  << ", see block info above";
        csdebug() << "----------------------------------------------------------------------------------";
    }


    {
        cs::Lock lock(dbLock_);

        deferredBlock_ = pool;
        pool = deferredBlock_.clone();
        lastSequence_ = deferredBlock_.sequence();
    }

    // forward progress: ends the rollback episode (and FORK HELD) once the head is above its reference,
    // and settles the branch approved with --resolve-fork
    onHeadAdvanced();
    checkApprovedBranch();

    //csdetails() << kLogPrefix << "Pool #" << deferredBlock_.sequence() << ": " << cs::Utils::byteStreamToHex(deferredBlock_.to_binary().data(), deferredBlock_.to_binary().size());
    emit storeBlockEvent(pool);
    if constexpr (false && (pool.transactions_count() > 0 || pool.sequence() % 10 == 0)) {//log code
        std::string res = printWalletCaches() + "\nTransactions: \n";
        csdb::Amount r_cost{ 0 };
        for (auto it : pool.transactions()) {
            res += it.id().to_string() + " " + it.source().to_string() + " -> " + it.target().to_string() + " : " + it.amount().to_string() 
                + ", Counted fee: " + std::to_string(it.counted_fee().to_double()) + ", Max fee: " + std::to_string(it.max_fee().to_double()) + "\n";
            r_cost += it.counted_fee().to_double();
        }
        res += "Round cost: " + pool.roundCost().to_string() + " Counted Round cost: " + r_cost.to_string();
        csdebug() << res;
    }

    // log cached block
    csdebug() << "----------------------- Defer block #" << pool.sequence() << " until next round ----------------------";
    logBlockInfo(pool);
    csdebug() << "----------------------------------- " << pool.sequence() << " --------------------------------------";

    return std::make_optional(pool);
}

bool BlockChain::updateLastBlock(cs::RoundPackage& rPackage) {
    return updateLastBlock(rPackage, deferredBlock_);
}

/*static*/
csdb::Pool BlockChain::blockFromPackageMeta(const csdb::Pool& from, const cs::PoolMetaInfo& meta) {
    // the writer's block: this node's content (transactions, confidants, new wallets, confirmations,
    // round cost, smart signatures, the user fields such as the bootstrap flag) with the package's
    // real trusted set, timestamp and reward, which are what differ between the two blocks
    csdb::Pool tmpPool;
    tmpPool.set_sequence(from.sequence());
    tmpPool.set_previous_hash(from.previous_hash());
    tmpPool.add_real_trusted(cs::Utils::maskToBits(meta.realTrustedMask));
    tmpPool.add_number_trusted(static_cast<uint8_t>(meta.realTrustedMask.size()));
    tmpPool.setRoundCost(from.roundCost());
    tmpPool.set_confidants(from.confidants());
    for (auto& it : from.transactions()) {
        tmpPool.add_transaction(it);
    }
    for (auto id : from.user_field_ids()) {
        if (id != kFieldTimestamp && id != kFieldBlockReward) {
            tmpPool.add_user_field(id, from.user_field(id));
        }
    }
    BlockChain::setTimestamp(tmpPool, meta.timestamp);
    if (!meta.reward.empty()) {
        tmpPool.add_user_field(kFieldBlockReward, meta.reward);
    }
    for (auto& it : from.smartSignatures()) {
        tmpPool.add_smart_signature(it);
    }
    csdb::Pool::NewWallets* newWallets = tmpPool.newWallets();
    if (!newWallets) {
        return csdb::Pool{};
    }
    for (auto it : from.newWallets()) {
        newWallets->push_back(it);
    }
    if (meta.sequenceNumber > 1) {
        tmpPool.add_number_confirmations(from.numberConfirmations());
        tmpPool.add_confirmation_mask(from.roundConfirmationMask());
        tmpPool.add_round_confirmations(from.roundConfirmations());
    }
    return tmpPool;
}

bool BlockChain::packageBlockVerifies(const cs::RoundPackage& rPackage) const {
    csdb::Pool own;
    {
        std::lock_guard lock(dbLock_);
        if (!deferredBlock_.is_valid() || deferredBlock_.sequence() != rPackage.poolMetaInfo().sequenceNumber) {
            return false;
        }
        own = deferredBlock_.clone();
    }
    // the writer's block as updateLastBlock would build it, signed by the package's signers, checked
    // against this node's own confidants of the round
    csdb::Pool candidate = blockFromPackageMeta(own, rPackage.poolMetaInfo());
    if (!candidate.is_valid()) {
        return false;
    }
    auto signatures = rPackage.poolSignatures();
    candidate.set_signatures(signatures);
    if (!candidate.compose()) {
        return false;
    }
    Hash hash;
    const auto bytes = candidate.hash().to_binary();
    if (bytes.size() != hash.size()) {
        return false;
    }
    std::copy(bytes.cbegin(), bytes.cend(), hash.data());
    return NodeUtils::checkGroupSignature(candidate.confidants(), rPackage.poolMetaInfo().realTrustedMask, rPackage.poolSignatures(), hash);
}

void BlockChain::allowTakeover(cs::Sequence sequence) {
    takeoverAllowed_ = sequence;
}

bool BlockChain::hasDeferredBlock(cs::Sequence sequence) const {
    std::lock_guard lock(dbLock_);
    return deferredBlock_.is_valid() && deferredBlock_.sequence() == sequence;
}

bool BlockChain::updateLastBlock(cs::RoundPackage& rPackage, const csdb::Pool& poolFrom) {
    csdebug() << kLogPrefix << "Starting update last block: check ...";
    if (poolFrom.is_read_only()) {
        csdebug() << kLogPrefix << "Deferred block is read_only, be carefull";
    }

    const auto& meta = rPackage.poolMetaInfo();
    if (!poolFrom.is_valid() || poolFrom.sequence() != meta.sequenceNumber) {
        csdebug() << kLogPrefix << "Deferred block sequence " << poolFrom.sequence() << " doesn't equal to that in the roundPackage " << meta.sequenceNumber << ", can't update it";
        return false;
    }
    const bool samePrevious = poolFrom.previous_hash() == meta.previousHash;
    if (poolFrom.signatures().size() >= rPackage.poolSignatures().size()) {
        if (!samePrevious || poolFrom.realTrusted() == cs::Utils::maskToBits(meta.realTrustedMask)) {
            csdebug() << kLogPrefix << "Deferred block has more or the same amount Signatures, than received roundPackage, can't update it";
            return true;
        }
        // The same block with another set of real trusted is another block (a stage-3 retry race):
        // the round goes on with the writer's. Official behaviour keeps the own block for good, and the
        // node no longer matches the next rounds' hashes. Take the writer's when a majority of the
        // round's trusted signed it and the others could not form a round on their own
        const cs::Bytes own = cs::Utils::bitsToMask(poolFrom.numberTrusted(), poolFrom.realTrusted());
        const auto verdict = cs::lastBlockVerdict(own, meta.realTrustedMask, Consensus::MinTrustedNodes);
        if (verdict != cs::LastBlockVerdict::Take) {
            cswarning() << kLogPrefix << "block #" << poolFrom.sequence() << " differs from the round package's: real trusted "
                        << cs::TrustedMask::toString(meta.realTrustedMask) << " there, " << poolFrom.signatures().size() << " of " << own.size()
                        << " signed here (" << cs::toString(verdict) << "), this node keeps its own (fork)";
            return true;
        }
        // only once the node adopted the writer's package for this round (Node::getRoundTable): a sync
        // reaches this point before that decision, and must not swap the block for a package it drops
        if (takeoverAllowed_.load() != poolFrom.sequence()) {
            csdebug() << kLogPrefix << "block #" << poolFrom.sequence() << ": the writer's block waits for the round package decision";
            return true;
        }
        takeoverAllowed_ = cs::kWrongSequence;
        cslog() << kLogPrefix << "block #" << poolFrom.sequence() << ": the round package carries another block of this sequence, real trusted "
                << cs::TrustedMask::toString(meta.realTrustedMask) << " there against " << poolFrom.signatures().size() << " of " << own.size()
                << " here, " << rPackage.poolSignatures().size() << " of " << own.size() << " signatures: taking the writer's block";
    }
    else if (!samePrevious) {
        csdebug() << kLogPrefix << "Deferred block PREVIOUS HASH doesn't equal to that in the roundPackage, can't update it";
        return false;
    }
    csdebug() << kLogPrefix << "Ok";

    csdb::Pool tmpPool = blockFromPackageMeta(poolFrom, meta);
    if (!tmpPool.is_valid()) {
        csdebug() << kLogPrefix << "newPool is read-only";
        return false;
    }
    csdebug() << kLogPrefix << "new mask set to deferred block: " << cs::TrustedMask::toString(meta.realTrustedMask);
    if (!deferredBlockExchange(rPackage, tmpPool)) {
        if (poolFrom.signatures().size() >= rPackage.poolSignatures().size()) {
            cswarning() << kLogPrefix << "block #" << poolFrom.sequence() << ": could not take the writer's block, this node keeps its own (fork)";
            return true;
        }
        return false;
    }
    return true;
}

/*static*/
void BlockChain::setTimestamp(csdb::Pool& block, const std::string& timestamp) {
    block.add_user_field(BlockChain::kFieldTimestamp, timestamp);
}

// user field "kFieldServiceInfo": [0] - info version, [1] - block flag, == 1 if boostrap block

/*static*/
void BlockChain::setBootstrap(csdb::Pool& block, bool is_bootstrap) {
    if (is_bootstrap) {
        std::string info;
        if (block.user_field_ids().count(BlockChain::kFieldServiceInfo) > 0) {
            info = block.user_field(BlockChain::kFieldServiceInfo).value<std::string>();
        }
        if (info.size() >= 2) {
            if (info[1] == '\001') {
                // already set
                csdetails() << "BlockChain: block #" << block.sequence() << " bootstrap flag has already set";
                return;
            }
        }
        else {
            info.resize(2);
        }
        info[1] = '\001'; // boostrap block
        block.add_user_field(BlockChain::kFieldServiceInfo, info);
        csdebug() << "BlockChain: set block #" << block.sequence() << " bootstrap flag";
    }
    else {
        // clear bootstrap flag if set, otherwise ignore
        if (block.user_field_ids().count(BlockChain::kFieldServiceInfo) > 0) {
            std::string info = block.user_field(BlockChain::kFieldServiceInfo).value<std::string>();
            if (info.size() >= 2) {
                if (info[1] == '\000') {
                    // already unset
                    csdetails() << "BlockChain: block #" << block.sequence() << " bootstrap flag has already unset";
                    return;
                }
                info[1] = '\000'; // non-boostrap block
                block.add_user_field(BlockChain::kFieldServiceInfo, info);
                csdebug() << "BlockChain: clear block #" << block.sequence() << " bootstrap flag";
            }
            else {
                cserror() << "BlockChain: unable to parse block service info, incompatible version";
            }
        }
    }
}

/*static*/
bool BlockChain::isBootstrap(const csdb::Pool& block) {
    if (block.user_field_ids().count(BlockChain::kFieldServiceInfo) > 0) {
        std::string s = block.user_field(BlockChain::kFieldServiceInfo).value<std::string>();
        if (s.size() >= 2 && s[0] == 0) {
            return s[1] == 1;
        }
        else {
            csdebug() << "BlockChain: unable to parse block service info, incompatible version";
        }
    }
    return false;
}

bool BlockChain::deferredBlockExchange(cs::RoundPackage& rPackage, const csdb::Pool& newPool) {

    // final compose and test:
    csdb::Pool tmp_clone = newPool.clone();
    auto tmp = rPackage.poolSignatures();
    tmp_clone.set_signatures(tmp);
    tmp_clone.compose();
    Hash tempHash;
    auto hash = tmp_clone.hash();
    auto bytes = hash.to_binary();
    std::copy(bytes.cbegin(), bytes.cend(), tempHash.data());
    // the signers are checked against this node's own confidants of the round (tmp_clone carries
    // the deferred block's confidants), never against a list the package brings
    if (NodeUtils::checkGroupSignature(tmp_clone.confidants(), rPackage.poolMetaInfo().realTrustedMask, rPackage.poolSignatures(), tempHash)) {
        csmeta(csdebug) << kLogPrefix << "The number of signatures is sufficient and all of them are OK!";
        // not isNew: getLastHash() is the deferred block's own hash, of this very sequence, so the
        // official check here could never pass; the previous block is the one on disk
        if (!checkForConsistency(tmp_clone, false)) {
            csdebug() << kLogPrefix << "Replace the deferred block #" << tmp_clone.sequence() << ": consistency check failed";
            return false;
        }
    }
    else {
        cswarning() << kLogPrefix << "Some of Pool Signatures aren't valid. The pool will not be written to DB. It will be automatically written, when we get proper data";
        return false;
    }

    csdb::Pool replaced;
    {
        std::lock_guard lock(dbLock_);
        if (!deferredBlock_.is_valid() || deferredBlock_.sequence() != tmp_clone.sequence()) {
            csdebug() << kLogPrefix << "Replace the deferred block #" << tmp_clone.sequence() << ": it is no longer deferred";
            return false;
        }
        replaced = deferredBlock_;
    }
    // The block was applied to the caches when it was deferred: fees and the block reward went to its
    // real trusted, so move them to the new set (the undo/redo the uncertain block uses). Under
    // cacheMutex_ only, as applyBlockToCaches: the cache update may read the storage (dbLock_), so the
    // two locks are never taken in the other order
    auto moveCaches = [this](const csdb::Pool& from, const csdb::Pool& to) {
        try {
            std::lock_guard cacheLock(cacheMutex_);
            walletsCacheUpdater_->loadNextBlock(from, from.confidants(), *this, true);
            walletsCacheUpdater_->loadNextBlock(to, to.confidants(), *this, false);
            return true;
        }
        catch (const std::exception& e) {
            // the caches may hold part of the move: no checkpoint from them, stop
            cachesTainted_ = true;
            cserror() << kLogPrefix << "block #" << to.sequence() << ": moving fees and reward to the new real trusted failed ("
                      << e.what() << "), stopping the node without saving a checkpoint";
            Node::stopOnError();
            return false;
        }
    };
    if (!moveCaches(replaced, tmp_clone)) {
        return false;
    }
    bool swapped = false;
    {
        // a stop flushes the deferred block from another thread (tryFlushDeferredBlock): only swap the
        // very block whose caches were moved
        std::lock_guard lock(dbLock_);
        if (deferredBlock_.is_valid() && deferredBlock_.hash() == replaced.hash()) {
            deferredBlock_ = tmp_clone;
            this->blockHashes_->update(deferredBlock_);
            swapped = true;
        }
    }
    if (!swapped) {
        csdebug() << kLogPrefix << "Replace the deferred block #" << tmp_clone.sequence() << ": it was stored meanwhile, the caches go back";
        moveCaches(tmp_clone, replaced);
        return false;
    }
    cslog() << kLogPrefix << "block #" << tmp_clone.sequence() << " replaced: real trusted " << cs::TrustedMask::toString(rPackage.poolMetaInfo().realTrustedMask)
            << ", " << tmp_clone.signatures().size() << " signatures, hash " << replaced.hash().to_string() << " -> " << tmp_clone.hash().to_string();
    emit lastBlockReplacedEvent(tmp_clone);
    return true;
}

bool BlockChain::isSpecial(const csdb::Transaction& t) {
    if (t.user_field(cs::trx_uf::sp::managing).is_valid()) {
        return true;
    }
    return false;
}

bool BlockChain::storeBlock(csdb::Pool& pool, cs::PoolStoreType type) {
    const auto lastSequence = getLastSeq();
    const auto poolSequence = pool.sequence();
    
    csdebug() << csfunc() << "last #" << lastSequence << ", pool #" << poolSequence;


    if (poolSequence < lastSequence) {
        // ignore
        csdebug() << kLogPrefix << "ignore oudated block #" << poolSequence << ", last written #" << lastSequence;
        // it is not error, so caller code nothing to do with it
        return true;
    }

    if (!BlockChain::isBootstrap(pool)) {
        if ((pool.numberConfirmations() == 0 || pool.roundConfirmations().size() == 0) && pool.sequence() > 1) {
            return false;
        }
    }

    if (poolSequence == lastSequence) {
        csdebug() << kLogPrefix << "poolSequence == lastSequence";
        // after --resolve-fork: the node stored its own block right after the fork point again, and the
        // recorded competing block itself (the very hash the operator approved, built on the same
        // fork point block as the own one) is offered: give up the own block, down to the fork point and never below, so the
        // recorded block is appended next. No other block bypasses the usual checks.
        if (approvedBranch_.has_value() && poolSequence == approvedBranch_->seq &&
            pool.hash().to_string() == approvedBranch_->hash && getLastHash().to_string() != approvedBranch_->hash &&
            !pool.previous_hash().is_empty() && pool.previous_hash() == getLastBlock().previous_hash()) {
            cslog() << kLogPrefix << "the block #" << WithDelimiters(poolSequence) << " approved with --resolve-fork is offered: "
                    << "giving up the own block at that height";
            competing_ = CompetingBlock{poolSequence, pool.hash(), pool.previous_hash()};
            removeLastBlock();
            competing_.reset();
            return false;
        }
        if (isLastBlockUncertain() && pool.sequence() == uncertainSequence_) {
            cslog() << kLogPrefix << "review replacement for uncertain block " << WithDelimiters(poolSequence);
            if (pool.hash() == desiredHash_) {
                cslog() << kLogPrefix << "replacement candidate has excactly desired hash, compare content of both block versions";

                std::lock_guard lock(dbLock_);

                if (BlockChain::testContentEqual(pool, deferredBlock_)) {
                    deferredBlock_ = pool;
                    resetUncertainState();
                    ++cntUncertainReplaced;
                    csdebug() << kLogPrefix << "get desired last block with the same content, continue with blockchain successfully";
                    return true;
                }
                else {
                    csdebug() << kLogPrefix << "the desired last block has the different content, drop it and remove own last block";
                    competing_ = CompetingBlock{poolSequence, pool.hash(), pool.previous_hash()};
                    removeLastBlock();
                    competing_.reset();
                    return false;
                }
            }
            else {
                cslog() << kLogPrefix << "replacement candidate has undesired hash, ignore";
            }
        }

        std::lock_guard lock(dbLock_);

        // ignore
        csdebug() << kLogPrefix << "ignore oudated block #" << poolSequence << ", last written #" << lastSequence;
        // it is not error, so caller code nothing to do with it
        return true;
    }

    if (poolSequence == lastSequence + 1) {
        if (pool.previous_hash() != getLastHash()) {
            csdebug() << "BLOCKCHAIN> new pool\'s prev. hash does not equal to current last hash";
            if (getLastHash().is_empty()) {
                cserror() << kLogPrefix << "own last hash is empty";
            }
            if (pool.previous_hash().is_empty()) {
                cserror() << "BLOCKCHAIN> new pool\'s prev. hash is empty, don\'t write it, do not any harm to our blockchain";
                return false;
            }
            // the competing block being handled, for the fork record if the node refuses to unwind
            competing_ = CompetingBlock{poolSequence, pool.hash(), pool.previous_hash(), competingBlockMayTriggerUnwind(pool)};
            struct ClearCompeting {
                std::optional<CompetingBlock>& c;
                ~ClearCompeting() { c.reset(); }
            } clearCompeting{competing_};
            // after --resolve-fork, only a competing block that passes the usual checks ends the approval
            // of the recorded branch; an unauthenticated offer changes nothing
            if (approvedBranch_.has_value() && (poolSequence == approvedBranch_->seq || poolSequence == approvedBranch_->seq + 1) &&
                pool.hash().to_string() != approvedBranch_->hash && competingBlockMayTriggerUnwind(pool)) {
                dropApprovedBranch("another block vouched for by this node's confidants was offered at that height");
            }
            if (!competingBlockMayTriggerUnwind(pool)) {
                // a competing block not vouched for by authority this node recognises (no strict
                // confirmations by our last block's confidants, or a bootstrap flag that is not
                // authenticated locally): never unwind our own chain for it, not even by marking our
                // last block uncertain (which would let a later replacement remove it). The node
                // reports FORK HELD until its head moves on or the operator decides.
                if (recordForkHeld("authority")) {
                    // a node holding a fork is offered the other chain's blocks over and over: one
                    // line, then one a minute with the count (the FORK HELD detail line says the rest)
                    uint64_t refused = 0;
                    {
                        std::lock_guard l(guardMutex_);
                        refused = refusedLine_.onEvent(std::chrono::steady_clock::now());
                    }
                    if (refused > 0) {
                        cslog() << kLogPrefix << "competing block #" << poolSequence
                                << " is not authenticated by this node's confidants, keep own last block (" << refused
                                << " refused since the previous such line)";
                    }
                    else {
                        csdebug() << kLogPrefix << "competing block #" << poolSequence
                                  << " is not authenticated by this node's confidants, keep own last block";
                    }
                }
                else {
                    csdebug() << kLogPrefix << "competing block #" << poolSequence
                              << " of a branch dismissed by the operator, keep own last block";
                }
            }
            else if (compromiseLastBlock(pool.previous_hash())) {
                csdebug() << kLogPrefix << "compromise own last block and cancel store operation";
            }
            else {
                //if (lastSequence + 5ULL < cs::Conveyer::instance().currentRoundNumber()) {
                //    arrangeBlocksInCache();
                //}
                // authenticated competing block: unwind, but only within the depth bound that
                // removeLastBlock enforces; beyond it the block is kept and the operator decides.
                csdebug() << kLogPrefix << "remove own last block and cancel store operation";
                removeLastBlock();
            }
            return false;
        }

        // after --resolve-fork: at the height right after the fork point only the chosen block (or,
        // once the preference timed out, anything but the abandoned block). Refusing only.
        if (approvedBranch_.has_value() &&
            cs::forkguard::judgeBlock(*approvedBranch_, poolSequence, pool.hash().to_string()) == cs::forkguard::BranchVerdict::Refuse) {
            learnAbandonedBlock(pool);
            return refuseForApprovedBranch(pool, "block");
        }

        setTransactionsFees(pool, type);
        if (type == cs::PoolStoreType::Created) {
            if (!addNewWalletsToPool(pool)) {
                csdebug() << kLogPrefix << "can't write a block without adding new wallets";
            }
        }

        //validate block to prevent bc from saving invalid instances:
        bool check_failed = false;
        emit tryToStoreBlockEvent(pool, &check_failed);
        if (check_failed) {
            csdebug() << kLogPrefix << "The pool " << pool.sequence() << " is invalid, won't be stored";
            if (lastSequence_ == poolSequence) {
                --lastSequence_;
                csdebug() << kLogPrefix << "Deleting defered block: " << deferredBlock_.sequence();
                deferredBlock_ = csdb::Pool{};
            }
            badBlocks_.push_back(pool.sequence());
            emit alarmBadBlock(pool.sequence());
            return false;
        }

        // write immediately
        if (recordBlock(pool, false).has_value()) {
            csdebug() << kLogPrefix << "block #" << poolSequence << " has recorded to chain successfully";
            if (type == cs::PoolStoreType::Synced) {
                syncedBlocksStored_.fetch_add(1, std::memory_order_relaxed);
            }
            // unable to call because stack overflow in case of huge written blocks amount possible:
            // testCachedBlocks();
            blocksToBeRemoved_ = 1;
            resetUncertainState(); // every successful record require the new confirmation of uncertainity
            return true;
        }

        csdebug() << kLogPrefix << "failed to store block #" << poolSequence << " to chain";

        // no need to perform removeLastBlock() as we've updated only wallet ids
        removeWalletsInPoolFromCache(pool);
        //here the problem could arise if deferred the block is saved to db
        if (lastSequence_ == poolSequence) {
            --lastSequence_;
            deferredBlock_ = csdb::Pool{};
        }

        return false;
    }

    // never cached: a block built on the branch abandoned with --resolve-fork (also once the chosen
    // block is stored), and, while preferring, a block right after the chosen one not built on it
    if (inAbandonedLine(pool.previous_hash().to_string())) {
        extendAbandonedLine(pool);
        logBranchRefusal(pool, "block (for the cache)");
        return false;
    }
    if (approvedBranch_.has_value() &&
        cs::forkguard::judgeChild(*approvedBranch_, poolSequence, pool.previous_hash().to_string()) == cs::forkguard::BranchVerdict::Refuse) {
        return refuseForApprovedBranch(pool, "block (for the cache)");
    }

    cs::Lock lock(cachedBlocksMutex_);

    const auto poolHash = pool.hash();
    if (cachedBlocks_->contains(poolSequence)) {
        csdebug() << kLogPrefix << "ignore duplicated block #" << poolSequence << " in cache";
        // it is not error, so caller code nothing to do with it
        cachedBlockEvent(poolSequence);
        return true;
    }

    // cache block for future recording
    cachedBlocks_->insert(pool, type);

    csdebug() << kLogPrefix << "cache block #" << poolSequence << "("
        << (pool.is_read_only() ? "Read-Only" : "Normal")
        << ") signed by " << pool.signatures().size()
        << " nodes for future (" << cachedBlocks_->size() << " total)";

    cachedBlockEvent(poolSequence);

    // cache always successful
    return true;
}

std::string BlockChain::poolInfo(const csdb::Pool& pool) {
    std::string res = "";
    res += "seq: " + std::to_string(pool.sequence());
    res += ", trxs: " + std::to_string(pool.transactions().size());
    res += ", sigs: " + std::to_string(pool.signatures().size());
    //res += ", hash: " + pool.hash().to_string();
    return res;
}

void BlockChain::testCachedBlocks() {
    csdebug() << kLogPrefix << "test cached blocks";

    cs::Lock lock(cachedBlocksMutex_);

    if (cachedBlocks_->isEmpty()) {
        csdebug() << kLogPrefix << "no cached blocks";
        return;
    }

    auto lastSeq = getLastSeq() + 1;

    // clear unnecessary sequence
    if (cachedBlocks_->minSequence() < lastSeq) {
        csdebug() << kLogPrefix << "Remove outdated blocks up to #" << lastSeq << " from cache";
        cachedBlocks_->remove(cachedBlocks_->minSequence(), lastSeq - 1);
    }

    size_t countStored = 0;
    cs::Sequence fromSeq = lastSeq;

    while (!cachedBlocks_->isEmpty()) {
        if (stop_) {
            // stop requested while handle cached blocks
            return;
        }

        auto firstBlockInCache = cachedBlocks_->minSequence();

        if (firstBlockInCache == lastSeq) {
            // retrieve and use block if it is exactly what we need:
            auto data = cachedBlocks_->pop(firstBlockInCache);

            if (!data.has_value()) {
                cswarning() << "cached blocks returned not valid pool, stop testing cache";
                break;
            }

            if (data.value().pool.is_read_only() && data.value().type == cs::PoolStoreType::Created) {
                cswarning() << "created block from chache is read-only";
            }

            const bool ok = storeBlock(data.value().pool, data.value().type);

            if (!ok) {
                cserror() << kLogPrefix << "Failed to record cached block to chain, drop it & wait to request again";
                break;
            }

            ++countStored;

            if (countStored >= 1000) {
                cslog() << "BLOCKCHAIN> stored " << WithDelimiters(countStored)
                    << " blocks " << WithDelimiters(fromSeq) << " .. " << WithDelimiters(fromSeq + countStored) << " from cache";
                countStored = 0;
                fromSeq = lastSeq + 1;
            }

            lastSeq = getLastSeq() + 1;
        }
        else {
            // stop processing, we have not got required block in cache yet
            csdebug() << kLogPrefix << "Stop store blocks from cache. Next blocks in cache #" << firstBlockInCache;
            break;
        }
    }

    if (countStored > 0) {
        cslog() << "BLOCKCHAIN> stored " << WithDelimiters(countStored)
            << " blocks " << WithDelimiters(fromSeq) << " .. " << WithDelimiters(fromSeq + countStored) << " from cache";
        countStored = 0;
        fromSeq = lastSeq + 1;
    }
}

std::optional<BlockChain::SequenceInterval> BlockChain::getFreeSpaceBlocks() const {
    auto lastWrittenSequence = getLastSeq();
    cs::Sequence sequence = 0;

    {
        cs::Lock lock(cachedBlocksMutex_);

        if (!cachedBlocks_->isEmpty()) {
            sequence = cachedBlocks_->minSequence();
        }
    }

    if (sequence <= lastWrittenSequence || (sequence - lastWrittenSequence) == 0) {
        return std::nullopt;
    }

    return std::make_optional(std::make_pair(lastWrittenSequence + 1, sequence));
}

const cs::ReadBlockSignal& BlockChain::readBlockEvent() const {
    return storage_.readBlockEvent();
}

const cs::StartReadingBlocksSignal& BlockChain::startReadingBlocksEvent() const {
    return storage_.readingStartedEvent();
}

std::size_t BlockChain::getCachedBlocksSize() const {
    cs::Lock lock(cachedBlocksMutex_);
    return cachedBlocks_->size();
}

std::size_t BlockChain::getCachedBlocksSizeSynced() const {
    cs::Lock lock(cachedBlocksMutex_);
    return cachedBlocks_->sizeSynced();
}

void BlockChain::clearBlockCache() {
    cs::Lock lock(cachedBlocksMutex_);
    cachedBlocks_->clear();
}

std::vector<BlockChain::SequenceInterval> BlockChain::getRequiredBlocks() const {
    cs::Sequence seq = getLastSeq();
    const auto firstSequence = seq + 1;
    const auto currentRoundNumber = cs::Conveyer::instance().currentRoundNumber()-1;

    if (firstSequence >= currentRoundNumber) {
        return std::vector<SequenceInterval>();
    }

    const auto roundNumber = currentRoundNumber > 0 ? std::max(firstSequence, currentRoundNumber - 1) : 0;

    // return at least [next, 0] or [next, currentRoundNumber]:
    if (cachedBlocks_->isEmpty()) {
        return std::vector<SequenceInterval>{ {firstSequence, roundNumber} };
    }

    auto ranges = cachedBlocks_->ranges();

    if (ranges.empty()) {
        return std::vector<SequenceInterval>{ {firstSequence, roundNumber} };
    }
    bool emplaceLater = false;
    if (firstSequence < ranges.front().first) {
        ranges.emplace_back(firstSequence, cachedBlocks_->minSequence() - 1);
        emplaceLater = true;
    }
    //TODO: this piece of code should be precisely examined
    if (ranges.back().second < roundNumber) {
        ranges.emplace_back(cachedBlocks_->maxSequence() + 1, roundNumber);
    }
    if (emplaceLater) {
        ranges.emplace_back(firstSequence, cachedBlocks_->minSequence() - 1);
    }


    return ranges;
}

void BlockChain::setTransactionsFees(TransactionsPacket& packet) {
    fee::setCountedFees(packet.transactions());
}

void BlockChain::setTransactionsFees(csdb::Pool& pool, cs::PoolStoreType type) {
    csdebug() << __func__;
    if (pool.is_read_only() && type == cs::PoolStoreType::Created) {
        cserror() << kLogPrefix << "Pool is read-only";
        return;
    }
    fee::setCountedFees(pool.transactions());
}

void BlockChain::setTransactionsFees(std::vector<csdb::Transaction>& transactions) {
    fee::setCountedFees(transactions);
}

void BlockChain::setTransactionsFees(std::vector<csdb::Transaction>& transactions, const cs::Bytes&) {
    fee::setCountedFees(transactions);
}

const csdb::Address& BlockChain::getGenesisAddress() const {
    return genesisAddress_;
}

csdb::Address BlockChain::getAddressByType(const csdb::Address& addr, AddressType type) const {
    csdb::Address addr_res{};
    switch (type) {
        case AddressType::PublicKey:
            if (addr.is_public_key() || !findAddrByWalletId(addr.wallet_id(), addr_res)) {
                addr_res = addr;
            }

            break;
        case AddressType::Id:
            uint32_t _id;
            if (findWalletId(addr, _id)) {
                addr_res = csdb::Address::from_wallet_id(_id);
            }

            break;
    }
    return addr_res;
}

bool BlockChain::isEqual(const csdb::Address& laddr, const csdb::Address& raddr) const {
    if (getAddressByType(laddr, AddressType::PublicKey) == getAddressByType(raddr, AddressType::PublicKey)) {
        return true;
    }

    return false;
}

uint32_t BlockChain::getTransactionsCount(const csdb::Address& addr) {
    std::lock_guard lock(cacheMutex_);

    auto pubKey = getAddressByType(addr, AddressType::PublicKey);
    auto wallDataPtr = walletsCacheUpdater_->findWallet(pubKey.public_key());

    if (!wallDataPtr) {
        return 0;
    }

    return static_cast<uint32_t>(wallDataPtr->transNum_);
}

csdb::TransactionID BlockChain::getLastTransaction(const csdb::Address& addr) const {
    std::lock_guard lock(cacheMutex_);

    auto pubKey = getAddressByType(addr, AddressType::PublicKey);
    auto wallDataPtr = walletsCacheUpdater_->findWallet(pubKey.public_key());

    if (!wallDataPtr) {
        return csdb::TransactionID();
    }

    return wallDataPtr->lastTransaction_;
}

cs::Sequence BlockChain::getPreviousPoolSeq(const csdb::Address& addr, cs::Sequence ps) const {
    auto previousSequence = trxIndex_->getPrevTransBlock(addr, ps);

    if (previousSequence == ps) {
        auto pubKey = getAddressByType(addr, AddressType::PublicKey).public_key();
        cserror() << kLogPrefix << "Inconsistent transaction index for public key: "
                  << EncodeBase58(Bytes(pubKey.begin(), pubKey.end()))
                  << ", block seq is " << ps;

        if (cs::ConfigHolder::instance().config()->autoShutdownEnabled()) {
            cserror() << kLogPrefix << "Node will be stopped due to index error. Please restart it.";

            trxIndex_->invalidate();
            Node::stopOnError();
        }

        return kWrongSequence;
    }

    return previousSequence;
}

std::pair<cs::Sequence, uint32_t> BlockChain::getLastNonEmptyBlock() {
    std::lock_guard lock(dbLock_);
    return std::make_pair(lastNonEmptyBlock_.poolSeq, lastNonEmptyBlock_.transCount);
}

std::pair<cs::Sequence, uint32_t> BlockChain::getPreviousNonEmptyBlock(cs::Sequence seq) {
    std::lock_guard lock(dbLock_);
    const auto it = previousNonEmpty_.find(seq);

    if (it != previousNonEmpty_.end()) {
        return std::make_pair(it->second.poolSeq, it->second.transCount);
    }

    return std::pair<cs::Sequence, uint32_t>(cs::kWrongSequence, 0);
}

cs::Sequence BlockChain::getLastSeq() const {
    return lastSequence_;
}

const MultiWallets& BlockChain::multiWallets() const {
    return walletsCacheStorage_->multiWallets();
}

void BlockChain::setBlocksToBeRemoved(cs::Sequence number) {
    if (blocksToBeRemoved_ > 0) {
        csdebug() << kLogPrefix << "Can't change number of blocks to be removed, because the previous removal is still not finished";
        return;
    }
    csdebug() << kLogPrefix << "Allowed NUMBER blocks to remove is set to " << blocksToBeRemoved_;
    blocksToBeRemoved_ = number;
}

namespace {
    static void serializeComparableContent(cs::ODataStream<cs::Bytes>& out, const csdb::Pool& block) {
        out << block.sequence();

        // put user fields except special timestamp field "TimestampID"
        const auto ids = block.user_field_ids();
        size_t cnt = ids.size();
        if (cnt > 0) {
            cnt -= ids.count(BlockChain::kFieldTimestamp);
            if (cnt > 0) {
                for (const auto id: ids) {
                    if (id == BlockChain::kFieldTimestamp) {
                        continue;
                    }
                    out << id;
                    const auto fld = block.user_field(id);
                    if (fld.is_valid()) {
                        switch (fld.type()) {
                        case csdb::UserField::Integer:
                            out << fld.value<int>();
                            break;
                        case csdb::UserField::Amount:
                            out << fld.value<csdb::Amount>();
                            break;
                        case csdb::UserField::String:
                            out << fld.value<std::string>();
                            break;
                        default:
                            break;
                        }
                    }
                }
            }
        }

        out << block.roundCost();

        out << block.transactions_count();
        for (const auto& t : block.transactions()) {
            out << t.to_byte_stream_for_sig();
        }

        const auto& wallets = block.newWallets();
        out << wallets.size();
        for (const auto& w : wallets) {
            union {
                csdb::Pool::NewWalletInfo::AddressId address_id;
                size_t value;
            } conv{};
            conv.address_id = w.addressId_;
            out << conv.value;
            out << w.walletId_;
        }
        const auto& confidants = block.confidants();
        for (const auto& it : confidants) {
            out << it;
        }
        // rewards and fees are credited only to the confidants marked as trusted
        out << block.numberTrusted() << block.realTrusted();
        out << block.previous_hash();
    }
}

/*static*/
bool BlockChain::testContentEqual(const csdb::Pool& lhs, const csdb::Pool& rhs) {
    if (lhs.is_valid() != rhs.is_valid()) {
        return false;
    }
    if (!lhs.is_valid()) {
        // both has no content
        return true;
    }

    cs::Bytes lhs_bin;
    cs::ODataStream lhs_out(lhs_bin);
    serializeComparableContent(lhs_out, lhs);
    const cs::Hash l = cscrypto::calculateHash(lhs_bin.data(), lhs_bin.size());

    cs::Bytes rhs_bin;
    cs::ODataStream rhs_out(rhs_bin);
    serializeComparableContent(rhs_out, rhs);
    const cs::Hash r = cscrypto::calculateHash(rhs_bin.data(), rhs_bin.size());

    return std::equal(l.cbegin(), l.cend(), r.cbegin());
}

void BlockChain::addIncorrectBlockNumber(cs::Sequence seq) {
    incorrectBlocks_.push_back(seq);
}

std::vector<cs::Sequence>* BlockChain::getIncorrectBlockNumbers() {
    return &incorrectBlocks_;
}

void BlockChain::showDBParams() {
    csinfo() << "last seq = " << lastSequence_ << ", db size = " << storage_.size();
}
//while caching the blocks are put out of the storeage in the with sequence decrement
void BlockChain::cacheLastBlocks() {
    csinfo() << kLogPrefix << __func__;//we have to begin with good block
    bool firstIteration = false;
    if (!antiForkMode_) {
        antiForkMode_ = true;
        firstIteration = true;
    }

    cs::Sequence lastSeq;
    while (!incorrectBlocks_.empty() || !selectionFinished_) {
        csinfo() << kLogPrefix << "Starting blocks transferring cycle";
        // removals while incorrectBlocks_ is not empty repair this node's own database (blocks that
        // failed the hash check at start-up): a local repair, not a network reorg, so the guard does
        // not bound them. The flag lives for this iteration only.
        integrityRepair_ = !incorrectBlocks_.empty();
        struct EndRepair {
            bool& f;
            ~EndRepair() { f = false; }
        } endRepair{integrityRepair_};
        // longest-chain guard, for the rest of the selection: stop unwinding own blocks once a deeper
        // automatic rollback than allowed would be needed; leave the chain intact, abandon this
        // antifork episode cleanly and wait for the operator. (guardAutoRollback measures depth
        // against the fixed reference head via lastSequence_, so this counts real own-block removals.)
        if (!integrityRepair_ && !guardAutoRollback()) {
            cswarning() << kLogPrefix << "longest-chain guard stopped the antifork rollback; keeping own chain";
            incorrectBlocks_.clear();
            selectionFinished_ = true;
            lastPrevHash_ = csdb::PoolHash();
            emittingRequest_ = 0;
            antiForkMode_ = false;
            return;
        }
        auto lastBlock = getLastBlock();
        lastSeq = lastBlock.sequence();
        csinfo() << kLogPrefix << "now dealing with " << lastSeq;

        if (incorrectBlocks_.back() < lastBlock.sequence()) {
            csinfo() << kLogPrefix << "incorrect block sequence not reached";//and selFin == " << (selectionFinished_?"true":"false");
        }
        else if (incorrectBlocks_.back() == lastSeq) {
            csinfo() << kLogPrefix << "Incorrect block reached, remove it form list";
            incorrectBlocks_.pop_back();
        }
        else {
            csinfo() << kLogPrefix << "Incorrect block overjumped - hmm .. look though your code better";
        }

        if (lastBlock.is_valid() && lastBlock.hash() == lastPrevHash_ || firstIteration) {
            selectionFinished_ = true;
            csinfo() << kLogPrefix << "caching block " << lastBlock.sequence();
            cachedBlocks_->insert(lastBlock, cs::PoolStoreType::Restored);
        }
        else {
            emittingRequest_ = 1;
            selectionFinished_ = false;
            csinfo() << kLogPrefix << "reached block with nonconsistant hash: orderNecessaryBlock";
            emit orderNecessaryBlock(lastPrevHash_, lastSeq);
            blocksToBeRemoved_ = 1;
            removeLastBlock();
            return;
        }

        lastPrevHash_ = lastBlock.previous_hash();
        blocksToBeRemoved_ = 1;
        removeLastBlock();
    }
    antiForkMode_ = false;
    lastPrevHash_ = csdb::PoolHash();
 }

void BlockChain::replaceCachedIncorrectBlock(const csdb::Pool& block) {
    csdebug() << kLogPrefix << __func__;
    lastPrevHash_ = block.previous_hash();
    cachedBlocks_->insert(block, cs::PoolStoreType::Synced);
    if (emittingRequest_ == 1) {
        emittingRequest_ = 0;
        cacheLastBlocks();
    }
    if (emittingRequest_ == 2) {
        emittingRequest_ = 0;
        arrangeBlocksInCache();
    }
    if (emittingRequest_ == 3) {
        emittingRequest_ = 0;
        badBlockIssue(block);
    }
}

void BlockChain::arrangeBlocksInCache() {
    csdebug() << kLogPrefix << __func__;
    if (!antiForkMode_ && cachedBlocks_->maxSequence() < getLastSeq() + 5ULL) {
        return;
    }
    if (neededCacheSeq_ == 0ULL) {
        antiForkMode_ = true;
        neededCacheSeq_ = getLastSeq() + 4ULL;
        startingBchSeq_ = getLastSeq();
    }

    while (neededCacheSeq_ > getLastSeq() || lastPrevHash_ != getLastHash()) {
        if (cachedBlocks_->contains(neededCacheSeq_)) {
            auto data = cachedBlocks_->value(neededCacheSeq_);
            csdb::Pool currentCachedBlock;
            if (data.has_value()) {
                currentCachedBlock = data.value().pool;
            }
            else {
                //TODO - think how to find the first synched block in cache !!!
                csdebug() << "No valid synced block found in cache trying to order it: " << neededCacheSeq_;
                emittingRequest_ = 2;
                emit orderNecessaryBlock(lastPrevHash_, neededCacheSeq_);
                return;
            }
            lastPrevHash_ = currentCachedBlock.previous_hash();
        }
        else {
            csdebug() << "No synced block found in cache trying to order it :" << neededCacheSeq_;
            emittingRequest_ = 2;
            emit orderNecessaryBlock(lastPrevHash_, neededCacheSeq_);
            return;
        }

        
        --neededCacheSeq_;
    }

    antiForkMode_ = false;
    lastPrevHash_ = csdb::PoolHash();
    neededCacheSeq_ = 0ULL;
    startingBchSeq_ = 0ULL;
}

void BlockChain::lookForBadBlocks() {
    if (badBlocks_.empty()) {
        return;
    }
    //TODO: explore bad blocks
    //for (auto it : badBlocks_) {

    //}
}

void BlockChain::badBlockIssue(const csdb::Pool& pool) {
    csdebug() << kLogPrefix << __func__ << ": "<<  pool.sequence();
    if (!antiForkMode_ && cachedBlocks_->maxSequence() < getLastSeq() + 5ULL) {
        csdebug() << kLogPrefix << "AntiForkMode is " << (antiForkMode_?"ON":"OFF") << ", cached blocks: "
            << cachedBlocks_->maxSequence() << ", last seq: " << getLastSeq();
        return;
    }
    cachedBlocks_->insert(pool, cs::PoolStoreType::Synced);
    if (neededCacheSeq_ == 0ULL) {
        csdebug() << kLogPrefix << "Initializing variables";
        antiForkMode_ = true;
        lastPrevHash_ = getLastHash();
        startingBchSeq_ = getLastSeq();
        neededCacheSeq_ = startingBchSeq_;
    }
    while (lastPrevHash_ == pool.previous_hash()) {
        if (cachedBlocks_->contains(neededCacheSeq_) && cachedBlocks_->value(neededCacheSeq_).has_value()) {
            csdb::Pool currentBlock = cachedBlocks_->value(neededCacheSeq_).value().pool;
            if (cachedBlocks_->maxSequence() > neededCacheSeq_ && cachedBlocks_->contains(++neededCacheSeq_)) {
                lastPrevHash_ = currentBlock.hash();
            }
        }

        else {
            emittingRequest_ = 3;
            emit orderNecessaryBlock(lastPrevHash_, neededCacheSeq_);
            return;
        }

    }
    arrangeBlocksInCache();
}

void BlockChain::getCachedMissedBlock(const csdb::Pool& block) {
    csdebug() << kLogPrefix << __func__;
    lastPrevHash_ = block.previous_hash();
    cachedBlocks_->insert(block, cs::PoolStoreType::Synced);
    cacheLastBlocks();
}

void BlockChain::setBlockReward(csdb::Amount reward) {
    blockRewardIntegral_ = reward.integral();
    blockRewardFraction_ = reward.fraction();
 
}
void BlockChain::setMiningCoefficient(csdb::Amount coefficient) {
    miningCoefficientIntegral_ = coefficient.integral();
    miningCoefficientFraction_ = coefficient.fraction();
}
void BlockChain::setMiningOn(bool mOn) {
    miningOn_ = mOn;
}
void BlockChain::setStakingOn(bool stOn) {
    stakingOn_ = stOn;
}
void BlockChain::setPendingConsensusSettings(const PendingConsensusSettings& pending) {
    pendingConsensusSettings_ = pending;
}

BlockChain::PendingConsensusSettings BlockChain::getPendingConsensusSettings() const {
    return pendingConsensusSettings_;
}

void BlockChain::setStartingDPOS(cs::Sequence sequence) {
    startingDPOS_ = sequence;
}

cs::Sequence BlockChain::getStartingDPOS() const {
    return startingDPOS_;
}

void BlockChain::recordSpecialOrders(const csdb::Pool& pool) {
    // 2 is kept as the initial confidants, 9 and 37 by setStartingDPOS / setPendingConsensusSettings,
    // 23 by setTimeMinStage1, 32 and 33 by the smart-contract caches; 10 does nothing
    static const std::set<uint16_t> kRecorded = { 5, 11, 21, 22, 24, 25, 26, 27, 28, 29, 30, 31, 35 };
    for (const auto& t : pool.transactions()) {
        if (!isSpecial(t)) {
            continue;
        }
        const auto payload = t.user_field(cs::trx_uf::sp::managing).value<std::string>();
        if (payload.size() < sizeof(uint16_t)) {
            continue;
        }
        // Node::processSpecialInfo reads the order as a little-endian u16
        const auto order = static_cast<uint16_t>(static_cast<uint8_t>(payload[0]) | (static_cast<uint8_t>(payload[1]) << 8));
        if (kRecorded.count(order) != 0) {
            specialOrders_[order] = payload;
        }
    }
}

const BlockChain::SpecialOrders& BlockChain::getSpecialOrders() const {
    return specialOrders_;
}

void BlockChain::setTimeMinStage1(uint32_t timeStage1) {
    TimeMinStage1_ = timeStage1;
}
