#include "kiosk_hook.h"

#include <windows.h>
#include <shellapi.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "shell32.lib")

namespace {

// The window titlebar color sampled from Windows 10/11 dark titlebar (#2B2B2B)
constexpr COLORREF kWindowBarColor = RGB(43, 43, 43);

enum PreferredAppMode {
  Default,
  AllowDark,
  ForceDark,
  ForceLight,
  Max
};

using fnSetPreferredAppMode = PreferredAppMode (WINAPI *)(PreferredAppMode appMode);
using fnAllowDarkModeForWindow = BOOL (WINAPI *)(HWND hWnd, BOOL allow);
using fnFlushMenuThemes = void (WINAPI *)();
using fnDwmSetWindowAttribute = HRESULT (WINAPI *)(HWND, DWORD, LPCVOID, DWORD);

struct UxThemeProcs {
  fnSetPreferredAppMode setPreferredAppMode = nullptr;
  fnAllowDarkModeForWindow allowDarkModeForWindow = nullptr;
  fnFlushMenuThemes flushMenuThemes = nullptr;
};

const UxThemeProcs& GetUxThemeProcs() {
  static UxThemeProcs procs = []() {
    UxThemeProcs p;
    HMODULE hUxtheme = ::LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (hUxtheme != nullptr) {
      p.setPreferredAppMode = reinterpret_cast<fnSetPreferredAppMode>(
          ::GetProcAddress(hUxtheme, MAKEINTRESOURCEA(135)));
      p.allowDarkModeForWindow = reinterpret_cast<fnAllowDarkModeForWindow>(
          ::GetProcAddress(hUxtheme, MAKEINTRESOURCEA(133)));
      p.flushMenuThemes = reinterpret_cast<fnFlushMenuThemes>(
          ::GetProcAddress(hUxtheme, MAKEINTRESOURCEA(136)));
    }
    return p;
  }();
  return procs;
}

void SafeDwmSetWindowAttribute(HWND hwnd, DWORD attr, LPCVOID data, DWORD size) {
  static fnDwmSetWindowAttribute pfn = []() -> fnDwmSetWindowAttribute {
    HMODULE hDwm = ::LoadLibraryExW(L"dwmapi.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!hDwm) return nullptr;
    return reinterpret_cast<fnDwmSetWindowAttribute>(
        ::GetProcAddress(hDwm, "DwmSetWindowAttribute"));
  }();
  if (pfn != nullptr) {
    pfn(hwnd, attr, data, size);
  }
}

void InitializeWindowDarkMode(HWND hwnd) {
  if (hwnd == nullptr || !::IsWindow(hwnd)) return;

  static bool s_isInitializingTheme = false;
  if (s_isInitializingTheme) return;
  s_isInitializingTheme = true;

  // 1. DWM Immersive Dark Mode for window title bar (attribute 20) via System32 dwmapi.dll
  BOOL darkMode = TRUE;
  SafeDwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &darkMode, sizeof(darkMode));

  // 2. Set title bar caption color and text color explicitly for Windows 11 (build 22000+)
  COLORREF captionColor = kWindowBarColor;
  SafeDwmSetWindowAttribute(hwnd, 35 /* DWMWA_CAPTION_COLOR */, &captionColor, sizeof(captionColor));
  COLORREF textColor = RGB(255, 255, 255);
  SafeDwmSetWindowAttribute(hwnd, 36 /* DWMWA_TEXT_COLOR */, &textColor, sizeof(textColor));

  // 3. Cached UxTheme dark mode for popup menus (zero LoadLibraryExW refcount leak across mode switches)
  const auto& ux = GetUxThemeProcs();
  if (ux.setPreferredAppMode != nullptr) {
    ux.setPreferredAppMode(ForceDark);
  }
  if (ux.allowDarkModeForWindow != nullptr) {
    ux.allowDarkModeForWindow(hwnd, TRUE);
  }
  if (ux.flushMenuThemes != nullptr) {
    ux.flushMenuThemes();
  }

  s_isInitializingTheme = false;
}

HHOOK g_keyboardHook = nullptr;
HWND g_mainWindowHandle = nullptr;
bool g_isKioskHookActive = false;
bool g_allowAltTabInHook = false;
bool g_isWindowControlsLocked = false;
std::atomic<bool> g_kioskChannelAlive{false};
std::atomic<bool> g_cameraCheckInFlight{false};
uint64_t g_nextAsyncRequestId = 1;
std::unordered_map<uint64_t, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>>
    g_pendingCameraResults;
std::unordered_map<uint64_t, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>>
    g_pendingShellOpenResults;
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_kioskChannel;

// Plain data-only payloads posted from background workers to the Win32 UI thread.
// NEVER hold flutter::MethodResult on a worker thread (prevents UAF on exit).
struct CameraAccessOutcome {
  uint64_t requestId = 0;
  flutter::EncodableMap statusMap;
};

struct ShellOpenOutcome {
  uint64_t requestId = 0;
  bool ok = false;
};

// Low-level keyboard hook callback to intercept system escape shortcuts.
// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
// In unified exam mode (g_allowAltTabInHook == true), Alt+Tab stays permitted so participants
// can switch cleanly between ARA Assessment and Microsoft Word/PowerPoint, while Win keys
// (Win+D, Win+Tab Virtual Desktops, Win+Shift+S Snipping Tool, Win+R, Win+E), Ctrl+Esc,
// Alt+Esc, Alt+F4, and PrintScreen are blocked natively.
LRESULT CALLBACK LowLevelKeyboardProc(int nCode, WPARAM wParam, LPARAM lParam) {
  if (nCode == HC_ACTION && g_isKioskHookActive) {
    KBDLLHOOKSTRUCT* pKey = reinterpret_cast<KBDLLHOOKSTRUCT*>(lParam);
    bool isAltDown = (pKey->flags & LLKHF_ALTDOWN) != 0;

    // 1. Block Alt + Tab (Task Switcher) only in strict mode (not when allowAltTab is enabled)
    if (!g_allowAltTabInHook && pKey->vkCode == VK_TAB && isAltDown) {
      return 1;
    }

    // 2. Block Alt + Esc (Direct Window Switching)
    if (pKey->vkCode == VK_ESCAPE && isAltDown) {
      return 1;
    }

    // 3. Block Windows Key (Left Win and Right Win - Start Menu, Win+D, Win+Tab, Win+Shift+S, Win+R, Win+E)
    if (pKey->vkCode == VK_LWIN || pKey->vkCode == VK_RWIN) {
      return 1;
    }

    // 4. Block Ctrl + Esc (Start Menu shortcut)
    if (pKey->vkCode == VK_ESCAPE) {
      if ((GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0 ||
          (GetKeyState(VK_CONTROL) & 0x8000) != 0) {
        return 1;
      }
    }

    // 5. Block Alt + F4 (Close Window during exam)
    if (pKey->vkCode == VK_F4 && isAltDown) {
      return 1;
    }

    // 6. Block PrintScreen (Screen Capture)
    if (pKey->vkCode == VK_SNAPSHOT) {
      return 1;
    }
  }

  return CallNextHookEx(g_keyboardHook, nCode, wParam, lParam);
}

}  // namespace

void SetKioskHookEnabled(bool enabled, bool allowAltTab) {
  g_isKioskHookActive = enabled;
  g_allowAltTabInHook = allowAltTab;

  if (enabled) {
    if (g_keyboardHook == nullptr) {
      g_keyboardHook = SetWindowsHookEx(
          WH_KEYBOARD_LL,
          LowLevelKeyboardProc,
          GetModuleHandle(nullptr),
          0);
#ifndef NDEBUG
      std::cout << "[KioskHook] Win32 WH_KEYBOARD_LL hook installed (allowAltTab="
                << (allowAltTab ? "true" : "false") << ")." << std::endl;
#endif
    }
  } else {
    if (g_keyboardHook != nullptr) {
      UnhookWindowsHookEx(g_keyboardHook);
      g_keyboardHook = nullptr;
#ifndef NDEBUG
      std::cout << "[KioskHook] Win32 WH_KEYBOARD_LL hook removed. System shortcuts unlocked." << std::endl;
#endif
    }
  }
}

void SetWindowControlsLocked(bool locked) {
  g_isWindowControlsLocked = locked;
#ifndef NDEBUG
  std::cout << "[KioskHook] Win32 Window Controls Lock set to: " << (locked ? "LOCKED" : "UNLOCKED") << std::endl;
#endif

  if (g_mainWindowHandle != nullptr && ::IsWindow(g_mainWindowHandle)) {
    LONG_PTR style = ::GetWindowLongPtr(g_mainWindowHandle, GWL_STYLE);
    // Ensure WS_SYSMENU is always present so the native menu bar remains active and visible!
    style |= WS_SYSMENU;

    if (locked) {
      // Remove minimize and maximize buttons natively from OS title bar.
      style &= ~WS_MINIMIZEBOX;
      style &= ~WS_MAXIMIZEBOX;
    } else {
      style |= (WS_MINIMIZEBOX | WS_MAXIMIZEBOX);
    }
    ::SetWindowLongPtr(g_mainWindowHandle, GWL_STYLE, style);

    // Disable the System Menu's Close item natively so 'X' is grayed out/disabled
    HMENU hSysMenu = ::GetSystemMenu(g_mainWindowHandle, FALSE);
    if (hSysMenu != nullptr) {
      if (locked) {
        ::EnableMenuItem(hSysMenu, SC_CLOSE, MF_BYCOMMAND | MF_DISABLED | MF_GRAYED);
      } else {
        ::EnableMenuItem(hSysMenu, SC_CLOSE, MF_BYCOMMAND | MF_ENABLED);
      }
    }

    // Menu bar is rendered directly via Flutter widgets for uniform UX across Windows, Android, and iOS
    if (::GetMenu(g_mainWindowHandle) != nullptr) {
      ::SetMenu(g_mainWindowHandle, nullptr);
    }

    ::SetWindowPos(g_mainWindowHandle, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);

    InitializeWindowDarkMode(g_mainWindowHandle);
    ::DrawMenuBar(g_mainWindowHandle);
  }
}

void AttachNativeMenuBar(HWND hwnd) {
  // Menu bar is rendered directly via Flutter widgets for uniform UX across Windows, Android, and iOS
  if (hwnd != nullptr && ::IsWindow(hwnd)) {
    ::SetMenu(hwnd, nullptr);
  }
}

bool HandleNativeMenuBarMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result) {
  // Menu bar is rendered via Flutter top bar (HMENU is always nullptr); only refresh dark theme on WM_THEMECHANGED.
  if (message == WM_THEMECHANGED && hwnd != nullptr) {
    InitializeWindowDarkMode(hwnd);
  }
  return false;
}

