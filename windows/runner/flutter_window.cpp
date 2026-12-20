#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shobjidl.h>

#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

std::vector<std::string> PickMultipleDirectoriesWin32(
    HWND owner,
    const std::string& title_utf8) {
  std::vector<std::string> paths;
  IFileOpenDialog* dialog = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr) || dialog == nullptr) {
    return paths;
  }

  DWORD options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_ALLOWMULTISELECT |
                       FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
  }

  if (!title_utf8.empty()) {
    int wide_len = MultiByteToWideChar(CP_UTF8, 0, title_utf8.c_str(), -1,
                                       nullptr, 0);
    if (wide_len > 0) {
      std::wstring wide_title(static_cast<size_t>(wide_len), L'\0');
      MultiByteToWideChar(CP_UTF8, 0, title_utf8.c_str(), -1,
                          wide_title.data(), wide_len);
      dialog->SetTitle(wide_title.c_str());
    }
  }

  hr = dialog->Show(owner);
  if (SUCCEEDED(hr)) {
    IShellItemArray* results = nullptr;
    if (SUCCEEDED(dialog->GetResults(&results)) && results != nullptr) {
      DWORD count = 0;
      if (SUCCEEDED(results->GetCount(&count))) {
        for (DWORD i = 0; i < count; ++i) {
          IShellItem* item = nullptr;
          if (SUCCEEDED(results->GetItemAt(i, &item)) && item != nullptr) {
            PWSTR raw_path = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw_path)) &&
                raw_path != nullptr) {
              std::string utf8 = Utf8FromUtf16(raw_path);
              if (!utf8.empty()) {
                paths.push_back(std::move(utf8));
              }
              CoTaskMemFree(raw_path);
            }
            item->Release();
          }
        }
      }
      results->Release();
    }
  }

  dialog->Release();
  return paths;
}

}  // namespace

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

  desktop_picker_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.chen079.ai_draw_playground/desktop_picker",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_picker_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "pickMultipleDirectories") {
          std::string title;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("title"));
            if (it != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it->second)) {
                title = *s;
              }
            }
          }
          auto dirs = PickMultipleDirectoriesWin32(GetHandle(), title);
          flutter::EncodableList list;
          list.reserve(dirs.size());
          for (auto& d : dirs) {
            list.emplace_back(std::move(d));
          }
          result->Success(flutter::EncodableValue(std::move(list)));
        } else {
          result->NotImplemented();
        }
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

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
  desktop_picker_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
