#include "../utils/log.h"
#include "custom_platform_view.h"

#include <algorithm>
#include <cmath>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_result_functions.h>

#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
#ifdef HAVE_FLUTTER_D3D_TEXTURE
#include "texture_bridge_gpu.h"
#else
#include "texture_bridge_fallback.h"
#endif
#endif

namespace flutter_inappwebview_plugin
{
  constexpr auto kErrorInvalidArgs = "invalidArguments";

  constexpr auto kMethodSetBounds = "setBounds";
  constexpr auto kMethodSetVisible = "setVisible";
  constexpr auto kMethodSetSize = "setSize";
  constexpr auto kMethodSetPosition = "setPosition";
  constexpr auto kMethodSetCursorPos = "setCursorPos";
  constexpr auto kMethodSetPointerUpdate = "setPointerUpdate";
  constexpr auto kMethodSetPointerButton = "setPointerButton";
  constexpr auto kMethodSetScrollDelta = "setScrollDelta";
  constexpr auto kMethodSetFpsLimit = "setFpsLimit";

  constexpr auto kEventType = "type";
  constexpr auto kEventValue = "value";

#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
  static const std::optional<std::pair<double, double>> GetPointFromArgs(
    const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || list->size() != 2) {
      return std::nullopt;
    }
    const auto x = std::get_if<double>(&(*list)[0]);
    const auto y = std::get_if<double>(&(*list)[1]);
    if (!x || !y) {
      return std::nullopt;
    }
    return std::make_pair(*x, *y);
  }
#endif

  static const std::optional<std::tuple<double, double, double>>
    GetPointAndScaleFactorFromArgs(const flutter::EncodableValue* args)
  {
    const flutter::EncodableList* list =
      std::get_if<flutter::EncodableList>(args);
    if (!list || list->size() != 3) {
      return std::nullopt;
    }
    const auto x = std::get_if<double>(&(*list)[0]);
    const auto y = std::get_if<double>(&(*list)[1]);
    const auto z = std::get_if<double>(&(*list)[2]);
    if (!x || !y || !z) {
      return std::nullopt;
    }
    return std::make_tuple(*x, *y, *z);
  }

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
  CustomPlatformView::CustomPlatformView(flutter::BinaryMessenger* messenger,
    HWND hwnd,
    std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView,
    int64_t viewId,
    bool initiallyVisible)
    : hwnd_(hwnd),
      view(std::move(webView)),
      is_visible_(initiallyVisible),
      texture_id_(viewId)
  {
    const auto method_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_);
    method_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, method_channel_name,
        &flutter::StandardMethodCodec::GetInstance());
    method_channel_->SetMethodCallHandler([this](const auto& call, auto result)
      {
        HandleMethodCall(call, std::move(result));
      });

    const auto event_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_) + "_events";
    event_channel_ =
      std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
        messenger, event_channel_name,
        &flutter::StandardMethodCodec::GetInstance());

    auto handler = std::make_unique<
      flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
        [this](const flutter::EncodableValue* arguments,
          std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
          events)
        {
          event_sink_ = std::move(events);
          RegisterEventHandlers();
          return nullptr;
        },
        [this](const flutter::EncodableValue* arguments)
        {
          event_sink_ = nullptr;
          return nullptr;
        });

    event_channel_->SetStreamHandler(std::move(handler));
  }

  void CustomPlatformView::SetBounds(int x, int y, int width, int height)
  {
    const int safe_w = std::max<int>(1, width);
    const int safe_h = std::max<int>(1, height);
    const bool changed = !has_bounds_ || x != last_x_ || y != last_y_ || safe_w != last_w_ || safe_h != last_h_;
    last_x_ = x;
    last_y_ = y;
    last_w_ = safe_w;
    last_h_ = safe_h;
    has_bounds_ = true;

    if (hwnd_ && ::IsWindow(hwnd_)) {
      UINT flags = SWP_NOACTIVATE | (is_visible_ ? SWP_SHOWWINDOW : SWP_HIDEWINDOW);
      if (changed) {
        ::SetWindowPos(hwnd_, HWND_TOP, x, y, safe_w, safe_h, flags);
      } else {
        ::ShowWindow(hwnd_, is_visible_ ? SW_SHOWNA : SW_HIDE);
      }
    }

    if (view && changed) {
      view->setNativeBounds(safe_w, safe_h);
      view->notifyParentWindowPositionChanged();
    }
  }

  void CustomPlatformView::SetVisible(bool visible)
  {
    is_visible_ = visible;
    if (hwnd_ && ::IsWindow(hwnd_)) {
      if (is_visible_ && has_bounds_) {
        ::ShowWindow(hwnd_, SW_SHOWNA);
        if (view) {
          view->notifyParentWindowPositionChanged();
        }
      } else {
        // Restore Win32 keyboard focus to FLUTTERVIEW before hiding a focused WebView2 HWND
        // so Flutter modal dialogs (e.g., Supervisor PIN / JS Prompt autofocus) receive typing immediately.
        HWND focused = ::GetFocus();
        if (focused != nullptr && (focused == hwnd_ || ::IsChild(hwnd_, focused))) {
          HWND parent = ::GetParent(hwnd_);
          if (parent != nullptr && ::IsWindow(parent)) {
            ::SetFocus(parent);
          }
        }
        ::ShowWindow(hwnd_, SW_HIDE);
      }
    }
  }