void NotifyOfficeAppLaunched(const std::string& appName) {
  if (g_kioskChannel != nullptr) {
    g_kioskChannel->InvokeMethod(
        "onOfficeLaunched",
        std::make_unique<flutter::EncodableValue>(appName));
  }
}

void NotifyRefreshRequested() {
  if (g_kioskChannel != nullptr) {
    g_kioskChannel->InvokeMethod("onRefreshRequested", nullptr);
  }
}

void NotifySupervisorShortcutRequested() {
  if (g_kioskChannel != nullptr) {
    g_kioskChannel->InvokeMethod("onSupervisorShortcut", nullptr);
  }
}

bool HandleKioskAppMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result) {
  if (message == WM_APP_CAMERA_ACCESS_RESULT) {
    auto* outcome = reinterpret_cast<CameraAccessOutcome*>(lparam);
    if (outcome != nullptr) {
      auto it = g_pendingCameraResults.find(outcome->requestId);
      if (it != g_pendingCameraResults.end()) {
        if (g_kioskChannelAlive.load() && it->second) {
          it->second->Success(flutter::EncodableValue(outcome->statusMap));
        }
        g_pendingCameraResults.erase(it);
      }
      delete outcome;
    }
    *result = 0;
    return true;
  }
  if (message == WM_APP_SHELL_OPEN_RESULT) {
    auto* outcome = reinterpret_cast<ShellOpenOutcome*>(lparam);
    if (outcome != nullptr) {
      auto it = g_pendingShellOpenResults.find(outcome->requestId);
      if (it != g_pendingShellOpenResults.end()) {
        if (g_kioskChannelAlive.load() && it->second) {
          it->second->Success(flutter::EncodableValue(outcome->ok));
        }
        g_pendingShellOpenResults.erase(it);
      }
      delete outcome;
    }
    *result = 0;
    return true;
  }
  if (message == WM_APP_SUPERVISOR_SHORTCUT) {
    NotifySupervisorShortcutRequested();
    *result = 0;
    return true;
  }
  return false;
}

