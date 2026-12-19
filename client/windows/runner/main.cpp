#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <sddl.h>
#include <string>

#include "flutter_window.h"
#include "utils.h"

// Register mirrorspeed:// and jinsuapp:// as URL protocols in the Windows
// registry so the OS knows to launch this app for those schemes.
static void RegisterUrlSchemes() {
  wchar_t exe_path[MAX_PATH] = {};
  GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  std::wstring cmd = L"\"" + std::wstring(exe_path) + L"\" \"%1\"";

  const wchar_t* schemes[] = {L"mirrorspeed", L"jinsuapp"};
  for (const wchar_t* scheme : schemes) {
    std::wstring base = std::wstring(L"Software\\Classes\\") + scheme;

    HKEY key = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, base.c_str(), 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr,
                        &key, nullptr) != ERROR_SUCCESS) continue;

    std::wstring desc = std::wstring(L"URL:") + scheme + L" Protocol";
    RegSetValueExW(key, nullptr, 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(desc.c_str()),
                   static_cast<DWORD>((desc.size() + 1) * sizeof(wchar_t)));
    RegSetValueExW(key, L"URL Protocol", 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(L""),
                   static_cast<DWORD>(sizeof(wchar_t)));

    HKEY cmd_key = nullptr;
    if (RegCreateKeyExW(key, L"shell\\open\\command", 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr,
                        &cmd_key, nullptr) == ERROR_SUCCESS) {
      RegSetValueExW(cmd_key, nullptr, 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(cmd.c_str()),
                     static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t)));
      RegCloseKey(cmd_key);
    }
    RegCloseKey(key);
  }
}

// Single-instance handling:
// When Windows launches a 2nd instance for an OAuth callback URL, forward
// the URL to the already-running window via WM_COPYDATA and exit.
static const wchar_t* kMutexName   = L"MirrorSpeedVPN_SingleInstance";
static const wchar_t* kWindowClass = L"FLUTTER_RUNNER_WIN32_WINDOW";
static const wchar_t* kWindowTitle = L"MirrorSpeed VPN";

// 跨完整性级别(IL)可用的 mutex 安全描述符。
// exe manifest 是 requireAdministrator，正常启动=高 IL；但经 CreateProcess
// （非 ShellExecute，如终端里直接敲命令/脚本拉起）启动时按父进程令牌运行=
// 中低 IL。默认 ACL 下高 IL 进程建的 mutex，低 IL 进程 CreateMutexW 会得到
// ERROR_ACCESS_DENIED（不是 ALREADY_EXISTS）→ 漏过单实例检查开出第二个窗口。
// 加低完整性标签(ML NW LW)+全员访问，任何 IL 都能命中去重。
static PSECURITY_DESCRIPTOR MutexSd() {
  static PSECURITY_DESCRIPTOR sd = [] {
    PSECURITY_DESCRIPTOR p = nullptr;
    ConvertStringSecurityDescriptorToSecurityDescriptorW(
        L"D:(A;;GA;;;WD)S:(ML;;NW;;;LW)", SDDL_REVISION_1, &p, nullptr);
    return p;
  }();
  return sd;
}

// APPLINK_MSG_ID must match the value in app_links_plugin.h: (WM_USER + 2)
static const ULONG_PTR kAppLinkMsgId = WM_USER + 2;

static bool ForwardToExistingInstance(const std::wstring& url) {
  HWND existing = FindWindowW(kWindowClass, kWindowTitle);
  if (!existing) return false;

  // app_links plugin reads lpData as char* (UTF-8), not wchar_t
  int len = WideCharToMultiByte(CP_UTF8, 0, url.c_str(), -1,
                                nullptr, 0, nullptr, nullptr);
  std::string urlUtf8(len, '\0');
  WideCharToMultiByte(CP_UTF8, 0, url.c_str(), -1,
                      &urlUtf8[0], len, nullptr, nullptr);

  COPYDATASTRUCT cds{};
  cds.dwData = kAppLinkMsgId;           // matches APPLINK_MSG_ID in plugin
  cds.cbData = static_cast<DWORD>(len); // includes null terminator
  cds.lpData = &urlUtf8[0];
  SendMessageW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds));
  return true;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Register URL schemes (idempotent)
  RegisterUrlSchemes();

  std::vector<std::string> args = GetCommandLineArguments();

  // Check if this launch was triggered by a deep-link URL
  std::wstring deep_link_url;
  if (!args.empty()) {
    const std::string& first = args[0];
    if (first.rfind("mirrorspeed://", 0) == 0 ||
        first.rfind("jinsuapp://",   0) == 0) {
      deep_link_url = std::wstring(first.begin(), first.end());
    }
  }

  // Single-instance: a 2nd launch never opens a 2nd window.
  SECURITY_ATTRIBUTES mutexSa{sizeof(mutexSa), MutexSd(), FALSE};
  HANDLE mutex = CreateMutexW(&mutexSa, TRUE, kMutexName);
  const DWORD mutexErr = GetLastError();
  if ((mutex && mutexErr == ERROR_ALREADY_EXISTS) ||
      (!mutex && mutexErr == ERROR_ACCESS_DENIED)) {
    // ACCESS_DENIED：同名 mutex 被更高 IL 的已运行实例持有（旧包建的 mutex
    // 没带宽松 SD）——同样说明已有实例在跑，照常退出。
    if (!deep_link_url.empty()) {
      // OAuth/deep-link launch → hand the URL to the running instance.
      ForwardToExistingInstance(deep_link_url);
    } else {
      // Plain re-launch → just bring the existing window to the foreground
      // (it may be hidden in the tray or minimized).
      HWND existing = FindWindowW(kWindowClass, kWindowTitle);
      if (existing) {
        ShowWindow(existing, SW_SHOW);
        ShowWindow(existing, SW_RESTORE);
        SetForegroundWindow(existing);
      }
    }
    if (mutex) CloseHandle(mutex);
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(args));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  // Phone-style portrait window (the VPN UI is a single column; a wide
  // window looks empty).
  Win32Window::Size size(420, 860);
  if (!window.Create(L"MirrorSpeed VPN", origin, size)) {
    if (mutex) CloseHandle(mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (mutex) CloseHandle(mutex);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
