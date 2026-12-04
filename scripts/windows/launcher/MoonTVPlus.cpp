#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <objbase.h>
#include <shellapi.h>

#include <array>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <memory>
#include <stdexcept>
#include <string>
#include <system_error>

namespace {
struct CloseWindowsHandle {
  void operator()(HANDLE handle) const { CloseHandle(handle); }
};

using Handle = std::unique_ptr<void, CloseWindowsHandle>;
HANDLE stopEvent = nullptr;

std::system_error windowsError(const char* operation, DWORD code = GetLastError()) {
  return std::system_error(static_cast<int>(code), std::system_category(), operation);
}

BOOL WINAPI handleConsoleControl(DWORD type) {
  if (type == CTRL_C_EVENT || type == CTRL_BREAK_EVENT) {
    SetEvent(stopEvent);
    return TRUE;
  }
  return FALSE;
}

std::filesystem::path launcherDirectory() {
  std::array<wchar_t, 32768> fileName{};
  const DWORD length = GetModuleFileNameW(nullptr, fileName.data(), static_cast<DWORD>(fileName.size()));
  if (length == 0 || length >= fileName.size()) {
    throw windowsError("Cannot find MoonTVPlus.exe");
  }
  return std::filesystem::path(fileName.data()).parent_path();
}

class ReadyFile {
public:
  ReadyFile() {
    std::array<wchar_t, MAX_PATH> tempDirectory{};
    std::array<wchar_t, MAX_PATH> fileName{};
    const DWORD length = GetTempPathW(static_cast<DWORD>(tempDirectory.size()), tempDirectory.data());
    if (length == 0 || length >= tempDirectory.size()) {
      throw windowsError("Cannot find the Windows temporary directory");
    }
    if (GetTempFileNameW(tempDirectory.data(), L"mtp", 0, fileName.data()) == 0) {
      throw windowsError("Cannot create the startup marker");
    }
    path_ = fileName.data();
  }

  ReadyFile(const ReadyFile&) = delete;
  ReadyFile& operator=(const ReadyFile&) = delete;
  ~ReadyFile() { remove(); }

  const std::filesystem::path& path() const { return path_; }

  void remove() {
    if (!path_.empty() && DeleteFileW(path_.c_str())) {
      path_.clear();
    }
  }

  bool matches(const std::string& expectedUrl) const {
    std::ifstream marker(path_, std::ios::binary);
    std::string value;
    std::getline(marker, value);
    if (!value.empty() && value.back() == '\r') {
      value.pop_back();
    }
    return value == expectedUrl;
  }

private:
  std::filesystem::path path_;
};

std::wstring configuredPort() {
  const wchar_t* configured = _wgetenv(L"PORT");
  if (configured == nullptr || configured[0] == L'\0') {
    return L"3000";
  }

  const std::wstring port(configured);
  if (port.size() > 5 || port.find_first_not_of(L"0123456789") != std::wstring::npos) {
    throw std::runtime_error("PORT must be a number from 1 to 65535.");
  }
  const auto number = std::stoul(port);
  if (number == 0 || number > 65535) {
    throw std::runtime_error("PORT must be a number from 1 to 65535.");
  }
  return std::to_wstring(number);
}

void setChildEnvironment(const wchar_t* name, const wchar_t* value) {
  if (!SetEnvironmentVariableW(name, value)) {
    throw windowsError("Cannot set the server environment");
  }
}

Handle startServer(const std::filesystem::path& root, HANDLE job) {
  const auto app = root / L"app";
  const auto node = root / L"runtime" / L"node.exe";
  if (!std::filesystem::is_regular_file(node) ||
      !std::filesystem::is_regular_file(app / L"windows-start.cjs")) {
    throw std::runtime_error("Application files are missing. Extract the entire ZIP before starting MoonTVPlus.");
  }

  std::wstring commandLine = L"\"" + node.native() + L"\" windows-start.cjs";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  startup.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
  startup.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
  startup.hStdError = GetStdHandle(STD_ERROR_HANDLE);
  if (startup.hStdInput != nullptr && startup.hStdInput != INVALID_HANDLE_VALUE &&
      startup.hStdOutput != nullptr && startup.hStdOutput != INVALID_HANDLE_VALUE &&
      startup.hStdError != nullptr && startup.hStdError != INVALID_HANDLE_VALUE) {
    startup.dwFlags = STARTF_USESTDHANDLES;
  }
  PROCESS_INFORMATION child{};
  if (!CreateProcessW(node.c_str(), commandLine.data(), nullptr, nullptr, TRUE,
                      CREATE_SUSPENDED, nullptr, app.c_str(), &startup, &child)) {
    throw windowsError("Cannot start the bundled Node.js executable");
  }

  Handle process(child.hProcess);
  Handle thread(child.hThread);
  // Assign the process before its code can start descendants.
  if (!AssignProcessToJobObject(job, process.get())) {
    const DWORD error = GetLastError();
    TerminateProcess(process.get(), 1);
    throw windowsError("Cannot attach the server to the launcher", error);
  }
  if (ResumeThread(thread.get()) == static_cast<DWORD>(-1)) {
    throw windowsError("Cannot resume the server process");
  }
  return process;
}

void openBrowser(const std::wstring& url) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  const HINSTANCE result = ShellExecuteW(nullptr, L"open", url.c_str(),
                                         nullptr, nullptr, SW_SHOWNORMAL);
  if (SUCCEEDED(com)) {
    CoUninitialize();
  }
  if (reinterpret_cast<INT_PTR>(result) <= 32) {
    std::fputs("Open the URL above in your browser.\n", stderr);
  }
}