#else
  static const std::string& GetCursorName(const HCURSOR cursor)
  {
    static const std::string kDefaultCursorName = "basic";
    static const std::pair<std::string, const wchar_t*> mappings[] = {
        {"allScroll", IDC_SIZEALL},
        {kDefaultCursorName, IDC_ARROW},
        {"click", IDC_HAND},
        {"forbidden", IDC_NO},
        {"help", IDC_HELP},
        {"move", IDC_SIZEALL},
        {"none", nullptr},
        {"noDrop", IDC_NO},
        {"precise", IDC_CROSS},
        {"progress", IDC_APPSTARTING},
        {"text", IDC_IBEAM},
        {"resizeColumn", IDC_SIZEWE},
        {"resizeDown", IDC_SIZENS},
        {"resizeDownLeft", IDC_SIZENESW},
        {"resizeDownRight", IDC_SIZENWSE},
        {"resizeLeft", IDC_SIZEWE},
        {"resizeLeftRight", IDC_SIZEWE},
        {"resizeRight", IDC_SIZEWE},
        {"resizeRow", IDC_SIZENS},
        {"resizeUp", IDC_SIZENS},
        {"resizeUpDown", IDC_SIZENS},
        {"resizeUpLeft", IDC_SIZENWSE},
        {"resizeUpRight", IDC_SIZENESW},
        {"resizeUpLeftDownRight", IDC_SIZENWSE},
        {"resizeUpRightDownLeft", IDC_SIZENESW},
        {"wait", IDC_WAIT},
    };

    static std::map<HCURSOR, std::string> cursors;
    static bool initialized = false;

    if (!initialized) {
      initialized = true;
      for (const auto& pair : mappings) {
        HCURSOR cursor_handle = LoadCursor(nullptr, pair.second);
        if (cursor_handle) {
          cursors[cursor_handle] = pair.first;
        }
      }
    }

    const auto it = cursors.find(cursor);
    if (it != cursors.end()) {
      return it->second;
    }
    return kDefaultCursorName;
  }

  CustomPlatformView::CustomPlatformView(flutter::BinaryMessenger* messenger,
    flutter::TextureRegistrar* texture_registrar,
    GraphicsContext* graphics_context,
    HWND hwnd,
    std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView)
    : hwnd_(hwnd), view(std::move(webView)), texture_registrar_(texture_registrar)
  {
#ifdef HAVE_FLUTTER_D3D_TEXTURE
    texture_bridge_ =
      std::make_unique<TextureBridgeGpu>(graphics_context, view->surface());

    flutter_texture_ =
      std::make_unique<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
        kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
        [bridge = static_cast<TextureBridgeGpu*>(texture_bridge_.get())](
          size_t width,
          size_t height) -> const FlutterDesktopGpuSurfaceDescriptor*
        {
          return bridge->GetSurfaceDescriptor(width, height);
        }));
#else
    texture_bridge_ = std::make_unique<TextureBridgeFallback>(
      graphics_context, view->surface());

    flutter_texture_ =
      std::make_unique<flutter::TextureVariant>(flutter::PixelBufferTexture(
        [bridge = static_cast<TextureBridgeFallback*>(texture_bridge_.get())](
          size_t width, size_t height) -> const FlutterDesktopPixelBuffer*
        {
          return bridge->CopyPixelBuffer(width, height);
        }));
