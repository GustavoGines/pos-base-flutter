#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Busca y trae al frente la ventana existente de Caja4U / Sistema_POS.exe
// cuando el usuario intenta abrir una segunda instancia.
void FocusExistingCaja4uWindow() {
  HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW",
                                L"Caja4U  \x2022  by Dev4U");
  if (!existing) {
    wchar_t self_path[MAX_PATH] = {0};
    const DWORD self_len = ::GetModuleFileNameW(nullptr, self_path, MAX_PATH);
    const DWORD self_pid = ::GetCurrentProcessId();

    HWND candidate =
        ::FindWindowExW(nullptr, nullptr, L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
    while (candidate != nullptr) {
      DWORD wnd_pid = 0;
      ::GetWindowThreadProcessId(candidate, &wnd_pid);
      if (wnd_pid != 0 && wnd_pid != self_pid && self_len > 0) {
        HANDLE proc =
            ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, wnd_pid);
        if (proc != nullptr) {
          wchar_t proc_path[MAX_PATH] = {0};
          DWORD proc_len = MAX_PATH;
          if (::QueryFullProcessImageNameW(proc, 0, proc_path, &proc_len) &&
              ::_wcsicmp(proc_path, self_path) == 0) {
            existing = candidate;
            ::CloseHandle(proc);
            break;
          }
          ::CloseHandle(proc);
        }
      }
      candidate = ::FindWindowExW(nullptr, candidate,
                                  L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
    }
  }

  if (existing != nullptr) {
    if (::IsIconic(existing)) {
      ::ShowWindow(existing, SW_RESTORE);
    } else {
      ::ShowWindow(existing, SW_SHOW);
    }
    ::SetForegroundWindow(existing);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Single-instance guard (Win32 Mutex de sesión local):
  // Impide abrir dos ventanas simultáneas de Sistema_POS.exe que bloqueen binarios
  // durante actualizaciones OTA. Contempla tanto ERROR_ALREADY_EXISTS como
  // ERROR_ACCESS_DENIED (si la primera instancia corre temporalmente elevada).
  HANDLE single_instance_mutex = ::CreateMutexW(
      nullptr, FALSE, L"Local\\Dev4U_Caja4U_SistemaPOS_SingleInstance_Mutex");
  const DWORD mutex_err = ::GetLastError();
  if (mutex_err == ERROR_ALREADY_EXISTS || mutex_err == ERROR_ACCESS_DENIED) {
    FocusExistingCaja4uWindow();
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1000, 680);
  if (!window.Create(L"Caja4U  \x2022  by Dev4U", origin, size)) {
    if (single_instance_mutex != nullptr) {
      ::CloseHandle(single_instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  // Maximizar la ventana al arrancar
  ::ShowWindow(::GetActiveWindow(), SW_SHOWMAXIMIZED);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_instance_mutex != nullptr) {
    ::CloseHandle(single_instance_mutex);
  }
  return EXIT_SUCCESS;
}
