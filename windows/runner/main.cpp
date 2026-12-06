#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>
#include <functional>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return std::wstring();
  const int length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
      static_cast<int>(value.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring result(length, L'\0');
  ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                        static_cast<int>(value.size()), result.data(), length);
  return result;
}

std::string ArgumentValue(const std::vector<std::string>& arguments,
                          const std::string& flag) {
  for (size_t index = 0; index + 1 < arguments.size(); ++index) {
    if (arguments[index] == flag) return arguments[index + 1];
  }
  return std::string();
}

bool HasArgument(const std::vector<std::string>& arguments,
                 const std::string& flag) {
  return std::find(arguments.begin(), arguments.end(), flag) !=
         arguments.end();
}

void ClampWindowRectToWorkArea(RECT& rect, const RECT& work,
                               int margin = 12) {
  const LONG rect_margin = static_cast<LONG>(margin);
  const LONG max_width =
      (std::max)(1L, (work.right - work.left) - rect_margin * 2L);
  const LONG max_height =
      (std::max)(1L, (work.bottom - work.top) - rect_margin * 2L);
  const LONG width = std::clamp(rect.right - rect.left, 1L, max_width);
  const LONG height = std::clamp(rect.bottom - rect.top, 1L, max_height);
  const LONG min_left = work.left + rect_margin;
  const LONG max_left = work.right - rect_margin - width;
  const LONG min_top = work.top + rect_margin;
  const LONG max_top = work.bottom - rect_margin - height;

  rect.left = std::clamp(rect.left, min_left, max_left);
  rect.top = std::clamp(rect.top, min_top, max_top);
  rect.right = rect.left + width;
  rect.bottom = rect.top + height;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  PROCESS_POWER_THROTTLING_STATE throttling{};
  throttling.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
  throttling.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
  throttling.StateMask = 0;
  static_cast<void>(::SetProcessInformation(
      ::GetCurrentProcess(), ProcessPowerThrottling, &throttling,
      sizeof(throttling)));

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

  const bool is_chat = HasArgument(command_line_arguments, "--chat");
  const bool is_temp_chat =
      HasArgument(command_line_arguments, "--temp-student");
  const bool is_group = HasArgument(command_line_arguments, "--group");
  const bool is_secondary = is_chat || is_temp_chat || is_group;
  const std::string window_id =
      is_chat ? ArgumentValue(command_line_arguments, "--chat")
              : is_temp_chat
                    ? ArgumentValue(command_line_arguments, "--temp-student")
                    : ArgumentValue(command_line_arguments, "--group");
  const std::wstring supplied_title =
      Utf8ToWide(ArgumentValue(command_line_arguments, "--title"));
  const std::wstring window_title =
      is_secondary && !supplied_title.empty()
          ? supplied_title + L" - PeachTalk"
          : L"PeachTalk";

  if (!is_temp_chat) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW",
                                  window_title.c_str());
    if (existing != nullptr) {
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      RECT existing_rect{};
      HMONITOR existing_monitor =
          ::MonitorFromWindow(existing, MONITOR_DEFAULTTONEAREST);
      MONITORINFO existing_monitor_info{sizeof(existing_monitor_info)};
      if (::GetWindowRect(existing, &existing_rect) &&
          ::GetMonitorInfoW(existing_monitor, &existing_monitor_info)) {
        const RECT& existing_work = existing_monitor_info.rcWork;
        if (existing_rect.left < existing_work.left ||
            existing_rect.right > existing_work.right ||
            existing_rect.top < existing_work.top ||
            existing_rect.bottom > existing_work.bottom) {
          ClampWindowRectToWorkArea(existing_rect, existing_work);
          ::SetWindowPos(
              existing, nullptr, static_cast<int>(existing_rect.left),
              static_cast<int>(existing_rect.top),
              static_cast<int>(existing_rect.right - existing_rect.left),
              static_cast<int>(existing_rect.bottom - existing_rect.top),
              SWP_NOZORDER | SWP_NOACTIVATE);
        }
      }
      ::SetWindowPos(existing, HWND_TOPMOST, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
      ::SetWindowPos(existing, HWND_NOTOPMOST, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
      ::SetForegroundWindow(existing);
      ::BringWindowToTop(existing);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  HWND main_window =
      ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"PeachTalk");
  HMONITOR monitor = main_window != nullptr
                         ? ::MonitorFromWindow(main_window,
                                               MONITOR_DEFAULTTONEAREST)
                         : ::MonitorFromPoint(POINT{0, 0},
                                              MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO monitor_info{sizeof(monitor_info)};
  ::GetMonitorInfoW(monitor, &monitor_info);
  const RECT work = monitor_info.rcWork;
  const int work_width = work.right - work.left;
  const int work_height = work.bottom - work.top;
  const double scale =
      static_cast<double>(FlutterDesktopGetDpiForMonitor(monitor)) / 96.0;
  const int logical_width = 460;
  const int logical_height = is_secondary ? 760 : 840;
  const int max_width = (std::max)(1, work_width - 24);
  const int max_height = (std::max)(1, work_height - 24);
  const int min_width = (std::min)(360, max_width);
  const int min_height = (std::min)(480, max_height);
  int phys_width = std::clamp(
      static_cast<int>(logical_width * scale), min_width, max_width);
  int phys_height = std::clamp(
      static_cast<int>(logical_height * scale), min_height, max_height);
  const int cascade = is_secondary
                          ? static_cast<int>(
                                (std::hash<std::string>{}(window_id) % 5) * 28)
                          : 0;
  int phys_x = work.left + (work_width - phys_width) / 2 + cascade;
  int phys_y = work.top + (work_height - phys_height) / 2 + cascade;
  RECT main_rect{};
  if (is_secondary && main_window != nullptr && !::IsIconic(main_window) &&
      !::IsZoomed(main_window) &&
      ::GetWindowRect(main_window, &main_rect)) {
    if (main_rect.right + 12 + cascade + phys_width <= work.right - 12) {
      phys_x = main_rect.right + 12 + cascade;
      phys_y = main_rect.top + cascade;
    } else if (main_rect.left - 12 - phys_width >= work.left + 12) {
      phys_x = main_rect.left - 12 - phys_width;
      phys_y = main_rect.top + cascade;
    }
  }
  RECT placement_rect{static_cast<LONG>(phys_x), static_cast<LONG>(phys_y),
                      static_cast<LONG>(phys_x + phys_width),
                      static_cast<LONG>(phys_y + phys_height)};
  ClampWindowRectToWorkArea(placement_rect, work);
  phys_x = static_cast<int>(placement_rect.left);
  phys_y = static_cast<int>(placement_rect.top);
  phys_width = static_cast<int>(placement_rect.right - placement_rect.left);
  phys_height = static_cast<int>(placement_rect.bottom - placement_rect.top);

  if (!window.Create(window_title, Win32Window::Point(40, 40),
                     Win32Window::Size(logical_width, logical_height))) {
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  HWND hwnd = window.GetHandle();
  if (hwnd != nullptr) {
    ::SetWindowPos(hwnd, HWND_TOPMOST, phys_x, phys_y, phys_width, phys_height,
                   SWP_SHOWWINDOW);
    RECT actual_rect{};
    HMONITOR actual_monitor =
        ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO actual_monitor_info{sizeof(actual_monitor_info)};
    if (::GetWindowRect(hwnd, &actual_rect) &&
        ::GetMonitorInfoW(actual_monitor, &actual_monitor_info)) {
      const RECT& actual_work = actual_monitor_info.rcWork;
      if (actual_rect.left < actual_work.left ||
          actual_rect.right > actual_work.right ||
          actual_rect.top < actual_work.top ||
          actual_rect.bottom > actual_work.bottom) {
        ClampWindowRectToWorkArea(actual_rect, actual_work);
        ::SetWindowPos(
            hwnd, HWND_TOPMOST, static_cast<int>(actual_rect.left),
            static_cast<int>(actual_rect.top),
            static_cast<int>(actual_rect.right - actual_rect.left),
            static_cast<int>(actual_rect.bottom - actual_rect.top),
            SWP_SHOWWINDOW);
      }
    }
    ::SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    ::SetForegroundWindow(hwnd);
    ::BringWindowToTop(hwnd);
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
