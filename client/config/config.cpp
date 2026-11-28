#include <algorithm>
#include <iostream>
#include <fstream>
#include <regex>
#include <sstream>
#include <set>
#include <stdexcept>
#include <string>

#include <boost/algorithm/string.hpp>
#include <boost/asio.hpp>
#include <boost/filesystem.hpp>
#include <boost/log/utility/setup/settings_parser.hpp>
#include <boost/property_tree/ini_parser.hpp>
#include <boost/property_tree/json_parser.hpp>
#include <boost/property_tree/xml_parser.hpp>

#include <base58.h>

#include <lib/system/logger.hpp>
#include <lib/system/utils.hpp>

#include <cscrypto/cscrypto.hpp>
#include "config.hpp"
#include "keyfilecrypt.hpp"

#ifdef _WIN32
#include <windows.h>
#include <conio.h>
#else
#include <termios.h>
#include <unistd.h>
#include <cerrno>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#endif

const NodeVersion NODE_VERSION = 532;
// the community release (4.2.532-community.N); also announced to peers in host_data bits 32-47
const uint8_t MINOR_NODE_VERSION = 20;

const std::string BLOCK_NAME_PARAMS = "params";
const std::string BLOCK_NAME_HOST_INPUT = "host_input";
const std::string BLOCK_NAME_HOST_OUTPUT = "host_output";
const std::string BLOCK_NAME_HOST_ADDRESS = "host_address";
const std::string BLOCK_NAME_POOL_SYNC = "pool_sync";
const std::string BLOCK_NAME_STORAGE = "storage";
const std::string BLOCK_NAME_SNAPSHOT = "snapshot";
const std::string BLOCK_NAME_COMMUNITY_BOOTSTRAP = "community_bootstrap";
const std::string BLOCK_NAME_API = "api";
const std::string BLOCK_NAME_CONVEYER = "conveyer";
const std::string BLOCK_NAME_EVENT_REPORTER = "event_report";

const std::string PARAM_NAME_HOSTS_FILENAME = "hosts_filename";
const std::string PARAM_NAME_INITIAL_TRUSTED = "init_trusted_filename";
const std::string PARAM_NAME_USE_IPV6 = "ipv6";
const std::string PARAM_NAME_MIN_NEIGHBOURS = "min_neighbours";
const std::string PARAM_NAME_MAX_NEIGHBOURS = "max_neighbours";
const std::string PARAM_NAME_RESTRICT_NEIGHBOURS = "restrict_neighbours";
const std::string PARAM_NAME_CONNECTION_BANDWIDTH = "connection_bandwidth";
const std::string PARAM_NAME_OBSERVER_WAIT_TIME = "observer_wait_time";
const std::string PARAM_NAME_ROUND_ELAPSE_TIME = "round_elapse_time";
const std::string PARAM_NAME_STORE_BLOCK_ELAPSE_TIME = "store_block_elapse_time";
const std::string PARAM_NAME_ALWAYS_EXECUTE_CONTRACTS = "always_execute_contracts";
const std::string PARAM_NAME_SYNC_CONTRACT_EXECUTION = "sync_contract_execution";
const std::string PARAM_NAME_BANNER = "banner";
const std::string PARAM_NAME_MIN_COMPATIBLE_VERSION = "min_compatible_version";
const std::string PARAM_NAME_COMPATIBLE_VERSION = "compatible_version";
const std::string PARAM_NAME_TRAVERSE_NAT = "traverse_nat";
const std::string PARAM_NAME_SYNC_ON = "sync_on";
const std::string PARAM_NAME_MAX_UNCORRECTED_BLOCK = "max_uncorrected_block";
const std::string PARAM_NAME_MAX_AUTO_ROLLBACK = "max_auto_rollback";
const std::string PARAM_NAME_ALLOW_DEEP_ROLLBACK = "allow_deep_rollback";
const std::string PARAM_NAME_GENERATE_FORK = "generate_fork";
const std::string PARAM_NAME_IDLE_MODE = "idle_mode";
const std::string PARAM_NAME_DAEMON_MODE = "daemon_mode";

const std::string PARAM_NAME_CONVEYER_MAX_PACKET_LIFETIME = "max_packet_life_time";

const std::string PARAM_NAME_ID = "id";
const std::string PARAM_NAME_IP = "ip";
const std::string PARAM_NAME_PORT = "port";

const std::string PARAM_NAME_POOL_SYNC_POOLS_COUNT = "block_pools_count";
const std::string PARAM_NAME_POOL_SYNC_SEQ_VERIF_FREQ = "sequences_verification_frequency";

const std::string PARAM_NAME_STORAGE_CHECKPOINT_KEEP = "checkpoint_keep";
const std::string PARAM_NAME_STORAGE_CHECKPOINT_EVERY = "checkpoint_every";
const std::string PARAM_NAME_STORAGE_CHECKPOINT_EVERY_MINUTES = "checkpoint_every_minutes";
const std::string PARAM_NAME_STORAGE_PRUNE_KEEP_BLOCKS = "prune_keep_blocks";
const std::string PARAM_NAME_STORAGE_BLOCK_DB = "block_db";

const std::string PARAM_NAME_API_PORT = "port";
const std::string PARAM_NAME_AJAX_PORT = "ajax_port";
const std::string PARAM_NAME_DIAG_PORT = "diag_port";
const std::string PARAM_NAME_EXECUTOR_PORT = "executor_port";
const std::string PARAM_NAME_APIEXEC_PORT = "apiexec_port";
const std::string PARAM_NAME_EXECUTOR_SEND_TIMEOUT = "executor_send_timeout";
const std::string PARAM_NAME_EXECUTOR_RECEIVE_TIMEOUT = "executor_receive_timeout";
const std::string PARAM_NAME_SERVER_SEND_TIMEOUT = "server_send_timeout";
const std::string PARAM_NAME_SERVER_RECEIVE_TIMEOUT = "server_receive_timeout";
const std::string PARAM_NAME_AJAX_SERVER_SEND_TIMEOUT = "ajax_server_send_timeout";
const std::string PARAM_NAME_AJAX_SERVER_RECEIVE_TIMEOUT = "ajax_server_receive_timeout";
const std::string PARAM_NAME_EXECUTOR_IP = "executor_ip";
const std::string PARAM_NAME_EXECUTOR_CMDLINE = "executor_command";
const std::string PARAM_NAME_EXECUTOR_RUN_DELAY = "executor_run_delay";
const std::string PARAM_NAME_EXECUTOR_BACKGROUND_THREAD_DELAY = "executor_background_thread_delay";
const std::string PARAM_NAME_EXECUTOR_CHECK_VERSION_DELAY = "executor_check_version_delay";
const std::string PARAM_NAME_EXECUTOR_MULTI_INSTANCE = "executor_multi_instance";
const std::string PARAM_NAME_TOKENS_CACHE = "tokens_cache";
const std::string PARAM_NAME_EXECUTOR_VERSION_COMMIT_MIN = "executor_commit_min";
const std::string PARAM_NAME_EXECUTOR_VERSION_COMMIT_MAX = "executor_commit_max";
const std::string PARAM_NAME_JPS_COMMAND_LINE = "jps_command";

const std::string PARAM_NAME_EVENTS_ACTIVE = "active";
const std::string PARAM_NAME_EVENTS_COLLECTOR_ID = "collector";
const std::string PARAM_NAME_EVENTS_CONSENSUS_LIAR = "consensus_liar";
const std::string PARAM_NAME_EVENTS_CONSENSUS_SILENT = "consensus_silent";
const std::string PARAM_NAME_EVENTS_CONSENSUS_FAILED = "consensus_failed";
const std::string PARAM_NAME_EVENTS_CONTRACTS_LIAR = "contracts_liar";
const std::string PARAM_NAME_EVENTS_CONTRACTS_SILENT = "contracts_silent";
const std::string PARAM_NAME_EVENTS_CONTRACTS_FAILED = "contracts_failed";
const std::string PARAM_NAME_EVENTS_ADD_GRAY_LIST = "add_gray_list";
const std::string PARAM_NAME_EVENTS_ERASE_GRAY_LIST = "erase_gray_list";
const std::string PARAM_NAME_EVENTS_REJECT_TRANSACTION = "reject_transaction";
const std::string PARAM_NAME_EVENTS_REJECT_CONTRACT_EXECUTION = "reject_contract_execution";
const std::string PARAM_NAME_EVENTS_REJECT_CONTRACT_CONSENSUS = "reject_contract_consensus";
const std::string PARAM_NAME_EVENTS_ALARM_INVALID_BLOCK = "alarm_invalid_block";


const std::string ARG_NAME_CONFIG_FILE = "config-file";
const std::string ARG_NAME_DB_PATH = "db-path";
const std::string ARG_NAME_PUBLIC_KEY_FILE = "public-key-file";
const std::string ARG_NAME_PRIVATE_KEY_FILE = "private-key-file";
const std::string ARG_NAME_ENCRYPT_KEY_FILE = "encryptkey";
const std::string ARG_NAME_RECREATE_INDEX = "recreate-index";
const std::string ARG_NAME_NEW_BC_TOP = "set-bc-top";
const std::string ARG_NAME_RESOLVE_FORK = "resolve-fork";
const std::string ARG_NAME_TO_LOCATED = "to-located";
const std::string ARG_NAME_BAL_CHANGE = "bal-change";
const std::string ARG_NAME_DISABLE_AUTO_SHUTDOWN = "disable-auto-shutdown";

const uint32_t MIN_PASSWORD_LENGTH = 3;
const uint32_t MAX_PASSWORD_LENGTH = 128;