void CleanupKioskHook() {
  g_kioskChannelAlive.store(false);
  // Destroy all pending MethodResults synchronously on the UI thread BEFORE FlutterEngine teardown.
  g_pendingCameraResults.clear();
  g_pendingShellOpenResults.clear();
  SetKioskHookEnabled(false, false);
  SetWindowControlsLocked(false);
  g_kioskChannel = nullptr;
}

bool IsWindowControlsLocked() {
  return g_isWindowControlsLocked;
}

namespace {

bool TryGetProcessIntegrityRid(HANDLE hProcess, DWORD* outRid, DWORD* outLastError = nullptr) {
  if (outLastError != nullptr) *outLastError = ERROR_SUCCESS;
  if (hProcess == nullptr || outRid == nullptr) {
    return false;
  }
  HANDLE hToken = nullptr;
  if (!::OpenProcessToken(hProcess, TOKEN_QUERY, &hToken) || hToken == nullptr) {
    if (outLastError != nullptr) *outLastError = ::GetLastError();
    return false;
  }
  DWORD len = 0;
  ::GetTokenInformation(hToken, TokenIntegrityLevel, nullptr, 0, &len);
  if (len == 0) {
    if (outLastError != nullptr) *outLastError = ::GetLastError();
    ::CloseHandle(hToken);
    return false;
  }
  std::vector<BYTE> buffer(len);
  bool ok = false;
  if (::GetTokenInformation(hToken, TokenIntegrityLevel, buffer.data(), len, &len)) {
    auto* til = reinterpret_cast<TOKEN_MANDATORY_LABEL*>(buffer.data());
    if (til && til->Label.Sid && ::IsValidSid(til->Label.Sid)) {
      PUCHAR countPtr = ::GetSidSubAuthorityCount(til->Label.Sid);
      if (countPtr && *countPtr > 0) {
        *outRid = *::GetSidSubAuthority(til->Label.Sid, static_cast<DWORD>(*countPtr - 1));
        ok = true;
      }
    }
  } else if (outLastError != nullptr) {
    *outLastError = ::GetLastError();
  }
  ::CloseHandle(hToken);
  return ok;
}

DWORD GetOwnIntegrityRid() {
  static DWORD cachedRid = []() -> DWORD {
    DWORD rid = SECURITY_MANDATORY_MEDIUM_RID;
    TryGetProcessIntegrityRid(::GetCurrentProcess(), &rid);
    return rid;
  }();
  return cachedRid;
}

// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
// Detects whether a target process runs at a higher integrity level (e.g. elevated Server Manager,
// MMC, Admin Task Manager, UAC) so the watchdog NEVER enters a futile 200ms UIPI fight loop
// sending dropped WM_SYSCOMMAND/ShowWindow/AttachThreadInput calls to elevated windows.
bool IsProcessHigherIntegrityThanSelf(DWORD targetPid) {
  if (targetPid == 0 || targetPid == ::GetCurrentProcessId()) {
    return false;
  }
  HANDLE hProc = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, targetPid);
  if (hProc == nullptr) {
    return ::GetLastError() == ERROR_ACCESS_DENIED;
  }
  DWORD targetRid = 0;
  DWORD tokenErr = ERROR_SUCCESS;
  bool gotRid = TryGetProcessIntegrityRid(hProc, &targetRid, &tokenErr);
  ::CloseHandle(hProc);
  if (!gotRid) {
    return tokenErr == ERROR_ACCESS_DENIED;
  }
  return targetRid > GetOwnIntegrityRid();
}

}  // namespace

