#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <knownfolders.h>
#include <shlobj.h>

#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {
enum PreferredAppMode {
  Default,
  AllowDark,
  ForceDark,
  ForceLight,
  Max
};

using fnSetPreferredAppMode = PreferredAppMode (WINAPI *)(PreferredAppMode appMode);

#ifdef NDEBUG
// Scrub user-writable HKCU WebView2 override registry entries so a standard user cannot
// inject --remote-debugging-port, --proxy-server, or a rogue runtime binary via registry
// (even if the user renamed ara_desktop.exe inside %LOCALAPPDATA%\Programs).
// Returns false if a tampering override value remains present and cannot be deleted.
bool ScrubUserWebView2RegistryOverrides() {
  const wchar_t* kRoots[] = {
      L"Software\\Policies\\Microsoft\\Edge\\WebView2",
      L"Software\\Microsoft\\Edge\\WebView2",
  };
  const wchar_t* kDangerousSubkeys[] = {
      L"AdditionalBrowserArguments",
      L"BrowserExecutableFolder",
      L"ReleaseChannelPreference",
      L"ChannelSearchKind",
      L"UserDataFolder",
  };

  std::vector<std::wstring> targetValues = {L"ara_desktop.exe", L"*"};
  wchar_t exePathBuf[MAX_PATH] = {0};
  DWORD exeLen = ::GetModuleFileNameW(nullptr, exePathBuf, MAX_PATH);
  if (exeLen > 0 && exeLen < MAX_PATH) {
    std::wstring exePath(exePathBuf, exeLen);
    size_t slashPos = exePath.find_last_of(L"\\/");
    std::wstring exeBase = (slashPos == std::wstring::npos) ? exePath : exePath.substr(slashPos + 1);
    if (!exeBase.empty() && _wcsicmp(exeBase.c_str(), L"ara_desktop.exe") != 0) {
      targetValues.push_back(exeBase);
    }
  }

  bool clean = true;
  for (const wchar_t* root : kRoots) {
    for (const wchar_t* sub : kDangerousSubkeys) {
      std::wstring fullSub = std::wstring(root) + L"\\" + sub;
      HKEY hKey = nullptr;
      if (::RegOpenKeyExW(HKEY_CURRENT_USER, fullSub.c_str(), 0,
                          KEY_QUERY_VALUE | KEY_SET_VALUE, &hKey) == ERROR_SUCCESS &&
          hKey != nullptr) {
        for (const auto& valName : targetValues) {
          DWORD type = 0;
          DWORD size = 0;
          if (::RegQueryValueExW(hKey, valName.c_str(), nullptr, &type, nullptr, &size) == ERROR_SUCCESS) {
            LONG delRes = ::RegDeleteValueW(hKey, valName.c_str());
            if (delRes != ERROR_SUCCESS && delRes != ERROR_FILE_NOT_FOUND) {
              clean = false;
            }
          }
        }
        ::RegCloseKey(hKey);
      } else if (::RegOpenKeyExW(HKEY_CURRENT_USER, fullSub.c_str(), 0,
                                 KEY_QUERY_VALUE, &hKey) == ERROR_SUCCESS &&
                 hKey != nullptr) {
        for (const auto& valName : targetValues) {
          DWORD type = 0;
          DWORD size = 0;
          if (::RegQueryValueExW(hKey, valName.c_str(), nullptr, &type, nullptr, &size) == ERROR_SUCCESS) {
            clean = false;
          }
        }
        ::RegCloseKey(hKey);
      }
    }
  }
  return clean;
}
#endif

