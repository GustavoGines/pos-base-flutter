#include "flutter_window.h"

#ifdef _DEBUG
#include <commctrl.h>
#pragma comment(lib, "comctl32.lib")
#ifndef WM_GETOBJECT
#define WM_GETOBJECT 0x003D
#endif
#endif

#include <optional>

#include "flutter/generated_plugin_registrant.h"

#ifdef _DEBUG
namespace {

constexpr UINT_PTR kDebugSuppressUiaSubclassId = 1;

// En modo Debug, Windows 11 y herramientas en segundo plano envian WM_GETOBJECT
// tanto al HWND contenedor como directamente al HWND hijo (FlutterView), lo que
// activa AccessibilityBridgeWindows e inunda stderr con errores conocidos del
// motor C++ de Flutter (accessibility_bridge.cc(114) Failed to update ui::AXTree).
// Se limita estrictamente a _DEBUG para preservar al 100% UI Automation en
// Release (auto-invocacion del teclado tactil TabTip en monitores touch POS, etc.).
LRESULT CALLBACK DebugSuppressUiaSubclassProc(
    HWND hwnd,
    UINT message,
    WPARAM wparam,
    LPARAM lparam,
    UINT_PTR /*uIdSubclass*/,
    DWORD_PTR /*dwRefData*/) noexcept {
  if (message == WM_GETOBJECT) {
    return 0;
  }
  return ::DefSubclassProc(hwnd, message, wparam, lparam);
}

}  // namespace
#endif

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  HWND child_hwnd = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(child_hwnd);
#ifdef _DEBUG
  if (child_hwnd != nullptr) {
    ::SetWindowSubclass(child_hwnd, &DebugSuppressUiaSubclassProc,
                        kDebugSuppressUiaSubclassId, 0);
  }
#endif

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
#ifdef _DEBUG
    if (flutter_controller_->view() != nullptr) {
      HWND child_hwnd = flutter_controller_->view()->GetNativeWindow();
      if (child_hwnd != nullptr) {
        ::RemoveWindowSubclass(child_hwnd, &DebugSuppressUiaSubclassProc,
                               kDebugSuppressUiaSubclassId);
      }
    }
#endif
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
#ifdef _DEBUG
  if (message == WM_GETOBJECT) {
    return 0;
  }
#endif

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
