#pragma once

#include <flutter/event_channel.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>

#include <memory>

#include "../in_app_webview/in_app_webview.h"
#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
#include "graphics_context.h"
#include "texture_bridge.h"
#endif

namespace flutter_inappwebview_plugin
{
  class CustomPlatformView {
  public:
    static inline const wchar_t* CLASS_NAME = L"CustomPlatformView";

    std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> view;

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    CustomPlatformView(flutter::BinaryMessenger* messenger,
      HWND hwnd,
      std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView,
      int64_t viewId,
      bool initiallyVisible = true);
#else
    CustomPlatformView(flutter::BinaryMessenger* messenger,
      flutter::TextureRegistrar* texture_registrar,
      GraphicsContext* graphics_context,
      HWND hwnd,
      std::shared_ptr<flutter_inappwebview_plugin::InAppWebView> webView);
    TextureBridge* texture_bridge() const { return texture_bridge_.get(); }
#endif
    ~CustomPlatformView();

    int64_t texture_id() const { return texture_id_; }
    HWND hwnd() const { return hwnd_; }

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    void SetVisible(bool visible);
    void SetBounds(int x, int y, int width, int height);
#endif

    void UnregisterMethodCallHandler() const;
  private:
    HWND hwnd_;
#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    std::unique_ptr<flutter::TextureVariant> flutter_texture_;
    std::unique_ptr<TextureBridge> texture_bridge_;
    flutter::TextureRegistrar* texture_registrar_;
#else
    bool is_visible_ = true;
    bool has_bounds_ = false;
    int last_x_ = 0;
    int last_y_ = 0;
    int last_w_ = 0;
    int last_h_ = 0;
#endif
    std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> event_sink_;
    std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>>
      event_channel_;
    std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      method_channel_;

    int64_t texture_id_;

    void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
    void RegisterEventHandlers();

    template <typename T>
    void EmitEvent(const T& value)
    {
      if (event_sink_) {
        event_sink_->Success(value);
      }
    }
  };
}