std::wstring GetTrustedLocalAppDataPath() {
  PWSTR knownPath = nullptr;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DEFAULT, nullptr, &knownPath)) &&
      knownPath != nullptr) {
    std::wstring result(knownPath);
    ::CoTaskMemFree(knownPath);
    return result;
  }
  if (knownPath != nullptr) {
    ::CoTaskMemFree(knownPath);
  }
  return L"";
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Harden DLL search order against CWD and PATH DLL sideloading while allowing app-local CRT/Flutter DLLs.
  ::SetDllDirectoryW(L"");
  ::SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);

  // Enforce single-instance execution so a second launch cannot share the WebView2 profile
  // or fight the active exam's watchdog and keyboard hook.
  HANDLE hSingleInstanceMutex =
      ::CreateMutexW(nullptr, TRUE, L"Local\\ARA_Assessment_SingleInstance_Mutex");
  if (hSingleInstanceMutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"ARA Assessment");
    if (existing == nullptr) {
      existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"ara_desktop");
    }
    if (existing != nullptr && ::IsWindow(existing)) {
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(hSingleInstanceMutex);
    return EXIT_SUCCESS;
  }

  // Set process-wide dark mode preference before window creation (strictly from System32)
  HMODULE hUxtheme = ::LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (hUxtheme != nullptr) {
    auto pfnSetPreferredAppMode = reinterpret_cast<fnSetPreferredAppMode>(
        ::GetProcAddress(hUxtheme, MAKEINTRESOURCEA(135)));
    if (pfnSetPreferredAppMode != nullptr) {
      pfnSetPreferredAppMode(ForceDark);
    }
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
  // In release builds, strip attacker-controllable WebView2/proxy environment variables,
  // neutralize HKCU WebView2 policy/registry overrides, and unconditionally pin
  // WEBVIEW2_USER_DATA_FOLDER using SHGetKnownFolderPath (immune to LOCALAPPDATA spoofing).
#ifdef NDEBUG
  ::SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", nullptr);
  ::SetEnvironmentVariableW(L"WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", nullptr);
  ::SetEnvironmentVariableW(L"WEBVIEW2_RELEASE_CHANNEL_PREFERENCE", nullptr);
  ::SetEnvironmentVariableW(L"WEBVIEW2_CHANNEL_SEARCH_KIND", nullptr);
  ::SetEnvironmentVariableW(L"CHROME_LOG_FILE", nullptr);
  ::SetEnvironmentVariableW(L"HTTP_PROXY", nullptr);
  ::SetEnvironmentVariableW(L"HTTPS_PROXY", nullptr);
  ::SetEnvironmentVariableW(L"ALL_PROXY", nullptr);
  ::SetEnvironmentVariableW(L"NO_PROXY", nullptr);
  ::SetEnvironmentVariableW(L"FLUTTER_ENGINE_SWITCHES", nullptr);

  if (!ScrubUserWebView2RegistryOverrides()) {
    ::MessageBoxW(
        nullptr,
        L"Terdeteksi konfigurasi WebView2 tidak sah pada registry pengguna (HKCU).\n"
        L"Hapus override WebView2 tersebut lalu buka kembali ARA Assessment.",
        L"ARA Assessment — Security Check",
        MB_OK | MB_ICONERROR);
    ::CoUninitialize();
    if (hSingleInstanceMutex != nullptr) {
      ::CloseHandle(hSingleInstanceMutex);
    }
    return EXIT_FAILURE;
  }
#endif
  {
    bool shouldSetUserDataFolder = true;
#ifndef NDEBUG
    wchar_t existing[8] = {0};
    shouldSetUserDataFolder =
        (::GetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", existing, 8) == 0);
#endif
    if (shouldSetUserDataFolder) {
      std::wstring localAppData = GetTrustedLocalAppDataPath();
      if (!localAppData.empty()) {
#ifdef NDEBUG
        // Also normalize LOCALAPPDATA so spoofed process env vars cannot redirect FileLogger.
        ::SetEnvironmentVariableW(L"LOCALAPPDATA", localAppData.c_str());
#endif
        std::wstring folder = localAppData + L"\\ARA Assessment\\WebView2_v2";
        ::SHCreateDirectoryExW(nullptr, folder.c_str(), nullptr);
        ::SetEnvironmentVariableW(L"WEBVIEW2_USER_DATA_FOLDER", folder.c_str());
      }
    }
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"ara_desktop", origin, size)) {
    ::CoUninitialize();
    if (hSingleInstanceMutex != nullptr) {
      ::CloseHandle(hSingleInstanceMutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (hSingleInstanceMutex != nullptr) {
    ::CloseHandle(hSingleInstanceMutex);
  }
  return EXIT_SUCCESS;
}