DWORD waitForServer(const std::array<HANDLE, 2>& events, DWORD timeout) {
  const DWORD status = WaitForMultipleObjects(static_cast<DWORD>(events.size()), events.data(), FALSE, timeout);
  if (status == WAIT_FAILED) {
    throw windowsError("Cannot wait for the MoonTVPlus server");
  }
  if (status == WAIT_OBJECT_0) {
    // The console also delivers Ctrl+C to Node.js. Give it time to exit first.
    WaitForSingleObject(events[1], 3000);
  }
  return status;
}

int run(bool noBrowser) {
  const auto port = configuredPort();
  const auto wideUrl = L"http://127.0.0.1:" + port;
  const std::string url(wideUrl.begin(), wideUrl.end());
  ReadyFile ready;
  setChildEnvironment(L"NODE_ENV", L"production");
  setChildEnvironment(L"HOSTNAME", L"127.0.0.1");
  setChildEnvironment(L"PORT", port.c_str());
  setChildEnvironment(L"MOONTV_WINDOWS_READY_FILE", ready.path().c_str());

  Handle job(CreateJobObjectW(nullptr, nullptr));
  if (!job) {
    throw windowsError("Cannot create a Windows job for the server");
  }
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION jobInfo{};
  jobInfo.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
  if (!SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation,
                               &jobInfo, sizeof(jobInfo))) {
    throw windowsError("Cannot configure server cleanup");
  }

  std::printf("Starting MoonTVPlus at %s ...\n", url.c_str());
  std::fflush(stdout);
  const auto process = startServer(launcherDirectory(), job.get());
  const std::array<HANDLE, 2> events{stopEvent, process.get()};
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::minutes(2);
  while (std::chrono::steady_clock::now() < deadline) {
    const DWORD status = waitForServer(events, 100);
    if (status == WAIT_OBJECT_0) {
      return 0;
    }
    if (status == WAIT_OBJECT_0 + 1) {
      std::fprintf(stderr, "If port %s is already in use, close the other app or set PORT before launching.\n",
                   std::string(port.begin(), port.end()).c_str());
      throw std::runtime_error("MoonTVPlus exited during startup. See the server output above.");
    }
    if (ready.matches(url)) {
      ready.remove();
      std::printf("MoonTVPlus is ready at %s\nKeep this window open while using MoonTVPlus.\n",
                  url.c_str());
      std::fflush(stdout);
      if (!noBrowser) {
        openBrowser(wideUrl);
      }
      if (waitForServer(events, INFINITE) == WAIT_OBJECT_0) {
        return 0;
      }
      DWORD exitCode = 1;
      if (!GetExitCodeProcess(process.get(), &exitCode)) {
        throw windowsError("Cannot read the server exit code");
      }
      return static_cast<int>(exitCode);
    }
  }
  throw std::runtime_error("MoonTVPlus did not start within two minutes. See the server output above.");
}
}

int wmain() {
  const wchar_t* noBrowserValue = _wgetenv(L"MOONTV_WINDOWS_NO_BROWSER");
  const bool noBrowser = noBrowserValue != nullptr && std::wstring(noBrowserValue) == L"1";
  DWORD consoleProcesses[2]{};
  const bool privateConsole = GetConsoleProcessList(consoleProcesses, 2) == 1;
  if (privateConsole) {
    SetConsoleTitleW(L"MoonTVPlus");
  }

  int exitCode = 1;
  Handle stop(CreateEventW(nullptr, TRUE, FALSE, nullptr));
  try {
    if (!stop) {
      throw windowsError("Cannot create the shutdown event");
    }
    stopEvent = stop.get();
    if (!SetConsoleCtrlHandler(handleConsoleControl, TRUE)) {
      throw windowsError("Cannot register the console shutdown handler");
    }
    exitCode = run(noBrowser);
    SetConsoleCtrlHandler(handleConsoleControl, FALSE);
  } catch (const std::exception& error) {
    SetConsoleCtrlHandler(handleConsoleControl, FALSE);
    std::fprintf(stderr, "Error: %s\n", error.what());
  }
  if (exitCode != 0 && privateConsole && !noBrowser) {
    std::fputs("Press Enter to close this window.\n", stderr);
    std::getchar();
  }
  return exitCode;
}