#endif

    texture_id_ = texture_registrar->RegisterTexture(flutter_texture_.get());
    texture_bridge_->SetOnFrameAvailable(
      [this]() { texture_registrar_->MarkTextureFrameAvailable(texture_id_); });

    const auto method_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_);
    method_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        messenger, method_channel_name,
        &flutter::StandardMethodCodec::GetInstance());
    method_channel_->SetMethodCallHandler([this](const auto& call, auto result)
      {
        HandleMethodCall(call, std::move(result));
      });

    const auto event_channel_name = "com.pichillilorenzo/custom_platform_view_" + std::to_string(texture_id_) + "_events";
    event_channel_ =
      std::make_unique<flutter::EventChannel<flutter::EncodableValue>>(
        messenger, event_channel_name,
        &flutter::StandardMethodCodec::GetInstance());

    auto handler = std::make_unique<
      flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
        [this](const flutter::EncodableValue* arguments,
          std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&&
          events)
        {
          event_sink_ = std::move(events);
          RegisterEventHandlers();
          return nullptr;
        },
        [this](const flutter::EncodableValue* arguments)
        {
          return nullptr;
        });

    event_channel_->SetStreamHandler(std::move(handler));
  }
#endif

  void CustomPlatformView::UnregisterMethodCallHandler() const
  {
    if (method_channel_) {
      method_channel_->SetMethodCallHandler(nullptr);
      if (view && view->channelDelegate) {
        view->channelDelegate->UnregisterMethodCallHandler();
      }
    }
  }

  CustomPlatformView::~CustomPlatformView()
  {
    debugLog("dealloc CustomPlatformView");
    event_sink_ = nullptr;
    UnregisterMethodCallHandler();
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    // Close WebView2 controller BEFORE destroying the child container HWND.
    view = nullptr;
    if (hwnd_ && ::IsWindow(hwnd_)) {
      ::DestroyWindow(hwnd_);
      hwnd_ = nullptr;
    }
#else
    texture_registrar_->UnregisterTexture(texture_id_, nullptr);
#endif
  }

  void CustomPlatformView::RegisterEventHandlers()
  {
#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    if (!view) {
      return;
    }

    view->onSurfaceSizeChanged([this](size_t width, size_t height)
      {
        texture_bridge_->NotifySurfaceSizeChanged();
      });

    view->onCursorChanged([this](const HCURSOR cursor)
      {
        const auto& name = GetCursorName(cursor);
        const auto event = flutter::EncodableValue(
          flutter::EncodableMap { {
              flutter::EncodableValue(kEventType),
                flutter::EncodableValue("cursorChanged")
            },
          { flutter::EncodableValue(kEventValue), name }});
        EmitEvent(event);
      });
