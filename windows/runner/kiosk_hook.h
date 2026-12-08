#ifndef RUNNER_KIOSK_HOOK_H_
#define RUNNER_KIOSK_HOOK_H_

#include <windows.h>
#include <flutter/binary_messenger.h>
#include <string>

// Custom WM_APP messages handled on the main Win32 UI thread.
constexpr UINT WM_APP_CAMERA_ACCESS_RESULT = WM_APP + 0x101;
constexpr UINT WM_APP_SUPERVISOR_SHORTCUT = WM_APP + 0x102;
constexpr UINT WM_APP_SHELL_OPEN_RESULT = WM_APP + 0x103;

// Registers the MethodChannel 'ara_desktop/kiosk_hook' with the binary messenger and main window handle.
void RegisterKioskHookChannel(flutter::BinaryMessenger* messenger, HWND windowHandle = nullptr);

// Forces the specified window (or main window) to the foreground without fighting UIPI-elevated windows.
// Returns true if the target window actually became the foreground window.
bool ForceWindowToForeground(HWND hwnd = nullptr);

// Sets whether the low-level keyboard hook blocks system shortcuts (Win, Alt+F4, Ctrl+Esc, Alt+Esc, PrintScreen).
// When allowAltTab is true (unified exam mode), Alt+Tab remains permitted for Word/PowerPoint switching.
void SetKioskHookEnabled(bool enabled, bool allowAltTab = false);

// Sets whether the native window controls (minimize, restore, close, double-click toolbar) are locked.
void SetWindowControlsLocked(bool locked);

// Returns true if the native window controls are currently locked.
bool IsWindowControlsLocked();

// Completely unhooks the Windows hook (called on window destruction).
void CleanupKioskHook();

// Menu command IDs for native Win32 Menu / Utilities popup
constexpr UINT ID_MENU_WORD = 1001;
constexpr UINT ID_MENU_EXCEL = 1002;
constexpr UINT ID_MENU_POWERPOINT = 1003;
constexpr UINT ID_MENU_REFRESH = 1004;

// Attaches the classic Win32 native MenuStrip/MenuBar (HMENU) to the main window
void AttachNativeMenuBar(HWND hwnd);

// Intercepts and renders the native Win32 MenuBar in dark mode matching the window title bar
bool HandleNativeMenuBarMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result);

// Handles WM_APP messages posted by async background workers or native WebView2 accelerator hooks
bool HandleKioskAppMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam, LRESULT* result);

// Notifies Dart via MethodChannel that an Office app was triggered
void NotifyOfficeAppLaunched(const std::string& appName);

// Notifies Dart via MethodChannel that refresh was requested
void NotifyRefreshRequested();

// Notifies Dart via MethodChannel that the dedicated supervisor shortcut was triggered
void NotifySupervisorShortcutRequested();

#endif  // RUNNER_KIOSK_HOOK_H_