const std::map<std::string, BootstrapType> BOOTSTRAP_TYPES_MAP = {{"list", BootstrapType::IpList}};

static const size_t DEFAULT_NODE_KEY_ID = 0;
static const double kTimeoutSeconds = 5;
static std::regex ipv4Regex("^([0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3})\\:([0-9]{1,5}) ([[:alnum:]]{32,})$");
static std::regex ipv6Regex("^\\[([0-9a-z\\:\\.]+)\\]\\:([0-9]{1,5})$");

static EndpointData readEndpoint(const boost::property_tree::ptree& config, const std::string& propName) {
    const boost::property_tree::ptree& epTree = config.get_child(propName);

    EndpointData result;

    if (epTree.count(PARAM_NAME_ID)) {
        result.id = epTree.get<std::string>(PARAM_NAME_ID);
    }

    if (epTree.count(PARAM_NAME_IP)) {
        result.ipSpecified = true;
        result.ip = epTree.get<std::string>(PARAM_NAME_IP);
    }
    else {
        result.ipSpecified = false;
    }

    result.port = epTree.get<Port>(PARAM_NAME_PORT);

    return result;
}

EndpointData EndpointData::fromString(const std::string& str) {
    std::smatch match;
    EndpointData result;

    if (std::regex_match(str, match, ipv4Regex)) {
        result.ip = match[1];
    }
    else if (std::regex_match(str, match, ipv6Regex)) {
        result.ip = match[1];
    }
    else {
        throw std::invalid_argument(str);
    }

    result.port = static_cast<uint16_t>(std::stoul(match[2]));
    result.id = match[3];

    return result;
}

template <typename MapType>
typename MapType::mapped_type getFromMap(const std::string& pName, const MapType& map) {
    auto it = map.find(pName);

    if (it != map.end()) {
        return it->second;
    }

    throw boost::property_tree::ptree_bad_data("Bad param value", pName);
}

static inline std::string getArgFromCmdLine(const po::variables_map& vm, const std::string& name, const std::string& defVal) {
    return vm.count(name) ? vm[name].as<std::string>() : defVal;
}

static inline void writeFile(const std::string name, const std::string data) {
    std::ofstream file(name);
    file << data;
    file.close();
}

using cs::keyfile::writeKeyFile;

void Config::dumpJSONKeys(const std::string& fName) const {
    auto sk = privateKey_.access();

    auto pk58 = EncodeBase58(publicKey_.data(), publicKey_.data() + publicKey_.size());
    auto sk58 = EncodeBase58(sk.data(), sk.data() + sk.size());

    std::string json = "{\"key\":{\"public\":\"" + pk58 + "\",\"private\":\"" + sk58 + "\"}}";
    if (!writeKeyFile(fName, json)) {
        cserror() << "Could not write " << fName;
    }
    cscrypto::fillWithZeros(const_cast<char*>(json.data()), json.size());

    cscrypto::fillWithZeros(const_cast<char*>(pk58.data()), pk58.size());
    cscrypto::fillWithZeros(const_cast<char*>(sk58.data()), sk58.size());
}

void Config::swap(Config& config) {
    Config temp = std::move(config);
    config = std::move(*this);
    (*this) = std::move(temp);
}

void Config::updateKnownHosts(std::vector<cs::PeerData>& peers) const {
  if (peers.empty()) return;

  std::ofstream f(hostsFileName_);
  if (!f.is_open()) return;

  for (auto& p : peers) {
    f << p.ip << ":" << p.port << " " << p.id << std::endl;
  }

  // the same peers with what they announce, next to known_hosts.txt
  const auto json = boost::filesystem::path(hostsFileName_).parent_path() / "known_peers.json";
  std::ofstream j(json.string());
  if (j.is_open()) {
    j << knownPeersJson(peers);
  }
}

std::string Config::knownPeersJson(const std::vector<cs::PeerData>& peers) {
  // ids are base58 and addresses are printed by asio: nothing to escape
  std::ostringstream out;
  out << "[";
  for (size_t i = 0; i < peers.size(); ++i) {
    const auto& p = peers[i];
    out << (i ? ",\n " : "\n ") << "{\"id\":\"" << p.id << "\",\"ip\":\"" << p.ip << "\",\"port\":" << p.port
        << ",\"version\":" << p.version << ",\"minor\":" << p.minorVersion << ",\"platform\":" << int(p.platform)
        << ",\"capabilities\":" << int(p.capabilities) << "}";
  }
  out << (peers.empty() ? "]\n" : "\n]\n");
  return out.str();
}

Config::Config(const ConveyerData& conveyerData)
: conveyerData_(conveyerData) {
}

Config Config::read(po::variables_map& vm, bool atStart) {
    Config result = readFromFile(getArgFromCmdLine(vm, ARG_NAME_CONFIG_FILE, DEFAULT_PATH_TO_CONFIG));

    result.recreateIndex_ = vm.count(ARG_NAME_RECREATE_INDEX);
    result.autoShutdownEnabled_ = !vm.count(ARG_NAME_DISABLE_AUTO_SHUTDOWN);
    result.pathToDb_ = getArgFromCmdLine(vm, ARG_NAME_DB_PATH, DEFAULT_PATH_TO_DB);

    if (atStart) {
        result.resolveFork_ = vm.count(ARG_NAME_RESOLVE_FORK) > 0;
        result.resolveToLocated_ = vm.count(ARG_NAME_TO_LOCATED) > 0;
        if (vm.count(ARG_NAME_NEW_BC_TOP)) {
            result.newBlockchainTop_ = true;
            result.newBlockchainTopSeq_ =
                vm[ARG_NAME_NEW_BC_TOP].as<decltype(result.newBlockchainTopSeq_)>();
        }

        if (vm.count(ARG_NAME_BAL_CHANGE)) {
            result.showBalanceChangeAddress_ =
                vm[ARG_NAME_BAL_CHANGE].as<decltype(result.showBalanceChangeAddress_)>();
            cs::Bytes bytes;
            if (!result.showBalanceChange_) {
                if (DecodeBase58(result.showBalanceChangeAddress_, bytes)) {
                    result.showBalanceChange_ = true;
                    std::copy(bytes.begin(), bytes.end(), result.showBalanceChangeKey_.begin());
                    csinfo() << "Balance changes of account " << result.showBalanceChangeAddress_ << " will be logged";
                }
                else {
                    result.showBalanceChangeKey_.fill(0);
                    csinfo() << "Balance changes account is set to " << cs::Utils::byteStreamToHex(result.showBalanceChangeKey_);
                }
            }
        }
        else {
            result.showBalanceChangeKey_.fill(0);
            //csinfo() << "Balance changes account is set to " << cs::Utils::byteStreamToHex(result.showBalanceChangeKey_);
        }
    }
    return result;
}

#ifndef _WIN32
int getch() {
    int ch;
    struct termios t_old, t_new;

    tcgetattr(STDIN_FILENO, &t_old);
    t_new = t_old;
    t_new.c_lflag &= ~(ICANON | ECHO);
    tcsetattr(STDIN_FILENO, TCSANOW, &t_new);

    ch = getchar();

    tcsetattr(STDIN_FILENO, TCSANOW, &t_old);
    return ch;
}

static int _getch() {
    return getch();
}

static int _kbhit() {
    static const int STDIN = 0;
    static bool initialized = false;

    if (! initialized) {
        // Use termios to turn off line buffering
        termios term;
        tcgetattr(STDIN, &term);
        term.c_lflag &= ~ICANON;
        tcsetattr(STDIN, TCSANOW, &term);
        setbuf(stdin, NULL);
        initialized = true;
    }

    int bytesWaiting;
    ioctl(STDIN, FIONREAD, &bytesWaiting);
    return bytesWaiting;
}
#endif

#ifndef _WIN32
// a password character from std::cin, where the choice before it ("p") was read: with
// sync_with_stdio(false) std::cin buffers what it reads, so getchar() would miss piped input that
// std::cin already holds. On a terminal the echo and the line editing are off while it is read (the
// typed characters print as *); a pipe or a file is read as it is. -1 at the end of the input.
class PasswordInput {
public:
    PasswordInput() : tty_(::isatty(STDIN_FILENO) == 1 && ::tcgetattr(STDIN_FILENO, &old_) == 0) {
        if (tty_) {
            termios raw = old_;
            raw.c_lflag &= ~(ICANON | ECHO);
            raw.c_cc[VMIN] = 1;
            raw.c_cc[VTIME] = 0;
            ::tcsetattr(STDIN_FILENO, TCSANOW, &raw);
        }
    }
    ~PasswordInput() {
        if (tty_) {
            ::tcsetattr(STDIN_FILENO, TCSANOW, &old_);
        }
    }
    PasswordInput(const PasswordInput&) = delete;
    PasswordInput& operator=(const PasswordInput&) = delete;

    int next() {
        const auto c = std::cin.get();
        return c == std::char_traits<char>::eof() ? -1 : static_cast<unsigned char>(c);
    }

private:
    termios old_{};
    bool tty_;
};
#endif