bool ForceWindowToForeground(HWND hwnd) {
  if (hwnd == nullptr) {
    hwnd = g_mainWindowHandle;
  }
  if (hwnd == nullptr || !::IsWindow(hwnd)) return false;

  HWND hForegroundWnd = ::GetForegroundWindow();
  if (hForegroundWnd == hwnd) return true;

  DWORD fgPid = 0;
  DWORD dwTargetID = hForegroundWnd ? ::GetWindowThreadProcessId(hForegroundWnd, &fgPid) : 0;

  // UIPI prevents a standard process from attaching to or stealing foreground from an
  // elevated/admin process. Abort immediately instead of flickering HWND_TOPMOST/NOTOPMOST.
  if (fgPid != 0 && IsProcessHigherIntegrityThanSelf(fgPid)) {
    return false;
  }

  // Never AttachThreadInput to a hung/frozen foreground window (would stall ARA's UI thread).
  const bool fgIsHung = (hForegroundWnd != nullptr && ::IsHungAppWindow(hForegroundWnd));

  DWORD dwCurID = ::GetCurrentThreadId();
  BOOL attached = FALSE;
  if (!fgIsHung && dwTargetID != 0 && dwCurID != dwTargetID) {
    attached = ::AttachThreadInput(dwCurID, dwTargetID, TRUE);
  }

  ::ShowWindow(hwnd, SW_SHOW);
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
  ::SetActiveWindow(hwnd);
  ::SetFocus(hwnd);

  if (::GetForegroundWindow() != hwnd) {
    ::SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    ::SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    ::SetForegroundWindow(hwnd);
  }

  if (attached) {
    ::AttachThreadInput(dwCurID, dwTargetID, FALSE);
  }
  return ::GetForegroundWindow() == hwnd;
}

namespace {

bool WriteRegAllowString(HKEY root, const std::wstring& subKey) {
  // Fast read-before-write check avoids unnecessary HKCU registry hive writes on every launch.
  HKEY hReadKey = nullptr;
  if (::RegOpenKeyExW(root, subKey.c_str(), 0, KEY_READ, &hReadKey) == ERROR_SUCCESS && hReadKey != nullptr) {
    wchar_t existing[32] = {0};
    DWORD existingBytes = sizeof(existing);
    DWORD type = 0;
    bool alreadyAllow =
        (::RegQueryValueExW(hReadKey, L"Value", nullptr, &type,
                            reinterpret_cast<LPBYTE>(existing), &existingBytes) == ERROR_SUCCESS &&
         type == REG_SZ && _wcsicmp(existing, L"Allow") == 0);
    ::RegCloseKey(hReadKey);
    if (alreadyAllow) {
      return true;
    }
  }

  HKEY hKey = nullptr;
  DWORD disposition = 0;
  LONG res = ::RegCreateKeyExW(
      root,
      subKey.c_str(),
      0,
      nullptr,
      REG_OPTION_NON_VOLATILE,
      KEY_READ | KEY_WRITE,
      nullptr,
      &hKey,
      &disposition);
  if (res != ERROR_SUCCESS || hKey == nullptr) {
    return false;
  }
  const wchar_t kAllow[] = L"Allow";
  LONG setRes = ::RegSetValueExW(
      hKey,
      L"Value",
      0,
      REG_SZ,
      reinterpret_cast<const BYTE*>(kAllow),
      static_cast<DWORD>(sizeof(kAllow)));
  ::RegCloseKey(hKey);
  return setRes == ERROR_SUCCESS;
}

bool IsAraOrWebViewSubkey(const std::wstring& subkeyName) {
  std::wstring lower = subkeyName;
  std::transform(lower.begin(), lower.end(), lower.begin(), ::towlower);
  return lower.find(L"ara_desktop") != std::wstring::npos ||
         lower.find(L"msedgewebview2") != std::wstring::npos;
}

int ForceAllowAraNonPackagedSubkeys(const std::wstring& nonPackagedKeyPath) {
  int updated = 0;
  HKEY hKey = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, nonPackagedKeyPath.c_str(), 0, KEY_READ | KEY_WRITE, &hKey) != ERROR_SUCCESS || hKey == nullptr) {
    return 0;
  }

  std::vector<std::wstring> childNames;
  DWORD index = 0;
  wchar_t subKeyName[1024];
  for (;;) {
    DWORD nameLen = static_cast<DWORD>(std::size(subKeyName));
    LONG enumRes = ::RegEnumKeyExW(hKey, index, subKeyName, &nameLen, nullptr, nullptr, nullptr, nullptr);
    if (enumRes == ERROR_NO_MORE_ITEMS) {
      break;
    }
    if (enumRes == ERROR_SUCCESS && nameLen > 0) {
      std::wstring name(subKeyName, nameLen);
      if (IsAraOrWebViewSubkey(name)) {
        childNames.emplace_back(std::move(name));
      }
    }
    ++index;
  }
  ::RegCloseKey(hKey);

  for (const auto& child : childNames) {
    if (WriteRegAllowString(HKEY_CURRENT_USER, nonPackagedKeyPath + L"\\" + child)) {
      ++updated;
    }
  }
  return updated;
}

