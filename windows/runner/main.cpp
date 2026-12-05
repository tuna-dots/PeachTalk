#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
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

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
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
  const std::string student_id =
      is_chat ? ArgumentValue(command_line_arguments, "--chat")
              : ArgumentValue(command_line_arguments, "--temp-student");
  const std::wstring supplied_title =
      Utf8ToWide(ArgumentValue(command_line_arguments, "--title"));
  const std::wstring window_title =
      (is_chat || is_temp_chat) && !supplied_title.empty()
          ? supplied_title + L" - PeachTalk"
          : L"PeachTalk";

  if (!is_temp_chat) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW",
                                  window_title.c_str());
    if (existing != nullptr) {
      ::ShowWindow(existing, SW_RESTORE);
      ::SetForegroundWindow(existing);
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(60, 60);
  Win32Window::Size size(460, 840);
  if (is_chat || is_temp_chat) {
    size = Win32Window::Size(460, 760);
    RECT main_rect{};
    HWND main_window =
        ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"PeachTalk");
    const int cascade =
        static_cast<int>((std::hash<std::string>{}(student_id) % 5) * 28);
    int x = 60 + cascade;
    int y = 60 + cascade;
    if (main_window != nullptr && ::GetWindowRect(main_window, &main_rect)) {
      x = main_rect.right + 16 + cascade;
      y = main_rect.top + cascade;
    }
    RECT work_area{};
    if (::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work_area, 0)) {
      const int min_x = static_cast<int>(work_area.left);
      const int max_x = (std::max)(
          min_x,
          static_cast<int>(work_area.right) - static_cast<int>(size.width));
      const int min_y = static_cast<int>(work_area.top);
      const int max_y = (std::max)(
          min_y,
          static_cast<int>(work_area.bottom) - static_cast<int>(size.height));
      x = std::clamp(x, min_x, max_x);
      y = std::clamp(y, min_y, max_y);
    }
    origin = Win32Window::Point(x, y);
  }
  if (!window.Create(window_title, origin, size)) {
    ::CoUninitialize();
    return EXIT_FAILURE;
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
