#include <executormanager.hpp>

#include <regex>

#include <lib/system/process.hpp>
#include <lib/system/concurrent.hpp>

#include <csnode/configholder.hpp>

bool cs::ExecutorManager::isExecutorProcessRunning(ProcessId id) const {
    const auto data = jpsData();
    return data.find(std::to_string(id) + executorName_) != std::string::npos ||
           data.find(std::to_string(id) + executorModuleName_) != std::string::npos;
}

bool cs::ExecutorManager::isExecutorProcessRunning() const {
    return executorProcessIds().has_value();
}

bool cs::ExecutorManager::stopExecutorProcess(ProcessId id) {
    if (isExecutorProcessRunning(id)) {
        terminate(id);
    }

    return !isExecutorProcessRunning(id);
}

bool cs::ExecutorManager::stopExecutorProcess() {
    auto pids = executorProcessIds();

    if (!pids.has_value()) {
        return true;
    }

    for (auto pid : std::move(pids).value()) {
        terminate(pid);
    }

    return isExecutorProcessRunning();
}

std::string cs::ExecutorManager::jpsData() const {
    std::atomic<bool> finished = false;
    std::atomic<bool> errorOccured = false;
    cs::Process process(cs::ConfigHolder::instance().config()->getApiSettings().jpsCmdLine);

    cs::Connector::connect(&process.finished, [&](auto...) {
        finished.store(true, std::memory_order_release);
    });

    cs::Connector::connect(&process.errorOccured, [&](const auto& e) {
        csdebug() << "Executor manager, run jps failed: " << e.what();
        errorOccured.store(true, std::memory_order_release);
    });

    process.launch(cs::Process::Options::OutToStream);

    while (!finished.load(std::memory_order_acquire) &&
           !errorOccured.load(std::memory_order_acquire)) {
        std::this_thread::yield();
    }

    cs::Connector::disconnect(&process.finished);
    cs::Connector::disconnect(&process.errorOccured);

    if (!process.isPipeValid()) {
        return std::string{};
    }

    return process.out();
}

void cs::ExecutorManager::terminate(boost::process::pid_t pid) {
#ifdef __linux__
    std::shared_ptr<cs::Process> process = std::make_shared<cs::Process>("kill -9 " + std::to_string(pid));
#else
    std::shared_ptr<cs::Process> process = std::make_shared<cs::Process>("taskkill /PID " + std::to_string(pid) + " /F");
#endif
    cs::Connector::connect(&process->errorOccured, [=](const auto& exeception) {
        cs::Concurrent::run([storage = process] {
            storage->terminate();
        });

        cserror() << "Executor manager terminate by pid error " << exeception.what();
    });

    process->launch();
    process->wait();
}

std::optional<std::vector<cs::ExecutorManager::ProcessId>> cs::ExecutorManager::executorProcessIds() const {
    auto data = jpsData();
    if (data.find(executorName_) == std::string::npos && data.find(executorModuleName_) == std::string::npos) {
        return std::nullopt;
    }

    // jps prints "<pid> <name>" lines; the output arrives with the whitespace removed, so a name is
    // followed by the next pid or the end. The module launch is matched only as the whole name.
    std::regex regexpr("([0-9]+)(" + executorName_ + "|" + executorModuleName_ + "(?=[0-9]|$))");

    auto begin = std::sregex_iterator(data.begin(), data.end(), regexpr);
    auto end = std::sregex_iterator();

    if (!std::distance(begin, end)) {
        return std::nullopt;
    }

    std::vector<ProcessId> results;

    for (; begin != end; ++begin) {
        try {
            results.push_back(std::stoi((*begin)[1].str()));
        }
        catch (const std::exception&) {
            // not a pid: ignore it
        }
    }

    if (results.empty()) {
        return std::nullopt;
    }

    return std::make_optional(std::move(results));
}