// prints the prompt once the terminal no longer echoes, so that nothing typed after it shows
template <typename T>
static bool readPasswordFromCin(T& mem, const char* prompt) {
    auto ptr = mem.data();
    unsigned char ch = 0;

#ifdef _WIN32
    const char BACKSPACE = 8;
    const char RETURN = 13;

    DWORD con_mode;
    DWORD dwRead;

    HANDLE hIn = GetStdHandle(STD_INPUT_HANDLE);

    GetConsoleMode(hIn, &con_mode);
    SetConsoleMode(hIn, con_mode & ~(ENABLE_ECHO_INPUT | ENABLE_LINE_INPUT));
    std::cout << prompt << std::flush;

    while (ReadConsoleA(hIn, &ch, 1, &dwRead, nullptr) && ch != RETURN) {
#else
    const char BACKSPACE = 127;
    const char RETURN = 10;

    PasswordInput input;
    std::cout << prompt << std::flush;
    int c = input.next();
    // the end of the choice's line ("p" and Enter), left in std::cin: not an empty password
    while (c == '\n' || c == '\r') {
        c = input.next();
    }
    for (; c != -1 && c != RETURN; c = input.next()) {
        ch = static_cast<unsigned char>(c);
        if (ch == '\r') {   // CRLF input
            continue;
        }
#endif
        if (ch == BACKSPACE) {
            if (ptr != mem.data()) {
                *(ptr--) = '\0';
                std::cout << "\b \b" << std::flush;
            }
        }
        else if ((size_t)(ptr - mem.data()) < (mem.size() - 1) && ch >= 32 && ch <= 126) {
            *(ptr++) = ch;
            std::cout << '*' << std::flush;
        }
        else
            break;
    }

    *ptr = '\0';
    std::cout << std::endl;

    const auto sz = strlen(mem.data());
    if (!sz)
        return false;

#ifdef _WIN32
    return ferror(stdin) == 0;
#else
    return !std::cin.bad();
#endif
}

static bool encryptWithPassword(const cscrypto::PrivateKey& sk, std::vector<uint8_t>& skBytes) {
    bool pGood = false;
    cscrypto::MemGuard<char, 256> pass;

    while (!pGood) {
        if (!readPasswordFromCin(pass, "Enter password: ")) {
            return false;
        }
        const auto pLen = strlen(pass.data());

        if (pLen < MIN_PASSWORD_LENGTH) {
            std::cout << "Password is too short, minimum length is " << MIN_PASSWORD_LENGTH << std::endl;
            continue;
        }
        else if (pLen > MAX_PASSWORD_LENGTH) {
            std::cout << "Password is too long, maximum length is " << MAX_PASSWORD_LENGTH << std::endl;
            continue;
        }

        cscrypto::MemGuard<char, 256> passConf;
        if (!readPasswordFromCin(passConf, "Confirm password: "))
            return false;

        if (strcmp(pass.data(), passConf.data()) != 0) {
            std::cout << "Passwords do not match" << std::endl;
            continue;
        }

        pGood = true;
    }

    skBytes = cs::keyfile::encrypt(sk, pass.data(), std::strlen(pass.data()));
    return !skBytes.empty();  // a failed derivation (e.g. no memory) never writes an empty key file
}

static bool getBufFromFile(std::string& buf) {
    std::string pathToFile;
    std::fstream f;
    while (!f.is_open()) {
        std::cout << "\nEnter path to file (will be used as cipher key): " << std::flush;
        std::cin >> pathToFile;
        f.open(pathToFile, std::fstream::binary | std::fstream::in);
        if (!f.is_open()) {
            std::cout << "Can't open file " << pathToFile
                      << ", try another? (y/n): " << std::flush;
            char choice = '\0';
            std::cin >> choice;
            if (choice != 'y') {
                return false;
            }
        }
    }
    // read straight into buf (no intermediate copy), which the caller wipes after use
    f.seekg(0, std::ios::end);
    const auto size = f.tellg();
    f.seekg(0, std::ios::beg);
    if (size < 0 || !f.good()) {
        return false;
    }
    buf.resize(static_cast<size_t>(size));
    if (!buf.empty() && !f.read(&buf[0], static_cast<std::streamsize>(buf.size()))) {
        sodium_memzero(&buf[0], buf.size());
        buf.clear();
        return false;
    }
    return true;
}

static void wipe(std::string& buf) {
    if (!buf.empty()) {
        sodium_memzero(&buf[0], buf.size());
    }
    buf.clear();
}

static bool encryptWithFile(const cscrypto::PrivateKey& sk, std::vector<uint8_t>& skBytes) {
    std::string buf;
    if (!getBufFromFile(buf)) {
        return false;
    }
    skBytes = cs::keyfile::encrypt(sk, buf.data(), buf.size());
    wipe(buf);
    return !skBytes.empty();  // a failed derivation (e.g. no memory) never writes an empty key file
}

static bool usePassword() {
    char choice = '\0';
    while (choice != 'p' && choice != 'f') {
        std::cout << "\nTo use password for encrytion/decryption press \"p\", to use file press \"f\": "
                  << std::flush;
        std::cin >> choice;
        if (!std::cin.good()) {   // the end of the input (a service, < /dev/null): the caller stops
            std::cout << std::endl;
            return false;
        }
        std::cout << std::endl;
    }
    if (choice == 'p') {
        return true;
    }
    return false;
}

static bool getEncryptedPrivateBytes(const cscrypto::PrivateKey& sk, std::vector<uint8_t>& skBytes) {
    if (!std::cin.good()) {
        return false;
    }
    const bool password = usePassword();
    if (!std::cin.good()) {
        return false;
    }
    if (password) {
        return encryptWithPassword(sk, skBytes);
    }
    return encryptWithFile(sk, skBytes);
}

// the encrypted key file's password (or key file), asked until it opens the key; an empty key when
// the input ends
static cscrypto::PrivateKey unlockWithPrompt(const cscrypto::Bytes& sk) {
    cscrypto::PrivateKey key;
    while (!key) {
        if (!std::cin.good()) {
            return cscrypto::PrivateKey();
        }
        const bool password = usePassword();
        if (!std::cin.good()) {
            return cscrypto::PrivateKey();
        }
        bool noMemory = false;
        if (password) {
            cscrypto::MemGuard<char, 256> pass;
            if (!readPasswordFromCin(pass, "Enter password: ")) {
                return cscrypto::PrivateKey();
            }
            std::cout << "Trying to open file..." << std::endl;
            key = cs::keyfile::decrypt(sk, pass.data(), std::strlen(pass.data()), &noMemory);
        }
        else {
            std::string buf;
            if (!getBufFromFile(buf)) {
                return cscrypto::PrivateKey();
            }
            key = cs::keyfile::decrypt(sk, buf.data(), buf.size(), &noMemory);
            wipe(buf);
        }

        if (noMemory) {   // asking again would fail the same way
            std::cout << "Could not open the key: not enough memory (the password check needs about 1 GB free)" << std::endl;
            return cscrypto::PrivateKey();
        }
        if (!key) {
            std::cout << "Incorrect password (or corrupted file)" << std::endl;
        }
    }
    return key;
}

static bool findWordInDictionary(const char* word, size_t& index) {
    using cscrypto::mnemonic::langs::en;
    bool found = false;
    for (size_t i = 0; i < en.size(); ++i) {
        if (std::strcmp(word, en[i]) == 0) {
            found = true;
            index = i;
        }
    }
    return found;
}

bool Config::enterWithSeed() {
    std::cout << "Type seed phrase (24 words devided with spaces):" << std::endl << std::flush;
    std::string seedPhrase;
    std::getline(std::cin, seedPhrase);
    std::stringstream ss(seedPhrase);
    cscrypto::mnemonic::WordList words;
    bool allValid = true;

    for (auto it = words.begin(); it != words.end(); ++it) {
        if (!ss) {
            allValid = false;
            break;
        }
        std::string word;
        ss >> word;
        size_t index;
        if (!findWordInDictionary(word.c_str(), index)) {
            allValid = false;
            break;
        }
        *it = cscrypto::mnemonic::langs::en[index];
    }

    if (!allValid) {
        cslog() << "Invalid seed phrase";
        return false;
    }
    auto ms = cscrypto::mnemonic::wordsToMasterSeed(words);
    auto keys = cscrypto::keys_derivation::deriveKeyPair(ms, DEFAULT_NODE_KEY_ID);
    publicKey_ = keys.first;
    privateKey_ = keys.second;
    return true;
}

void Config::showKeys(const std::string& pk58) {
    double secondsPassed = 0;
    double prevSec = 0;
    std::cout << "To show your keys not encrypted press \"s\"." << std::endl;
    std::cout << "Seconds left:" << std::endl;
    std::clock_t start = std::clock();
    while (secondsPassed < kTimeoutSeconds) {
        secondsPassed = static_cast<double>(std::clock() - start) / CLOCKS_PER_SEC;
        if (prevSec < secondsPassed) {
            std::cout << static_cast<int>(kTimeoutSeconds - secondsPassed) << "\r" << std::flush;
            prevSec = secondsPassed + 1;
        }
        if (_kbhit()) {
            if (_getch() == 's') {
                std::cout << "\n\nPress any key to continue...\n" << std::endl;
                auto sk = privateKey_.access();
                std::string sk58tmp = EncodeBase58(sk.data(), sk.data() + sk.size());
                std::cout << "PublicKey: " << pk58 << " PrivateKey: " << sk58tmp << std::flush;
                cscrypto::fillWithZeros(sk58tmp.data(), sk58tmp.size());
                _getch();
                std::cout << "\r" << std::string(cscrypto::kPrivateKeySize * 5, 'x') << std::endl
                          << std::flush;
                break;
            }
        }
    }
}

void Config::changePasswordOption(const std::string& pathToSk) {
    std::cout << "To change password press \"p\".\n" << std::flush;
    std::cout << "Seconds left:" << std::endl;
    double secondsPassed = 0;
    double prevSec = 0;
    std::clock_t start = std::clock();
    while (secondsPassed < kTimeoutSeconds) {
        secondsPassed = static_cast<double>(std::clock() - start) / CLOCKS_PER_SEC;

        if (prevSec < secondsPassed) {
            std::cout << static_cast<int>(kTimeoutSeconds - secondsPassed) << "\r" << std::flush;
            prevSec = secondsPassed + 1;
        }

        if (_kbhit()) {
            if (_getch() == 'p') {
                std::cout << "Encrypting the private key file with new password..." << std::endl;
                std::vector<uint8_t> skBytes;
                const bool encSucc = getEncryptedPrivateBytes(privateKey_, skBytes);
                if (encSucc) {
                    std::string sk58tmp = EncodeBase58(skBytes.data(), skBytes.data() + skBytes.size());
                    const bool written = writeKeyFile(pathToSk, sk58tmp);
                    cscrypto::fillWithZeros(const_cast<char*>(sk58tmp.data()), sk58tmp.size());
                    if (written) {
                        cslog() << "Key in " << pathToSk << " has been encrypted successfully";
                    }
                    else {
                        cserror() << "Could not write " << pathToSk << ": the key file was left as it was";
                    }
                } else {
                    cslog() << "Not encrypting the private key file due to errors";
                }
                break;
            }
        }
    }
}

/*private*/
bool Config::readKeys(const std::string& pathToPk, const std::string& pathToSk, const bool encrypt) {
    // First read private
    std::ifstream skFile(pathToSk);
    std::string pk58;
    bool callShowKeys = false;

    if (skFile.is_open()) {
        std::string sk58;
        std::vector<uint8_t> sk;

        std::getline(skFile, sk58);
        skFile.close();
        DecodeBase58(sk58, sk);

        bool encFlag = false;
        if (sk.size() < cscrypto::kPrivateKeySize) {
            cserror() << "Bad private key file in " << pathToSk;
            return false;
        }
        else if (sk.size() > cscrypto::kPrivateKeySize) {
            if (sk.size() != cs::keyfile::kEncryptedSize) {
                cserror() << "Bad private key file in " << pathToSk << " (" << sk.size() << " bytes)";
                return false;
            }
            encFlag = true;
            callShowKeys = true;
        }

        if (encFlag) {  // Check the encryption flag
            std::cout << "The key file seems to be encrypted" << std::endl;

            privateKey_ = unlockWithPrompt(sk);
            if (!privateKey_) {
                return false;
            }
            changePasswordOption(pathToSk);
        }
        else {
            privateKey_ = cscrypto::PrivateKey::readFromBytes(sk);

            if (!privateKey_) {
                cserror() << "Bad private key in " << pathToSk;
                return false;
            }

            cscrypto::fillWithZeros(sk.data(), sk.size());
            cscrypto::fillWithZeros(sk58.data(), sk58.size());

            if (encrypt) {
                callShowKeys = true;
                std::cout << "Encrypting the private key file..." << std::endl;
                std::vector<uint8_t> skBytes;
                const bool encSucc = getEncryptedPrivateBytes(privateKey_, skBytes);
                if (encSucc) {
                    std::string sk58tmp = EncodeBase58(skBytes.data(), skBytes.data() + skBytes.size());
                    const bool written = writeKeyFile(pathToSk, sk58tmp);
                    cscrypto::fillWithZeros(const_cast<char*>(sk58tmp.data()), sk58tmp.size());
                    if (written) {
                        cslog() << "Key in " << pathToSk << " has been encrypted successfully";
                    }
                    else {
                        cserror() << "Could not write " << pathToSk << ": the key file was left as it was";
                    }
                }
                else {
                    cslog() << "Not encrypting the private key file due to errors";
                }
            }
        }

        publicKey_ = cscrypto::getMatchingPublic(privateKey_);
        pk58 = EncodeBase58(publicKey_.data(), publicKey_.data() + publicKey_.size());
    }
    else {
        // No private key detected
        for (;;) {
            std::cout << "No suitable keys were found. Type \"g\" to generate or \"q\" to quit." << std::endl;
            char flag;
            std::cin >> flag;

            if (flag == 'g') {
                std::vector<uint8_t> skBytes;
                auto ms = cscrypto::keys_derivation::generateMasterSeed();
                auto keys = cscrypto::keys_derivation::deriveKeyPair(ms, DEFAULT_NODE_KEY_ID);
                privateKey_ = keys.second;
                publicKey_ = keys.first;

                std::cout << "\nSave this phrase to restore your keys in future, and press any key to continue:" << std::endl;
                auto words = cscrypto::mnemonic::masterSeedToWords(ms);
                for (auto w : words) {
                    std::cout << w << " ";
                }
                std::cout << std::flush;
                _getch();
                std::cout << "\r" << std::string(ms.size() * 10, 'x') << std::endl << std::flush;

                std::cout << "Choose your private key file encryption type (enter number):" << std::endl;
                std::cout << "[1] Encrypt with password (recommended)" << std::endl;
                std::cout << "[2] No encryption" << std::endl;
                std::cout << "[q] Quit" << std::endl;

                char sChoice = '\0';
                while (sChoice != '1' && sChoice != '2' && sChoice != 'q') {
                    std::cout << "Enter choice: " << std::flush;
                    std::cin >> sChoice;
                    if (!std::cin.good())
                        return false;
                }

                if (sChoice == 'q')
                    return false;
                else if (sChoice == '1') {
                    callShowKeys = true;
                    if (!getEncryptedPrivateBytes(privateKey_, skBytes))
                        return false;
                }
                else {
                    auto sk = privateKey_.access();
                    skBytes.assign(sk.data(), sk.data() + sk.size());
                }

                pk58 = EncodeBase58(publicKey_.data(), publicKey_.data() + publicKey_.size());
                std::string sk58 = EncodeBase58(skBytes.data(), skBytes.data() + skBytes.size());

                writeFile(pathToPk, pk58);
                const bool written = writeKeyFile(pathToSk, sk58);

                // Just in case...
                cscrypto::fillWithZeros(const_cast<char*>(sk58.data()), sk58.size());
                cscrypto::fillWithZeros(const_cast<uint8_t*>(skBytes.data()), skBytes.size());

                if (!written) {
                    cserror() << "Could not write " << pathToSk << ": keep the seed phrase above to restore the key";
                    return false;
                }

                cslog() << "Keys generated";
                break;
            }
            else if (flag == 'q')
                return false;
        }
    }

    // Okay so by now we have both public and private key fields filled up
    std::ifstream pkFile(pathToPk);
    bool pkGood = false;

    if (pkFile.is_open()) {
        std::string pkFileCont;
        std::getline(pkFile, pkFileCont);
        pkFile.close();

        pkGood = (pkFileCont == pk58);
    }

    if (!pkGood) {
        std::cout << "The PUBLIC key file not found or doesn't contain a valid key (matching the provided private key). Type \"f\" to rewrite the PUBLIC key file." << std::endl;
        char flag;
        std::cin >> flag;
        if (flag == 'f')
            writeFile(pathToPk, pk58);
        else
            return false;
    }

    if (callShowKeys) {
        showKeys(pk58);
    }

    return true;
}

/*public*/
int Config::decryptKeyFile(const po::variables_map& vm) {
    const std::string pathToPk = getArgFromCmdLine(vm, ARG_NAME_PUBLIC_KEY_FILE, DEFAULT_PATH_TO_PUBLIC_KEY);
    const std::string pathToSk = getArgFromCmdLine(vm, ARG_NAME_PRIVATE_KEY_FILE, DEFAULT_PATH_TO_PRIVATE_KEY);
    const auto unlock = [&pathToSk](const cscrypto::Bytes& sk) {
        std::cout << pathToSk << " is encrypted: its password turns it into the plain key" << std::endl;
        return unlockWithPrompt(sk);
    };
    const auto r = cs::keyfile::toPlain(pathToPk, pathToSk, unlock, cs::keyfile::timestamp());
    using cs::keyfile::ToPlain;
    switch (r.status) {
        case ToPlain::Done:
            std::cout << pathToSk << " is now in clear (address " << r.address << "); the encrypted original is kept as " << r.backup << std::endl;
            std::cout << "Keep an offline copy of the original, never run two nodes with one key, and remember that the plain key is as safe as this machine." << std::endl;
            return EXIT_SUCCESS;
        case ToPlain::AlreadyPlain:
            std::cout << pathToSk << " is already in clear (address " << r.address << "): nothing to do" << std::endl;
            return EXIT_SUCCESS;
        case ToPlain::NoPrivateFile:
            std::cout << "No private key file " << pathToSk << " (set it with --private-key-file)" << std::endl;
            break;
        case ToPlain::BadPrivateFile:
            std::cout << pathToSk << " holds neither a plain key nor a key encrypted by the node: nothing changed" << std::endl;
            break;
        case ToPlain::NoPublicFile:
            std::cout << "No public key file " << pathToPk << " next to the encrypted key (set it with --public-key-file): nothing changed" << std::endl;
            break;
        case ToPlain::Cancelled:
            std::cout << "Cancelled: the key was not opened, nothing changed" << std::endl;
            break;
        case ToPlain::PublicMismatch:
            std::cout << "The key in " << pathToSk << " is address " << r.address << ", but " << pathToPk
                      << " holds another public key: nothing changed (copy NodePublic.txt and NodePrivate.txt of the same node)" << std::endl;
            break;
        case ToPlain::BackupFailed:
            std::cout << "Could not keep a copy of the encrypted " << pathToSk << " next to it (is the folder writable?): nothing changed" << std::endl;
            break;
        case ToPlain::WriteFailed:
            std::cout << "Could not write " << pathToSk << ": it is still encrypted, as it was (a copy is in " << r.backup << ")" << std::endl;
            break;
    }
    return EXIT_FAILURE;
}

/*public*/
bool Config::readKeys(const po::variables_map& vm) {
    return readKeys(getArgFromCmdLine(vm, ARG_NAME_PUBLIC_KEY_FILE, DEFAULT_PATH_TO_PUBLIC_KEY),
        getArgFromCmdLine(vm, ARG_NAME_PRIVATE_KEY_FILE, DEFAULT_PATH_TO_PRIVATE_KEY), vm.count(ARG_NAME_ENCRYPT_KEY_FILE));
}

Config Config::readFromFile(const std::string& fileName) {
    Config result;

    boost::property_tree::ptree config;

    try {
        auto ext = boost::filesystem::extension(fileName);
        boost::algorithm::to_lower(ext);
        if (ext == "json") {
            boost::property_tree::read_json(fileName, config);
        }
        else if (ext == "xml") {
            boost::property_tree::read_xml(fileName, config);
        }
        else {
            boost::property_tree::read_ini(fileName, config);
        }

        result.inputEp_ = readEndpoint(config, BLOCK_NAME_HOST_INPUT);

        if (config.count(BLOCK_NAME_HOST_OUTPUT)) {
            result.outputEp_ = readEndpoint(config, BLOCK_NAME_HOST_OUTPUT);

            result.twoSockets_ = true; /*(result.outputEp_.ip != result.inputEp_.ip ||
                                         result.outputEp_.port != result.inputEp_.port);*/
        }
        else {
            result.twoSockets_ = false;
        }

        const boost::property_tree::ptree& params = config.get_child(BLOCK_NAME_PARAMS);

        result.ipv6_ = !(params.count(PARAM_NAME_USE_IPV6) && params.get<std::string>(PARAM_NAME_USE_IPV6) == "false");

        if (params.count(PARAM_NAME_TRAVERSE_NAT)) {
            result.traverseNAT_ = (params.get<std::string>(PARAM_NAME_TRAVERSE_NAT) == "true");
        }

        if (params.count(PARAM_NAME_DAEMON_MODE)) {
            result.daemonMode_ = (params.get<std::string>(PARAM_NAME_DAEMON_MODE) == "true");
        }

        result.minNeighbours_ = params.count(PARAM_NAME_MIN_NEIGHBOURS) ? params.get<uint32_t>(PARAM_NAME_MIN_NEIGHBOURS) : DEFAULT_MIN_NEIGHBOURS;
        result.maxNeighbours_ = params.count(PARAM_NAME_MAX_NEIGHBOURS) ? params.get<uint32_t>(PARAM_NAME_MAX_NEIGHBOURS) : DEFAULT_MAX_NEIGHBOURS;
        result.restrictNeighbours_ = params.count(PARAM_NAME_RESTRICT_NEIGHBOURS) ? params.get<bool>(PARAM_NAME_RESTRICT_NEIGHBOURS) : false;

        if (result.maxNeighbours_ > Neighbourhood::kMaxNeighbours) {
            // see neighbourhood.hpp, some containers are of static size
            result.maxNeighbours_ = Neighbourhood::kMaxNeighbours;
        }

        if (params.count(PARAM_NAME_COMPATIBLE_VERSION)) {
            result.compatibleVersion_ = params.get<bool>(PARAM_NAME_COMPATIBLE_VERSION);
        }

        result.maxUncorrectedBlock_ = params.count(PARAM_NAME_MAX_UNCORRECTED_BLOCK) ? params.get<uint64_t>(PARAM_NAME_MAX_UNCORRECTED_BLOCK) : DEFAULT_MAX_UNCORRECTED_BLOCK;
        readRollbackGuardSettings(params, result.maxAutoRollbackDepth_, result.allowDeepRollback_);
        result.generateFork_ = params.count(PARAM_NAME_GENERATE_FORK) ? params.get<bool>(PARAM_NAME_GENERATE_FORK) : false;

        if (params.count(PARAM_NAME_SYNC_ON)) {
            result.sync_on_ = params.get<bool>(PARAM_NAME_SYNC_ON);
        }

        if (params.count(PARAM_NAME_IDLE_MODE)) {
            result.idleMode_ = params.get<bool>(PARAM_NAME_IDLE_MODE);
        }

        result.connectionBandwidth_ = params.count(PARAM_NAME_CONNECTION_BANDWIDTH) ? params.get<uint64_t>(PARAM_NAME_CONNECTION_BANDWIDTH) : DEFAULT_CONNECTION_BANDWIDTH;
        result.observerWaitTime_ = params.count(PARAM_NAME_OBSERVER_WAIT_TIME) ? params.get<uint64_t>(PARAM_NAME_OBSERVER_WAIT_TIME) : DEFAULT_OBSERVER_WAIT_TIME;
        result.roundElapseTime_ = params.count(PARAM_NAME_ROUND_ELAPSE_TIME) ? params.get<uint64_t>(PARAM_NAME_ROUND_ELAPSE_TIME) : DEFAULT_ROUND_ELAPSE_TIME;
        result.storeBlockElapseTime_ = params.count(PARAM_NAME_STORE_BLOCK_ELAPSE_TIME) ? params.get<uint64_t>(PARAM_NAME_STORE_BLOCK_ELAPSE_TIME) : DEFAULT_STORE_BLOCK_ELAPSE_TIME;

        if (config.count(BLOCK_NAME_HOST_ADDRESS)) {
            result.hostAddressEp_ = readEndpoint(config, BLOCK_NAME_HOST_ADDRESS);
            result.symmetric_ = false;
        }
        else {
            result.symmetric_ = true;
        }

        result.hostsFileName_ = params.get<std::string>(PARAM_NAME_HOSTS_FILENAME);

        std::string initTrustedFileName;
        try {
            initTrustedFileName = params.get<std::string>(PARAM_NAME_INITIAL_TRUSTED);
        } catch (...) {}

        std::string line;

        std::ifstream hostsFile;
        hostsFile.exceptions(std::ifstream::failbit);
        try {
            hostsFile.open(result.hostsFileName_);
        }
        catch (std::ios_base::failure& fail) {
            cserror() << "failed to open file " << result.hostsFileName_;
            throw fail;
        }
        hostsFile.exceptions(std::ifstream::goodbit);

        while (getline(hostsFile, line)) {
            if (!line.empty()) {
                result.bList_.push_back(EndpointData::fromString(line));
            }
        }

        if (result.bList_.empty()) {
            throw std::length_error("No hosts specified");
        }

        hostsFile.close();
        hostsFile.open(initTrustedFileName);

        cs::Bytes bytes;
        while (getline(hostsFile, line)) {
            if (!line.empty() && DecodeBase58(line, bytes)) {
                cs::PublicKey key;
                std::copy(bytes.begin(), bytes.end(), key.begin());
                result.initialConfidants_.push_back(key);
            }
        }

        if (result.initialConfidants_.empty()) {
            csdebug() << "No initial confidants specified.";
        }

        if (params.count(PARAM_NAME_SYNC_CONTRACT_EXECUTION) > 0) {
            result.syncContractExecution_ = params.get<bool>(PARAM_NAME_SYNC_CONTRACT_EXECUTION);
        }
        if (params.count(PARAM_NAME_BANNER) > 0) {
            const std::string banner = params.get<std::string>(PARAM_NAME_BANNER);
            result.startupBanner_ = !(banner == "off" || banner == "false" || banner == "0" || banner == "no");
        }
        if (params.count(PARAM_NAME_ALWAYS_EXECUTE_CONTRACTS) > 0) {
            result.alwaysExecuteContracts_ = params.get<bool>(PARAM_NAME_ALWAYS_EXECUTE_CONTRACTS);
        }
        if (params.count(PARAM_NAME_MIN_COMPATIBLE_VERSION) > 0) {
            result.minCompatibleVersion_ = params.get<NodeVersion>(PARAM_NAME_MIN_COMPATIBLE_VERSION);
        }

        result.setLoggerSettings(config);
        result.readPoolSynchronizerData(config);
        result.readStorageData(config);
        result.snapshotData_ = parseSnapshotData(config);
        // the list file next to config.ini (absolute: the working directory plays no part)
        const auto configPath = boost::filesystem::absolute(boost::filesystem::path(fileName));
        result.communityBootstrapData_ = parseCommunityBootstrapData(config, configPath.parent_path().string());
        result.readApiData(config);
        result.readConveyerData(config);
        result.readEventsReportData(config);

        result.good_ = true;
    }
    catch (boost::property_tree::ini_parser_error& e) {
        cserror() << "Couldn't read config file \"" << fileName << "\": " << e.what();
        result.good_ = false;
    }
    catch (boost::property_tree::ptree_bad_data& e) {
        cserror() << e.what() << ": " << e.data<std::string>();
    }
    catch (boost::property_tree::ptree_error& e) {
        cserror() << "Errors in config file: " << e.what();
    }
    catch (std::invalid_argument& e) {
        cserror() << "Parsing error at \"" << e.what() << "\".";
    }
    catch (std::ifstream::failure& e) {
        cserror() << "Cannot open file: " << e.what();
    }
    catch (std::exception& e) {
        cserror() << e.what();
    }
    catch (...) {
        cserror() << "Errors in config file";
    }

    return result;
}

void Config::setLoggerSettings(const boost::property_tree::ptree& config) {
    boost::property_tree::ptree settings;
    auto core = config.get_child_optional("Core");
    if (core) {
        settings.add_child("Core", *core);
    }
    auto sinks = config.get_child_optional("Sinks");
    if (sinks) {
        for (const auto& val : *sinks) {
            settings.add_child(boost::property_tree::ptree::path_type("Sinks." + val.first, '/'), val.second);
        }
    }
    for (const auto& item : config) {
        if (item.first.find("Sinks.") == 0)
            settings.add_child(boost::property_tree::ptree::path_type(item.first, '/'), item.second);
    }
    std::stringstream ss;
    boost::property_tree::write_ini(ss, settings);
    loggerSettings_ = boost::log::parse_settings(ss);
}

void Config::readPoolSynchronizerData(const boost::property_tree::ptree& config) {
    const std::string& block = BLOCK_NAME_POOL_SYNC;

    if (!config.count(block)) {
        return;
    }

    const boost::property_tree::ptree& data = config.get_child(block);

    checkAndSaveValue(data, block, PARAM_NAME_POOL_SYNC_POOLS_COUNT, poolSyncData_.blockPoolsCount);
    checkAndSaveValue(data, block, PARAM_NAME_POOL_SYNC_SEQ_VERIF_FREQ, poolSyncData_.sequencesVerificationFrequency);
}

void Config::readStorageData(const boost::property_tree::ptree& config) {
    const std::string& block = BLOCK_NAME_STORAGE;

    if (!config.count(block)) {
        return;   // keep defaults
    }

    const boost::property_tree::ptree& data = config.get_child(block);
    checkAndSaveValue(data, block, PARAM_NAME_STORAGE_CHECKPOINT_KEEP, storageData_.checkpointKeep);
    checkAndSaveValue(data, block, PARAM_NAME_STORAGE_CHECKPOINT_EVERY, storageData_.checkpointEvery);
    if (storageData_.checkpointEvery > 0 && storageData_.checkpointEvery < 1000) {
        cswarning() << "config: checkpoint_every=" << storageData_.checkpointEvery << " is too low, clamping to 1000";
        storageData_.checkpointEvery = 1000;
    }
    checkAndSaveValue(data, block, PARAM_NAME_STORAGE_CHECKPOINT_EVERY_MINUTES, storageData_.checkpointEveryMinutes);
    checkAndSaveValue(data, block, PARAM_NAME_STORAGE_PRUNE_KEEP_BLOCKS, storageData_.pruneKeepBlocks);
    checkAndSaveValue(data, block, "async_write_queue_size", storageData_.asyncWriteQueueSize);
    checkAndSaveValue(data, block, "write_batch_size",       storageData_.writeBatchSize);
    checkAndSaveValue(data, block, "db_backend",             storageData_.dbBackend);
    checkAndSaveValue(data, block, "rocksdb_block_cache_mb", storageData_.rocksdbBlockCacheMb);
    checkAndSaveValue(data, block, "rocksdb_memtable_mb",    storageData_.rocksdbMemtableMb);
    readBackfillSettings(data, storageData_);
    // block_db=lmdb (community releases before RocksDB) means db_backend=lmdb, unless db_backend is set
    if (data.count(PARAM_NAME_STORAGE_BLOCK_DB) && !data.count("db_backend")) {
        storageData_.dbBackend = data.get<std::string>(PARAM_NAME_STORAGE_BLOCK_DB);
    }
    if (storageData_.dbBackend == "rocks") {
        storageData_.dbBackend = "rocksdb";
    }
    if (storageData_.dbBackend != "berkeleydb" && storageData_.dbBackend != "rocksdb" && storageData_.dbBackend != "lmdb") {
        cswarning() << "config: unknown db_backend=" << storageData_.dbBackend << ", using berkeleydb";
        storageData_.dbBackend = "berkeleydb";
    }
    if (storageData_.pruneKeepBlocks > 0) {
        // contracts refer to blocks up to 100 rounds back; keep a margin above that
        if (storageData_.pruneKeepBlocks < 200) {
            cswarning() << "config: prune_keep_blocks=" << storageData_.pruneKeepBlocks << " is too low, raising to 200";
            storageData_.pruneKeepBlocks = 200;
        }
        // pruning follows the periodic checkpoints and keeps the previous one usable
        if (storageData_.checkpointEvery == 0) {
            cswarning() << "config: prune_keep_blocks needs checkpoint_every, pruning is off";
            storageData_.pruneKeepBlocks = 0;
        }
        if (storageData_.checkpointKeep < 2) {
            cswarning() << "config: prune_keep_blocks keeps at least 2 checkpoints, raising checkpoint_keep to 2";
            storageData_.checkpointKeep = 2;
        }
    }
}

void Config::readRollbackGuardSettings(const boost::property_tree::ptree& params, uint64_t& maxDepth, bool& allowDeep) {
    maxDepth = params.count(PARAM_NAME_MAX_AUTO_ROLLBACK) ? params.get<uint64_t>(PARAM_NAME_MAX_AUTO_ROLLBACK) : DEFAULT_MAX_AUTO_ROLLBACK;
    allowDeep = params.count(PARAM_NAME_ALLOW_DEEP_ROLLBACK) ? params.get<bool>(PARAM_NAME_ALLOW_DEEP_ROLLBACK) : false;
}

void Config::readBackfillSettings(const boost::property_tree::ptree& data, StorageData& storage) {
    if (data.count("backfill")) {
        const auto text = data.get<std::string>("backfill");
        if (text == "on" || text == "true" || text == "1") {
            storage.backfill = true;
        }
        else if (text == "off" || text == "false" || text == "0") {
            storage.backfill = false;
        }
        else {
            cswarning() << "config: [storage] backfill=" << text << " is not on or off, using " << (storage.backfill ? "on" : "off");
        }
    }
    // false: missing, or not a number (a warning, the value as it was, or `fallback` when given)
    auto number = [&data](const char* key, size_t& value, size_t min, size_t max, const char* fallback = nullptr) {
        if (!data.count(key)) {
            return false;
        }
        const auto text = data.get<std::string>(key);
        try {
            size_t used = 0;
            const unsigned long long parsed = std::stoull(text, &used);
            if (used == text.size() && text.find('-') == std::string::npos) {
                const auto clamped = std::clamp<unsigned long long>(parsed, min, max);
                if (clamped != parsed) {
                    cswarning() << "config: [storage] " << key << "=" << text << " is not in [" << min << ", " << max << "], using " << clamped;
                }
                value = static_cast<size_t>(clamped);
                return true;
            }
        }
        catch (const std::exception&) {
        }
        if (fallback) {
            cswarning() << "config: [storage] " << key << "=" << text << " is not a number, using " << fallback;
        }
        else {
            cswarning() << "config: [storage] " << key << "=" << text << " is not a number, using " << value;
        }
        return false;
    };
    number("backfill_batch", storage.backfillBatch, 1, 1000);
    number("backfill_rate", storage.backfillRate, 0, 1'000'000);
    number("backfill_store_per_turn", storage.backfillStorePerTurn, 1, 1000);
    number("backfill_turn_budget_ms", storage.backfillTurnBudgetMs, 0, 1000);
    number("backfill_idle_turn_budget_ms", storage.backfillIdleTurnBudgetMs, 0, 1000);
    size_t threads = 0;
    if (number("backfill_verify_threads", threads, 0, 16, "the default (min(4, cores - 1))")) {
        storage.backfillVerifyThreads = threads;
    }
}

namespace {
// a [snapshot] number: the default and a warning when it is not a number or out of [min, max]
template <typename T>
void readSnapshotNumber(const boost::property_tree::ptree& data, const std::string& key, T& value, T min, T max) {
    if (!data.count(key)) {
        return;
    }
    const auto text = data.get<std::string>(key);
    try {
        size_t used = 0;
        const unsigned long long parsed = std::stoull(text, &used);
        if (used == text.size() && text.find('-') == std::string::npos && parsed >= min && parsed <= max) {
            value = static_cast<T>(parsed);
            return;
        }
    }
    catch (const std::exception&) {
    }
    cswarning() << "config: [snapshot] " << key << "=" << text << " is not in [" << min << ", " << max << "], using " << value;
}

void readSnapshotBool(const boost::property_tree::ptree& data, const std::string& key, bool& value) {
    if (!data.count(key)) {
        return;
    }
    const auto text = data.get<std::string>(key);
    if (text == "true" || text == "1" || text == "on") {
        value = true;
    }
    else if (text == "false" || text == "0" || text == "off") {
        value = false;
    }
    else {
        cswarning() << "config: [snapshot] " << key << "=" << text << " is not true or false, using " << (value ? "true" : "false");
    }
}

void readSnapshotChoice(const boost::property_tree::ptree& data, const std::string& key, std::string& value,
                        std::initializer_list<const char*> choices) {
    if (!data.count(key)) {
        return;
    }
    const auto text = data.get<std::string>(key);
    for (const char* choice : choices) {
        if (text == choice) {
            value = text;
            return;
        }
    }
    cswarning() << "config: [snapshot] " << key << "=" << text << " is not a known value, using " << value;
}
}  // namespace

SnapshotData Config::parseSnapshotData(const boost::property_tree::ptree& config) {
    SnapshotData result;
    if (!config.count(BLOCK_NAME_SNAPSHOT)) {
        return result;
    }
    const boost::property_tree::ptree& data = config.get_child(BLOCK_NAME_SNAPSHOT);
    static const std::set<std::string> known = {
        "serve", "serve_rate_kbps", "serve_max_peers", "snapshot_blocks", "fetch", "fetch_wait",
        "fetch_fallback", "min_sources", "sources", "sources_file", "fetch_rate_kbps"};
    for (const auto& [key, value] : data) {
        if (!known.count(key)) {
            cswarning() << "config: [snapshot] " << key << " is not a setting of this version, ignored";
        }
    }
    readSnapshotBool(data, "serve", result.serve);
    readSnapshotNumber<size_t>(data, "serve_rate_kbps", result.serveRateKbps, 0, 10'000'000);
    readSnapshotNumber<size_t>(data, "serve_max_peers", result.serveMaxPeers, 1, 64);
    readSnapshotNumber<size_t>(data, "snapshot_blocks", result.snapshotBlocks, 1, 10'000'000);
    readSnapshotChoice(data, "fetch", result.fetch, {"auto", "off"});
    readSnapshotNumber<size_t>(data, "fetch_wait", result.fetchWait, 0, 86'400);
    readSnapshotChoice(data, "fetch_fallback", result.fetchFallback, {"sync", "wait"});
    readSnapshotNumber<size_t>(data, "min_sources", result.minSources, 1, 20);
    if (data.count("sources")) {
        std::vector<std::string> keys;
        boost::split(keys, data.get<std::string>("sources"), boost::is_any_of(", \t"), boost::token_compress_on);
        for (const auto& key : keys) {
            if (key.empty()) {
                continue;
            }
            std::vector<uint8_t> bytes;
            if (!DecodeBase58(key, bytes) || bytes.size() != cscrypto::kPublicKeySize) {
                cswarning() << "config: [snapshot] sources: " << key << " is not a node key, ignored";
                continue;
            }
            cs::PublicKey publicKey;
            std::copy(bytes.begin(), bytes.end(), publicKey.begin());
            if (std::find(result.sources.begin(), result.sources.end(), publicKey) == result.sources.end()) {
                result.sources.push_back(publicKey);
            }
        }
    }
    // an empty value is meaningful here: no sources file
    if (data.count("sources_file")) {
        result.sourcesFile = data.get<std::string>("sources_file");
    }
    readSnapshotNumber<size_t>(data, "fetch_rate_kbps", result.fetchRateKbps, 0, 10'000'000);
    return result;
}

const char* const kCommunityBootstrapFile = "community_bootstrap.txt";

namespace {
// adds the base58 node keys of text (comma, space or tab separated) to keys, once each
void addCommunityKeys(const std::string& text, const std::string& where, std::vector<cs::PublicKey>& keys) {
    std::vector<std::string> words;
    boost::split(words, text, boost::is_any_of(", \t\r"), boost::token_compress_on);
    for (const auto& word : words) {
        if (word.empty()) {
            continue;
        }
        std::vector<uint8_t> bytes;
        if (!DecodeBase58(word, bytes) || bytes.size() != cscrypto::kPublicKeySize) {
            cswarning() << "config: [community_bootstrap] " << where << ": " << word << " is not a node key, ignored";
            continue;
        }
        cs::PublicKey publicKey;
        std::copy(bytes.begin(), bytes.end(), publicKey.begin());
        if (std::find(keys.begin(), keys.end(), publicKey) == keys.end()) {
            keys.push_back(publicKey);
        }
    }
}
}  // namespace

CommunityBootstrapData Config::parseCommunityBootstrapData(const boost::property_tree::ptree& config, const std::string& configDir) {
    CommunityBootstrapData result;
    static const boost::property_tree::ptree kEmpty;
    const bool hasSection = config.count(BLOCK_NAME_COMMUNITY_BOOTSTRAP) > 0;
    const boost::property_tree::ptree& data = hasSection ? config.get_child(BLOCK_NAME_COMMUNITY_BOOTSTRAP) : kEmpty;
    static const std::set<std::string> known = {"enabled", "confidants", "confidants_file", "stall_minutes"};
    for (const auto& [key, value] : data) {
        if (!known.count(key)) {
            cswarning() << "config: [community_bootstrap] " << key << " is not a setting of this version, ignored";
        }
    }
    if (data.count("stall_minutes")) {
        const auto text = data.get<std::string>("stall_minutes");
        try {
            size_t pos = 0;
            const unsigned long long value = std::stoull(text, &pos);
            if (pos != text.size() || value < 1 || value > 10'080) {
                throw std::out_of_range(text);
            }
            result.stallMinutes = static_cast<size_t>(value);
        }
        catch (const std::exception&) {
            cswarning() << "config: [community_bootstrap] stall_minutes=" << text << " is not 1..10080, using " << result.stallMinutes;
        }
    }
    if (data.count("enabled")) {
        std::string text = data.get<std::string>("enabled");
        boost::algorithm::to_lower(text);
        boost::algorithm::trim(text);
        if (text == "false" || text == "off" || text == "no" || text == "0") {
            result.enabled = false;
        }
        else if (!(text == "true" || text == "on" || text == "yes" || text == "1")) {
            cswarning() << "config: [community_bootstrap] enabled=" << text << " is not true or false, taken as true";
        }
    }
    if (!result.enabled) {
        result.source = "[community_bootstrap] enabled=false";
        return result;
    }
    // the list of config.ini wins; an empty one turns the fallback off
    if (data.count("confidants")) {
        addCommunityKeys(data.get<std::string>("confidants"), "confidants", result.confidants);
        result.source = result.confidants.empty() ? "no valid key in [community_bootstrap] confidants= of config.ini"
                                                  : "[community_bootstrap] confidants= of config.ini";
        return result;
    }
    const std::string name = data.count("confidants_file") ? data.get<std::string>("confidants_file") : std::string(kCommunityBootstrapFile);
    if (name.empty()) {
        result.source = "[community_bootstrap] confidants_file= names no file";
        return result;
    }
    if (configDir.empty()) {
        result.source = "the folder of config.ini is not known";
        return result;
    }
    // a relative name is in the folder of config.ini, not in the working directory
    boost::filesystem::path path(name);
    if (path.is_relative()) {
        path = boost::filesystem::path(configDir) / path;
    }
    const std::string file = path.string();
    std::ifstream in(file);
    if (!in) {
        result.source = "no " + file;
        return result;
    }
    // one or more keys per line; # starts a comment; a UTF-8 byte order mark at the start is skipped
    std::string line;
    bool first = true;
    while (std::getline(in, line)) {
        if (first && line.rfind("\xEF\xBB\xBF", 0) == 0) {
            line.erase(0, 3);
        }
        first = false;
        const auto hash = line.find('#');
        if (hash != std::string::npos) {
            line.erase(hash);
        }
        addCommunityKeys(line, file, result.confidants);
    }
    result.source = result.confidants.empty() ? "no valid key in " + file : file;
    return result;
}

void Config::readApiData(const boost::property_tree::ptree& config) {
    if (!config.count(BLOCK_NAME_API)) {
        return;
    }

    const boost::property_tree::ptree& data = config.get_child(BLOCK_NAME_API);

    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_API_PORT, apiData_.port);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_AJAX_PORT, apiData_.ajaxPort);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_DIAG_PORT, apiData_.diagPort);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_PORT, apiData_.executorPort);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_SEND_TIMEOUT, apiData_.executorSendTimeout);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_RECEIVE_TIMEOUT, apiData_.executorReceiveTimeout);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_RUN_DELAY, apiData_.executorRunDelay);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_BACKGROUND_THREAD_DELAY, apiData_.executorBackgroundThreadDelay);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_CHECK_VERSION_DELAY, apiData_.executorCheckVersionDelay);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_MULTI_INSTANCE, apiData_.executorMultiInstance);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_TOKENS_CACHE, apiData_.tokensCache);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_SERVER_SEND_TIMEOUT, apiData_.serverSendTimeout);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_SERVER_RECEIVE_TIMEOUT, apiData_.serverReceiveTimeout);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_AJAX_SERVER_SEND_TIMEOUT, apiData_.ajaxServerSendTimeout);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_AJAX_SERVER_RECEIVE_TIMEOUT, apiData_.ajaxServerReceiveTimeout);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_APIEXEC_PORT, apiData_.apiexecPort);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_VERSION_COMMIT_MIN, apiData_.executorCommitMin);
    checkAndSaveValue(data, BLOCK_NAME_API, PARAM_NAME_EXECUTOR_VERSION_COMMIT_MAX, apiData_.executorCommitMax);


    cslog() << "[configInfo]: commitMin_: " << apiData_.executorCommitMin << ", commitMax_: " << apiData_.executorCommitMax;
    if (data.count(PARAM_NAME_EXECUTOR_IP)) {
        apiData_.executorHost = data.get<std::string>(PARAM_NAME_EXECUTOR_IP);
    }

    if (data.count(PARAM_NAME_EXECUTOR_CMDLINE)) {
        apiData_.executorCmdLine = data.get<std::string>(PARAM_NAME_EXECUTOR_CMDLINE);
    }

    if (data.count(PARAM_NAME_JPS_COMMAND_LINE)) {
        apiData_.jpsCmdLine = data.get<std::string>(PARAM_NAME_JPS_COMMAND_LINE);
    }
}