bool IsConsentStoreKeyDenied(HKEY root, const wchar_t* subKey) {
  HKEY hKey = nullptr;
  if (::RegOpenKeyExW(root, subKey, 0, KEY_READ, &hKey) == ERROR_SUCCESS && hKey != nullptr) {
    wchar_t buf[64] = {0};
    DWORD bufBytes = sizeof(buf);
    DWORD type = 0;
    if (::RegQueryValueExW(hKey, L"Value", nullptr, &type, reinterpret_cast<LPBYTE>(buf), &bufBytes) == ERROR_SUCCESS &&
        type == REG_SZ && _wcsicmp(buf, L"Deny") == 0) {
      ::RegCloseKey(hKey);
      return true;
    }
    ::RegCloseKey(hKey);
  }
  return false;
}

bool IsCameraBlockedByConsentStore() {
  return IsConsentStoreKeyDenied(
             HKEY_LOCAL_MACHINE,
             L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\webcam") ||
         IsConsentStoreKeyDenied(
             HKEY_LOCAL_MACHINE,
             L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\webcam\\NonPackaged");
}

bool IsPolicyKeyCameraDenied(HKEY root) {
  HKEY hPol = nullptr;
  if (::RegOpenKeyExW(
          root,
          L"SOFTWARE\\Policies\\Microsoft\\Windows\\AppPrivacy",
          0,
          KEY_READ,
          &hPol) == ERROR_SUCCESS && hPol != nullptr) {
    DWORD val = 0;
    DWORD valSize = sizeof(val);
    DWORD type = 0;
    if (::RegQueryValueExW(hPol, L"LetAppsAccessCamera", nullptr, &type, reinterpret_cast<LPBYTE>(&val), &valSize) == ERROR_SUCCESS &&
        type == REG_DWORD && val == 2) {
      ::RegCloseKey(hPol);
      return true;
    }
    ::RegCloseKey(hPol);
  }
  return false;
}

bool IsCameraBlockedByGroupPolicy() {
  return IsPolicyKeyCameraDenied(HKEY_LOCAL_MACHINE) ||
         IsPolicyKeyCameraDenied(HKEY_CURRENT_USER);
}

flutter::EncodableMap ForceWindowsCameraAndMicAccess(bool elevateIfBlocked) {
  const std::wstring kWebcamKey = L"Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\webcam";
  const std::wstring kWebcamNonPackaged = kWebcamKey + L"\\NonPackaged";
  const std::wstring kMicKey = L"Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone";
  const std::wstring kMicNonPackaged = kMicKey + L"\\NonPackaged";

  bool hkcuOk = true;
  hkcuOk = WriteRegAllowString(HKEY_CURRENT_USER, kWebcamKey) && hkcuOk;
  hkcuOk = WriteRegAllowString(HKEY_CURRENT_USER, kWebcamNonPackaged) && hkcuOk;
  hkcuOk = WriteRegAllowString(HKEY_CURRENT_USER, kMicKey) && hkcuOk;
  hkcuOk = WriteRegAllowString(HKEY_CURRENT_USER, kMicNonPackaged) && hkcuOk;

  int subkeysUpdated = 0;
  subkeysUpdated += ForceAllowAraNonPackagedSubkeys(kWebcamNonPackaged);
  subkeysUpdated += ForceAllowAraNonPackagedSubkeys(kMicNonPackaged);

  // Also explicitly register current executable path (with '\' replaced by '#') as "Allow"
  wchar_t exePathBuf[MAX_PATH] = {0};
  DWORD exeLen = ::GetModuleFileNameW(nullptr, exePathBuf, MAX_PATH);
  if (exeLen > 0 && exeLen < MAX_PATH) {
    std::wstring encodedExe(exePathBuf, exeLen);
    std::replace(encodedExe.begin(), encodedExe.end(), L'\\', L'#');
    if (WriteRegAllowString(HKEY_CURRENT_USER, kWebcamNonPackaged + L"\\" + encodedExe)) {
      ++subkeysUpdated;
    }
    if (WriteRegAllowString(HKEY_CURRENT_USER, kMicNonPackaged + L"\\" + encodedExe)) {
      ++subkeysUpdated;
    }
  }

  bool hklmConsentBlocked = IsCameraBlockedByConsentStore();
  bool groupPolicyBlocked = IsCameraBlockedByGroupPolicy();
  bool uacCancelled = false;
  bool timedOut = false;

  // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
  // 1. This function runs on a background worker thread so the Win32 UI thread NEVER freezes.
  // 2. When camera access is blocked by enterprise Group Policy (common on Windows Servers),
  //    NEVER spawn an unsolicited `runas` UAC prompt; report groupPolicyBlocked cleanly instead.
  if (hklmConsentBlocked && !groupPolicyBlocked && elevateIfBlocked) {
    std::wstring cmdArgs =
        L"/c reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\webcam\" /v Value /t REG_SZ /d Allow /f"
        L" & reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\webcam\\NonPackaged\" /v Value /t REG_SZ /d Allow /f"
        L" & reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone\" /v Value /t REG_SZ /d Allow /f"
        L" & reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone\\NonPackaged\" /v Value /t REG_SZ /d Allow /f";

    SHELLEXECUTEINFOW sei = {sizeof(sei)};
    sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    sei.lpVerb = L"runas";
    sei.lpFile = L"cmd.exe";
    sei.lpParameters = cmdArgs.c_str();
    sei.nShow = SW_HIDE;
    if (::ShellExecuteExW(&sei)) {
      if (sei.hProcess != nullptr) {
        DWORD waitRes = ::WaitForSingleObject(sei.hProcess, 8000);
        timedOut = (waitRes == WAIT_TIMEOUT);
        ::CloseHandle(sei.hProcess);
      }
      hklmConsentBlocked = IsCameraBlockedByConsentStore();
      groupPolicyBlocked = IsCameraBlockedByGroupPolicy();
    } else if (::GetLastError() == ERROR_CANCELLED) {
      uacCancelled = true;
    }
  }

  const bool hklmBlocked = hklmConsentBlocked || groupPolicyBlocked;
  return flutter::EncodableMap{
      {flutter::EncodableValue("hkcuAllowed"), flutter::EncodableValue(hkcuOk)},
      {flutter::EncodableValue("hklmBlocked"), flutter::EncodableValue(hklmBlocked)},
      {flutter::EncodableValue("hklmConsentBlocked"), flutter::EncodableValue(hklmConsentBlocked)},
      {flutter::EncodableValue("groupPolicyBlocked"), flutter::EncodableValue(groupPolicyBlocked)},
      {flutter::EncodableValue("uacCancelled"), flutter::EncodableValue(uacCancelled)},
      {flutter::EncodableValue("timedOut"), flutter::EncodableValue(timedOut)},
      {flutter::EncodableValue("subkeysUpdated"), flutter::EncodableValue(subkeysUpdated)},
  };
}

bool IsAllowedShellOpenTarget(const std::wstring& wfile) {
  if (wfile.empty()) return false;
  std::wstring lower = wfile;
  std::transform(lower.begin(), lower.end(), lower.begin(), ::towlower);

  // Reject command separators or URI schemes passed through shellOpen
  if (lower.find(L"://") != std::wstring::npos ||
      lower.find(L'&') != std::wstring::npos ||
      lower.find(L'|') != std::wstring::npos ||
      lower.find(L';') != std::wstring::npos) {
    return false;
  }

  // 1. Explicitly allowlisted Office executable names
  static const wchar_t* kAllowedApps[] = {
      L"winword.exe", L"winword",
      L"excel.exe", L"excel",
      L"powerpnt.exe", L"powerpnt",
      L"wps.exe", L"wps",
      L"et.exe", L"et",
      L"wpp.exe", L"wpp",
      L"soffice.exe", L"soffice",
  };
  for (const wchar_t* app : kAllowedApps) {
    if (lower == app) {
      return true;
    }
  }

  // 2. Existing local Office/PDF document file ONLY (never arbitrary .exe/.bat/.cmd/.ps1/.vbs)
  std::error_code ec;
  std::filesystem::path p(wfile);
  if (std::filesystem::is_regular_file(p, ec)) {
    std::wstring ext = p.extension().wstring();
    std::transform(ext.begin(), ext.end(), ext.begin(), ::towlower);
    if (ext == L".doc" || ext == L".docx" ||
        ext == L".xls" || ext == L".xlsx" ||
        ext == L".ppt" || ext == L".pptx" ||
        ext == L".pdf") {
      return true;
    }
  }
  return false;
}

}  // namespace

void RegisterKioskHookChannel(flutter::BinaryMessenger* messenger, HWND windowHandle) {
  if (messenger == nullptr) return;

  if (windowHandle != nullptr) {
    g_mainWindowHandle = windowHandle;
    std::cout << "[KioskHook] Main window HWND registered: " << windowHandle << std::endl;
    AttachNativeMenuBar(windowHandle);
  }

  g_kioskChannelAlive.store(true);
  g_kioskChannel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger,
      "ara_desktop/kiosk_hook",
      &flutter::StandardMethodCodec::GetInstance());

  g_kioskChannel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const std::string& method = call.method_name();

        if (method == "setHook") {
          bool enable = false;
          bool allowAltTab = false;
          const auto* args = call.arguments();
          if (args != nullptr) {
            if (std::holds_alternative<bool>(*args)) {
              enable = std::get<bool>(*args);
            } else if (std::holds_alternative<flutter::EncodableMap>(*args)) {
              const auto& map = std::get<flutter::EncodableMap>(*args);
              auto it = map.find(flutter::EncodableValue("enabled"));
              if (it != map.end() && std::holds_alternative<bool>(it->second)) {
                enable = std::get<bool>(it->second);
              }
              auto altIt = map.find(flutter::EncodableValue("allowAltTab"));
              if (altIt != map.end() && std::holds_alternative<bool>(altIt->second)) {
                allowAltTab = std::get<bool>(altIt->second);
              }
            }
          }
          SetKioskHookEnabled(enable, allowAltTab);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setWindowLock") {
          bool lock = false;
          const auto* args = call.arguments();
          if (args != nullptr) {
            if (std::holds_alternative<bool>(*args)) {
              lock = std::get<bool>(*args);
            } else if (std::holds_alternative<flutter::EncodableMap>(*args)) {
              const auto& map = std::get<flutter::EncodableMap>(*args);
              auto it = map.find(flutter::EncodableValue("locked"));
              if (it != map.end() && std::holds_alternative<bool>(it->second)) {
                lock = std::get<bool>(it->second);
              }
            }
          }
          SetWindowControlsLocked(lock);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "forceForeground") {
          bool ok = ForceWindowToForeground(g_mainWindowHandle);
          result->Success(flutter::EncodableValue(ok));
        } else if (method == "blockUnauthorizedWindow") {
          int64_t hwndVal = 0;
          int64_t pidVal = 0;
          const auto* args = call.arguments();
          if (args != nullptr && std::holds_alternative<flutter::EncodableMap>(*args)) {
            const auto& map = std::get<flutter::EncodableMap>(*args);
            auto hit = map.find(flutter::EncodableValue("hwnd"));
            if (hit != map.end()) {
              if (std::holds_alternative<int64_t>(hit->second)) hwndVal = std::get<int64_t>(hit->second);
              else if (std::holds_alternative<int32_t>(hit->second)) hwndVal = std::get<int32_t>(hit->second);
            }
            auto pit = map.find(flutter::EncodableValue("pid"));
            if (pit != map.end()) {
              if (std::holds_alternative<int64_t>(pit->second)) pidVal = std::get<int64_t>(pit->second);
              else if (std::holds_alternative<int32_t>(pit->second)) pidVal = std::get<int32_t>(pit->second);
            }
          }

          DWORD targetPid = static_cast<DWORD>(pidVal);
          HWND targetHwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(hwndVal));
          if (targetPid != 0 && IsProcessHigherIntegrityThanSelf(targetPid)) {
            result->Success(flutter::EncodableValue(flutter::EncodableMap{
                {flutter::EncodableValue("blocked"), flutter::EncodableValue(false)},
                {flutter::EncodableValue("elevated"), flutter::EncodableValue(true)},
                {flutter::EncodableValue("foregroundAcquired"), flutter::EncodableValue(false)},
            }));
            return;
          }

          if (targetHwnd != nullptr && ::IsWindow(targetHwnd)) {
            // Non-blocking async minimize so frozen/hung target apps can NEVER freeze ARA Assessment.
            ::PostMessageW(targetHwnd, WM_SYSCOMMAND, SC_MINIMIZE, 0);
            ::ShowWindowAsync(targetHwnd, SW_MINIMIZE);
          }
          bool fgAcquired = ForceWindowToForeground(g_mainWindowHandle);
          result->Success(flutter::EncodableValue(flutter::EncodableMap{
              {flutter::EncodableValue("blocked"), flutter::EncodableValue(true)},
              {flutter::EncodableValue("elevated"), flutter::EncodableValue(false)},
              {flutter::EncodableValue("foregroundAcquired"), flutter::EncodableValue(fgAcquired)},
          }));
        } else if (method == "showUtilitiesMenu") {
          double x = 8.0;
          double y = 30.0;
          const auto* args = call.arguments();
          if (args != nullptr && std::holds_alternative<flutter::EncodableMap>(*args)) {
            const auto& map = std::get<flutter::EncodableMap>(*args);
            auto xit = map.find(flutter::EncodableValue("x"));
            if (xit != map.end() && std::holds_alternative<double>(xit->second)) {
              x = std::get<double>(xit->second);
            }
            auto yit = map.find(flutter::EncodableValue("y"));
            if (yit != map.end() && std::holds_alternative<double>(yit->second)) {
              y = std::get<double>(yit->second);
            }
          }
          std::string selected;
          if (g_mainWindowHandle != nullptr && ::IsWindow(g_mainWindowHandle)) {
            POINT pt = {static_cast<LONG>(std::lround(x)), static_cast<LONG>(std::lround(y))};
            ::ClientToScreen(g_mainWindowHandle, &pt);
            HMENU hPopup = ::CreatePopupMenu();
            if (hPopup != nullptr) {
              ::AppendMenuW(hPopup, MF_STRING, ID_MENU_WORD, L"Microsoft Word");
              ::AppendMenuW(hPopup, MF_STRING, ID_MENU_POWERPOINT, L"Microsoft PowerPoint");
              ::SetForegroundWindow(g_mainWindowHandle);
              UINT cmd = static_cast<UINT>(::TrackPopupMenuEx(
                  hPopup,
                  TPM_RETURNCMD | TPM_NONOTIFY | TPM_LEFTALIGN | TPM_TOPALIGN,
                  pt.x,
                  pt.y,
                  g_mainWindowHandle,
                  nullptr));
              ::DestroyMenu(hPopup);
              if (cmd == ID_MENU_WORD) {
                selected = "word";
              } else if (cmd == ID_MENU_POWERPOINT) {
                selected = "powerpoint";
              }
            }
          }
          result->Success(flutter::EncodableValue(selected));
        } else if (method == "isHookActive") {
          result->Success(flutter::EncodableValue(g_isKioskHookActive));
        } else if (method == "isWindowLocked") {
          result->Success(flutter::EncodableValue(g_isWindowControlsLocked));
        } else if (method == "forceCameraAccess") {
          bool elevateIfBlocked = false;
          const auto* args = call.arguments();
          if (args != nullptr && std::holds_alternative<flutter::EncodableMap>(*args)) {
            const auto& map = std::get<flutter::EncodableMap>(*args);
            auto it = map.find(flutter::EncodableValue("elevateIfBlocked"));
            if (it != map.end() && std::holds_alternative<bool>(it->second)) {
              elevateIfBlocked = std::get<bool>(it->second);
            }
          }
          bool expectedInFlight = false;
          if (!g_cameraCheckInFlight.compare_exchange_strong(expectedInFlight, true)) {
            flutter::EncodableMap busyMap;
            busyMap[flutter::EncodableValue("hkcuAllowed")] = flutter::EncodableValue(true);
            busyMap[flutter::EncodableValue("hklmBlocked")] = flutter::EncodableValue(false);
            busyMap[flutter::EncodableValue("hklmConsentBlocked")] = flutter::EncodableValue(false);
            busyMap[flutter::EncodableValue("groupPolicyBlocked")] = flutter::EncodableValue(false);
            busyMap[flutter::EncodableValue("uacCancelled")] = flutter::EncodableValue(false);
            busyMap[flutter::EncodableValue("timedOut")] = flutter::EncodableValue(false);
            busyMap[flutter::EncodableValue("subkeysUpdated")] = flutter::EncodableValue(0);
            result->Success(flutter::EncodableValue(busyMap));
            return;
          }
          HWND notifyHwnd = g_mainWindowHandle;
          const uint64_t requestId = g_nextAsyncRequestId++;
          g_pendingCameraResults[requestId] = std::move(result);
          std::thread([elevateIfBlocked, notifyHwnd, requestId]() {
            ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
            auto* outcome = new CameraAccessOutcome();
            outcome->requestId = requestId;
            outcome->statusMap = ForceWindowsCameraAndMicAccess(elevateIfBlocked);
            ::CoUninitialize();
            g_cameraCheckInFlight.store(false);
            if (g_kioskChannelAlive.load() && notifyHwnd != nullptr && ::IsWindow(notifyHwnd)) {
              if (!::PostMessageW(notifyHwnd, WM_APP_CAMERA_ACCESS_RESULT, 0, reinterpret_cast<LPARAM>(outcome))) {
                delete outcome;
              }
            } else {
              delete outcome;
            }
          }).detach();
        } else if (method == "openWindowsCameraSettings") {
          // Defense-in-depth: refuse opening Windows Settings while exam kiosk hook is active.
          if (g_isKioskHookActive) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          // Offload ShellExecuteW off the Win32 UI thread to prevent WH_KEYBOARD_LL timeout stalls.
          std::thread([]() {
            ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
            ::ShellExecuteW(nullptr, L"open", L"ms-settings:privacy-webcam", nullptr, nullptr, SW_SHOWNORMAL);
            ::CoUninitialize();
          }).detach();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "shellOpen") {
          std::string file;
          std::string params;
          const auto* args = call.arguments();
          if (args != nullptr && std::holds_alternative<flutter::EncodableMap>(*args)) {
            const auto& map = std::get<flutter::EncodableMap>(*args);
            auto it = map.find(flutter::EncodableValue("file"));
            if (it != map.end() && std::holds_alternative<std::string>(it->second)) {
              file = std::get<std::string>(it->second);
            }
            auto pit = map.find(flutter::EncodableValue("params"));
            if (pit != map.end() && std::holds_alternative<std::string>(pit->second)) {
              params = std::get<std::string>(pit->second);
            }
          }
          auto toWide = [](const std::string& s) {
            int len = ::MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
            std::wstring w(len > 0 ? len - 1 : 0, L'\0');
            if (len > 1) {
              ::MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), len);
            }
            return w;
          };
          std::wstring wfile = toWide(file);
          std::wstring wparams = toWide(params);
          if (wfile.empty() || !IsAllowedShellOpenTarget(wfile)) {
#ifndef NDEBUG
            std::cerr << "[KioskHook] Blocked unauthorized shellOpen target: " << file << std::endl;
#endif
            result->Success(flutter::EncodableValue(false));
            return;
          }
          // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-flutter-performance-and-webview2/SKILL.md):
          // Execute ShellExecuteExW on a background thread so slow Office/AV launches NEVER block
          // the Win32 UI thread or exceed Windows' 300ms LowLevelHooksTimeout (WH_KEYBOARD_LL unhook).
          HWND notifyHwnd = g_mainWindowHandle;
          const uint64_t requestId = g_nextAsyncRequestId++;
          g_pendingShellOpenResults[requestId] = std::move(result);
          std::thread([wfile = std::move(wfile), wparams = std::move(wparams), notifyHwnd, requestId]() {
            ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
            SHELLEXECUTEINFOW sei = {sizeof(sei)};
            sei.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
            sei.lpVerb = L"open";
            sei.lpFile = wfile.c_str();
            sei.lpParameters = wparams.empty() ? nullptr : wparams.c_str();
            sei.nShow = SW_SHOWNORMAL;
            bool ok = ::ShellExecuteExW(&sei) == TRUE;
            ::CoUninitialize();

            auto* outcome = new ShellOpenOutcome{requestId, ok};
            if (g_kioskChannelAlive.load() && notifyHwnd != nullptr && ::IsWindow(notifyHwnd)) {
              if (!::PostMessageW(notifyHwnd, WM_APP_SHELL_OPEN_RESULT, 0, reinterpret_cast<LPARAM>(outcome))) {
                delete outcome;
              }
            } else {
              delete outcome;
            }
          }).detach();
        } else if (method == "cleanup") {
          CleanupKioskHook();
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}