#endif
  }

  void CustomPlatformView::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    const auto& method_name = method_call.method_name();

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    // setBounds: [double x, double y, double width, double height, double scale_factor]
    if (method_name.compare(kMethodSetBounds) == 0) {
      const flutter::EncodableList* list =
        std::get_if<flutter::EncodableList>(method_call.arguments());
      if (!list || list->size() != 5) {
        return result->Error(kErrorInvalidArgs);
      }
      const auto x = std::get_if<double>(&(*list)[0]);
      const auto y = std::get_if<double>(&(*list)[1]);
      const auto w = std::get_if<double>(&(*list)[2]);
      const auto h = std::get_if<double>(&(*list)[3]);
      const auto scale = std::get_if<double>(&(*list)[4]);
      if (x && y && w && h && scale) {
        const double safe_scale = *scale > 0.0 ? *scale : 1.0;
        const int px = static_cast<int>(std::lround(*x * safe_scale));
        const int py = static_cast<int>(std::lround(*y * safe_scale));
        const int pw = std::max<int>(1, static_cast<int>(std::lround(*w * safe_scale)));
        const int ph = std::max<int>(1, static_cast<int>(std::lround(*h * safe_scale)));
        SetBounds(px, py, pw, ph);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetVisible) == 0) {
      if (const auto visible = std::get_if<bool>(method_call.arguments())) {
        SetVisible(*visible);
        return result->Success();
      }
      if (const auto map = std::get_if<flutter::EncodableMap>(method_call.arguments())) {
        auto it = map->find(flutter::EncodableValue("visible"));
        if (it != map->end() && std::holds_alternative<bool>(it->second)) {
          SetVisible(std::get<bool>(it->second));
          return result->Success();
        }
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetSize) == 0) {
      auto size = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (size) {
        const auto [width, height, scale_factor] = size.value();
        const double safe_scale = scale_factor > 0.0 ? scale_factor : 1.0;
        const int pw = std::max<int>(1, static_cast<int>(std::lround(width * safe_scale)));
        const int ph = std::max<int>(1, static_cast<int>(std::lround(height * safe_scale)));
        SetBounds(last_x_, last_y_, pw, ph);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetPosition) == 0) {
      auto position = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (position) {
        const auto [x, y, scale_factor] = position.value();
        const double safe_scale = scale_factor > 0.0 ? scale_factor : 1.0;
        const int px = static_cast<int>(std::lround(x * safe_scale));
        const int py = static_cast<int>(std::lround(y * safe_scale));
        SetBounds(px, py, last_w_ > 0 ? last_w_ : 1, last_h_ > 0 ? last_h_ : 1);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    // Native HWND handles mouse/pointer/scroll/FPS directly in WebView2 with zero IPC overhead.
    if (method_name.compare(kMethodSetCursorPos) == 0 ||
        method_name.compare(kMethodSetPointerUpdate) == 0 ||
        method_name.compare(kMethodSetPointerButton) == 0 ||
        method_name.compare(kMethodSetScrollDelta) == 0 ||
        method_name.compare(kMethodSetFpsLimit) == 0) {
      return result->Success();
    }
#else
    if (method_name.compare(kMethodSetCursorPos) == 0) {
      const auto point = GetPointFromArgs(method_call.arguments());
      if (point && view) {
        view->setCursorPos(point->first, point->second);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetPointerUpdate) == 0) {
      const flutter::EncodableList* list =
        std::get_if<flutter::EncodableList>(method_call.arguments());
      if (!list || list->size() != 6) {
        return result->Error(kErrorInvalidArgs);
      }

      const auto pointer = std::get_if<int32_t>(&(*list)[0]);
      const auto event = std::get_if<int32_t>(&(*list)[1]);
      const auto x = std::get_if<double>(&(*list)[2]);
      const auto y = std::get_if<double>(&(*list)[3]);
      const auto size = std::get_if<double>(&(*list)[4]);
      const auto pressure = std::get_if<double>(&(*list)[5]);

      if (pointer && event && x && y && size && pressure && view) {
        view->setPointerUpdate(*pointer,
          static_cast<flutter_inappwebview_plugin::InAppWebViewPointerEventKind>(*event),
          *x, *y, *size, *pressure);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetScrollDelta) == 0) {
      const auto delta = GetPointFromArgs(method_call.arguments());
      if (delta && view) {
        view->setScrollDelta(delta->first, delta->second);
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetPointerButton) == 0) {
      const auto& map = std::get<flutter::EncodableMap>(*method_call.arguments());

      const auto button = map.find(flutter::EncodableValue("button"));
      const auto isDown = map.find(flutter::EncodableValue("isDown"));
      if (button != map.end() && isDown != map.end()) {
        const auto buttonValue = std::get_if<int32_t>(&button->second);
        const auto isDownValue = std::get_if<bool>(&isDown->second);
        if (buttonValue && isDownValue && view) {
          view->setPointerButtonState(
            static_cast<flutter_inappwebview_plugin::InAppWebViewPointerButton>(*buttonValue), *isDownValue);
          return result->Success();
        }
      }
      return result->Error(kErrorInvalidArgs);
    }

    if (method_name.compare(kMethodSetSize) == 0) {
      auto size = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (size && view) {
        const auto [width, height, scale_factor] = size.value();
        const size_t safe_w = width >= 1.0 ? static_cast<size_t>(width) : 1;
        const size_t safe_h = height >= 1.0 ? static_cast<size_t>(height) : 1;
        const float safe_scale = scale_factor > 0.0 ? static_cast<float>(scale_factor) : 1.0f;

        view->setSurfaceSize(safe_w, safe_h, safe_scale);

        texture_bridge_->Start();
        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }
    else if (method_name.compare(kMethodSetPosition) == 0) {
      auto position = GetPointAndScaleFactorFromArgs(method_call.arguments());
      if (position && view) {
        const auto [x, y, scale_factor] = position.value();

        view->setPosition(static_cast<size_t>(x),
          static_cast<size_t>(y),
          static_cast<float>(scale_factor));

        return result->Success();
      }
      return result->Error(kErrorInvalidArgs);
    }
    else if (method_name.compare(kMethodSetFpsLimit) == 0) {
      if (const auto value = std::get_if<int32_t>(method_call.arguments())) {
        texture_bridge_->SetFpsLimit(*value == 0 ? std::nullopt
          : std::make_optional(*value));
        return result->Success();
      }
    }
#endif

    result->NotImplemented();
  }
}