void Config::readConveyerData(const boost::property_tree::ptree& config) {
    if (!config.count(BLOCK_NAME_CONVEYER)) {
        return;
    }

    const boost::property_tree::ptree& data = config.get_child(BLOCK_NAME_CONVEYER);

    checkAndSaveValue(data, BLOCK_NAME_CONVEYER, PARAM_NAME_CONVEYER_MAX_PACKET_LIFETIME, conveyerData_.maxPacketLifeTime);
}

void Config::readEventsReportData(const boost::property_tree::ptree& config) {
    if (config.count(BLOCK_NAME_EVENT_REPORTER) == 0) {
        eventsReport_.is_active = false;
        return;
    }

    const boost::property_tree::ptree& data = config.get_child(BLOCK_NAME_EVENT_REPORTER);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_ACTIVE, eventsReport_.is_active);
    if (!eventsReport_.is_active) {
        return;
    }

    if (data.count(PARAM_NAME_EVENTS_COLLECTOR_ID)) {
        eventsReport_.collector_id = data.get<std::string>(PARAM_NAME_EVENTS_COLLECTOR_ID);
    }
    if (eventsReport_.collector_id.empty()) {
        eventsReport_.is_active = false;
        return;
    }
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_CONSENSUS_LIAR, eventsReport_.consensus_liar);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_CONSENSUS_SILENT, eventsReport_.consensus_silent);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_CONSENSUS_FAILED, eventsReport_.consensus_failed);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_CONTRACTS_LIAR, eventsReport_.contracts_liar);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_CONTRACTS_SILENT, eventsReport_.contracts_silent);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_CONTRACTS_FAILED, eventsReport_.contracts_failed);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_ADD_GRAY_LIST, eventsReport_.add_to_gray_list);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_ERASE_GRAY_LIST, eventsReport_.erase_from_gray_list);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_REJECT_TRANSACTION, eventsReport_.reject_transaction);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_REJECT_CONTRACT_EXECUTION, eventsReport_.reject_contract_execution);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_REJECT_CONTRACT_CONSENSUS, eventsReport_.reject_contract_consensus);
    checkAndSaveValue(data, BLOCK_NAME_EVENT_REPORTER, PARAM_NAME_EVENTS_ALARM_INVALID_BLOCK, eventsReport_.alarm_invalid_block);
}

template <typename T>
bool Config::checkAndSaveValue(const boost::property_tree::ptree& data, const std::string& block, const std::string& param, T& value) {
    if (data.count(param)) {
        const auto readValue = std::is_same_v<T, bool> ? data.get<bool>(param) : data.get<T>(param);
        const auto max = static_cast<T>(cs::getMax(value));
        const auto min = static_cast<T>(cs::getMin(value));

        if (readValue > max || readValue < min) {
            std::cout << "[warning] Config.ini> Please, check the block: [" << block << "], so that param: [" << param << "],  will be: [" << cs::numeric_cast<T>(min) << ", "
                      << cs::numeric_cast<T>(max) << "]" << std::endl;
            return false;
        }
        value = cs::numeric_cast<T>(readValue);
        return true;
    }
    return false;
}

bool Config::checkAndSaveValue(const boost::property_tree::ptree& data, const std::string& block, const std::string& param, std::string& value) {
    if (data.count(param)) {
        auto readValue = data.get<std::string>(param);
        if (readValue.empty()) {
            std::cout << "[warning] Config.ini> Please, check the block: [" << block << "], so that param: [" << param << "] is empty" << std::endl;
            return false;
        }
        value = std::move(readValue);
        return true;
    }
    return false;
}

bool operator==(const EndpointData& lhs, const EndpointData& rhs) {
    return lhs.ip == rhs.ip &&
           lhs.port == rhs.port &&
           lhs.ipSpecified == rhs.ipSpecified;
}

bool operator!=(const EndpointData& lhs, const EndpointData& rhs) {
    return !(lhs == rhs);
}

bool operator==(const PoolSyncData& lhs, const PoolSyncData& rhs) {
    return lhs.blockPoolsCount == rhs.blockPoolsCount &&
           lhs.sequencesVerificationFrequency && rhs.sequencesVerificationFrequency;
}

bool operator!=(const PoolSyncData& lhs, const PoolSyncData& rhs) {
    return !(lhs == rhs);
}

bool operator==(const ApiData& lhs, const ApiData& rhs) {
    return lhs.port == rhs.port &&
           lhs.ajaxPort == rhs.ajaxPort &&
           lhs.executorPort == rhs.executorPort &&
           lhs.apiexecPort == rhs.apiexecPort &&
           lhs.executorSendTimeout == rhs.executorSendTimeout &&
           lhs.executorReceiveTimeout == rhs.executorReceiveTimeout &&
           lhs.serverSendTimeout == rhs.serverSendTimeout &&
           lhs.serverReceiveTimeout == rhs.serverReceiveTimeout &&
           lhs.ajaxServerSendTimeout == rhs.ajaxServerSendTimeout &&
           lhs.ajaxServerReceiveTimeout == rhs.ajaxServerReceiveTimeout &&
           lhs.executorHost == rhs.executorHost &&
           lhs.executorCmdLine == rhs.executorCmdLine &&
           lhs.executorRunDelay == rhs.executorRunDelay &&
           lhs.executorBackgroundThreadDelay == rhs.executorBackgroundThreadDelay &&
           lhs.executorCheckVersionDelay == rhs.executorCheckVersionDelay &&
           lhs.executorMultiInstance == rhs.executorMultiInstance &&
           lhs.tokensCache == rhs.tokensCache &&
           lhs.executorCommitMin == rhs.executorCommitMin &&
           lhs.executorCommitMax == rhs.executorCommitMax &&
           lhs.jpsCmdLine == rhs.jpsCmdLine;
}

bool operator!=(const ApiData& lhs, const ApiData& rhs) {
    return !(lhs == rhs);
}

bool operator==(const SnapshotData& lhs, const SnapshotData& rhs) {
    return lhs.serve == rhs.serve &&
           lhs.serveRateKbps == rhs.serveRateKbps &&
           lhs.serveMaxPeers == rhs.serveMaxPeers &&
           lhs.snapshotBlocks == rhs.snapshotBlocks &&
           lhs.fetch == rhs.fetch &&
           lhs.fetchWait == rhs.fetchWait &&
           lhs.fetchFallback == rhs.fetchFallback &&
           lhs.minSources == rhs.minSources &&
           lhs.sources == rhs.sources &&
           lhs.sourcesFile == rhs.sourcesFile &&
           lhs.fetchRateKbps == rhs.fetchRateKbps;
}

bool operator!=(const SnapshotData& lhs, const SnapshotData& rhs) {
    return !(lhs == rhs);
}

bool operator==(const CommunityBootstrapData& lhs, const CommunityBootstrapData& rhs) {
    return lhs.confidants == rhs.confidants && lhs.stallMinutes == rhs.stallMinutes && lhs.enabled == rhs.enabled &&
           lhs.source == rhs.source;
}

bool operator!=(const CommunityBootstrapData& lhs, const CommunityBootstrapData& rhs) {
    return !(lhs == rhs);
}

bool operator==(const ConveyerData& lhs, const ConveyerData& rhs) {
    return lhs.maxPacketLifeTime == rhs.maxPacketLifeTime;
}

bool operator!=(const ConveyerData& lhs, const ConveyerData& rhs) {
    return !(lhs == rhs);
}

bool operator==(const EventsReportData& lhs, const EventsReportData rhs) {
    return lhs.is_active == rhs.is_active &&
        lhs.add_to_gray_list == rhs.add_to_gray_list &&
        lhs.alarm_invalid_block == rhs.alarm_invalid_block &&
        lhs.consensus_failed == rhs.consensus_failed &&
        lhs.consensus_liar == rhs.consensus_liar &&
        lhs.consensus_silent == rhs.consensus_silent &&
        lhs.contracts_failed == rhs.contracts_failed &&
        lhs.contracts_liar == rhs.contracts_liar &&
        lhs.contracts_silent == rhs.contracts_silent &&
        lhs.erase_from_gray_list == rhs.erase_from_gray_list &&
        lhs.reject_contract_consensus == rhs.reject_contract_consensus &&
        lhs.reject_contract_execution == rhs.reject_contract_execution &&
        lhs.reject_transaction == rhs.reject_transaction &&
        lhs.collector_id == rhs.collector_id;
}

bool operator!=(const EventsReportData& lhs, const EventsReportData& rhs) {
    return !(lhs == rhs);
}

// logger settings not checked
bool operator==(const Config& lhs, const Config& rhs) {
    return lhs.good_ == rhs.good_ &&
        lhs.inputEp_ == rhs.inputEp_ &&
        lhs.twoSockets_ == rhs.twoSockets_ &&
        lhs.outputEp_ == rhs.outputEp_ &&
        lhs.ipv6_ == rhs.ipv6_ &&
        lhs.minNeighbours_ == rhs.minNeighbours_ &&
        lhs.maxNeighbours_ == rhs.maxNeighbours_ &&
        lhs.restrictNeighbours_ == rhs.restrictNeighbours_ &&
        lhs.connectionBandwidth_ == rhs.connectionBandwidth_ &&
        lhs.symmetric_ == rhs.symmetric_ &&
        lhs.hostAddressEp_ == rhs.hostAddressEp_ &&
        lhs.bList_ == rhs.bList_ &&
        lhs.pathToDb_ == rhs.pathToDb_ &&
        lhs.publicKey_ == rhs.publicKey_ &&
        lhs.privateKey_ == rhs.privateKey_ &&
        lhs.poolSyncData_ == rhs.poolSyncData_ &&
        lhs.apiData_ == rhs.apiData_ &&
        lhs.snapshotData_ == rhs.snapshotData_ &&
        lhs.communityBootstrapData_ == rhs.communityBootstrapData_ &&
        lhs.alwaysExecuteContracts_ == rhs.alwaysExecuteContracts_ &&
        lhs.syncContractExecution_ == rhs.syncContractExecution_ &&
        lhs.compatibleVersion_ == rhs.compatibleVersion_ &&
        lhs.recreateIndex_ == rhs.recreateIndex_ &&
        lhs.observerWaitTime_ == rhs.observerWaitTime_ &&
        lhs.roundElapseTime_ == rhs.roundElapseTime_ &&
        lhs.storeBlockElapseTime_ == rhs.storeBlockElapseTime_ &&
        lhs.conveyerData_ == rhs.conveyerData_ &&
        lhs.minCompatibleVersion_ == rhs.minCompatibleVersion_ &&
        lhs.eventsReport_ == rhs.eventsReport_;
}

bool operator!=(const Config& lhs, const Config& rhs) {
    return !(lhs == rhs);
}
