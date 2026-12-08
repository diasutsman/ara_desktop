#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
#include <DispatcherQueue.h>
#include <windows.graphics.capture.h>
#endif
#include <algorithm>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>

#include "../in_app_webview/in_app_webview_settings.h"
#include "../types/url_request.h"
#include "../types/user_script.h"
#include "../utils/flutter.h"
#include "../utils/log.h"
#include "../utils/string.h"
#include "../utils/vector.h"
#include "../webview_environment/webview_environment_manager.h"
#include "in_app_webview_manager.h"

namespace flutter_inappwebview_plugin
{
  InAppWebViewManager::InAppWebViewManager(const FlutterInappwebviewWindowsPlugin* plugin)
    : plugin(plugin),
    ChannelDelegate(plugin->registrar->messenger(), InAppWebViewManager::METHOD_CHANNEL_NAME)
  {
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    // Direct Native Child HWND hosting does not require Windows.Graphics.Capture or D3D11
    // staging capture, so it works on all Windows 10/11 desktops, hybrid Optimus laptops,
    // GPU-less VMs, Windows Server, and Remote Desktop sessions.
    valid_ = true;
    containerBgBrush_ = ::CreateSolidBrush(RGB(43, 43, 43));

    windowClass_.lpszClassName = CustomPlatformView::CLASS_NAME;
    windowClass_.lpfnWndProc = &DefWindowProc;
    windowClass_.hInstance = ::GetModuleHandle(nullptr);
    windowClass_.style = CS_HREDRAW | CS_VREDRAW;
    windowClass_.hbrBackground = containerBgBrush_;
    RegisterClass(&windowClass_);

    if (plugin && plugin->registrar) {
      topLevelWindowProcDelegateId_ = plugin->registrar->RegisterTopLevelWindowProcDelegate(
        [this](HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) -> std::optional<LRESULT>
        {
          // Only notify WebView2 when the host window actually moved (ignore Z-order/activation changes).
          if (message == WM_WINDOWPOSCHANGED && lparam != 0) {
            const auto* wp = reinterpret_cast<const WINDOWPOS*>(lparam);
            if ((wp->flags & SWP_NOMOVE) == 0) {
              for (const auto& entry : webViews) {
                if (entry.second && entry.second->view) {
                  entry.second->view->notifyParentWindowPositionChanged();
                }
              }
              for (const auto& entry : keepAliveWebViews) {
                if (entry.second && entry.second->view) {
                  entry.second->view->notifyParentWindowPositionChanged();
                }
              }
            }
          }
          return std::nullopt;
        });
    }
#else
    if (!rohelper_) {
      rohelper_ = std::make_unique<rx::RoHelper>(RO_INIT_SINGLETHREADED);

      if (rohelper_->WinRtAvailable()) {
        DispatcherQueueOptions options{ sizeof(DispatcherQueueOptions),
                                       DQTYPE_THREAD_CURRENT, DQTAT_COM_STA };

        if (FAILED(rohelper_->CreateDispatcherQueueController(
          options, dispatcher_queue_controller_.put()))) {
          std::cerr << "Creating DispatcherQueueController failed." << std::endl;
          return;
        }

        if (!isGraphicsCaptureSessionSupported()) {
          std::cerr << "Windows::Graphics::Capture::GraphicsCaptureSession is not "
            "supported."
            << std::endl;
          return;
        }

        graphics_context_ = std::make_unique<GraphicsContext>(rohelper_.get());
        compositor_ = graphics_context_->CreateCompositor();
        valid_ = graphics_context_->IsValid();
      }
    }

    windowClass_.lpszClassName = CustomPlatformView::CLASS_NAME;
    windowClass_.lpfnWndProc = &DefWindowProc;

    RegisterClass(&windowClass_);
#endif
  }

  void InAppWebViewManager::HandleMethodCall(const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto* arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
    auto& methodName = method_call.method_name();

    if (string_equals(methodName, "createInAppWebView")) {
      if (isSupported()) {
        createInAppWebView(arguments, std::move(result));
      }
      else {
        result->Error("0", "Creating an InAppWebView instance is not supported! Graphics Context is not valid!");
      }
    }
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    else if (string_equals(methodName, "setViewVisible") && arguments != nullptr) {
      auto id = get_fl_map_value<int64_t>(*arguments, "id");
      auto visible = get_fl_map_value<bool>(*arguments, "visible", true);
      if (map_contains(webViews, static_cast<uint64_t>(id))) {
        auto* platformView = webViews.at(static_cast<uint64_t>(id)).get();
        if (platformView) {
          platformView->SetVisible(visible);
        }
      }
      result->Success();
    }
    else if (string_equals(methodName, "setAllViewsVisible") && arguments != nullptr) {
      auto visible = get_fl_map_value<bool>(*arguments, "visible", true);
      auto exceptId = get_optional_fl_map_value<int64_t>(*arguments, "exceptId");
      for (const auto& entry : webViews) {
        if (exceptId.has_value() && static_cast<int64_t>(entry.first) == exceptId.value()) {
          continue;
        }
        if (entry.second) {
          entry.second->SetVisible(visible);
        }
      }
      result->Success();
    }
#endif
    else if (string_equals(methodName, "disposeWindow") && arguments != nullptr) {
      auto windowId = get_fl_map_value<int64_t>(*arguments, "windowId");
      if (map_contains(windowWebViews, windowId)) {
        auto* pendingArgs = windowWebViews.at(windowId).get();
        if (pendingArgs) {
          if (pendingArgs->args) pendingArgs->args->put_Handled(TRUE);
          if (pendingArgs->deferral) pendingArgs->deferral->Complete();
        }
        windowWebViews.erase(windowId);
      }
      result->Success();
    }
    else if (string_equals(methodName, "dispose")) {
      auto id = get_fl_map_value<int64_t>(*arguments, "id");
      if (map_contains(webViews, (uint64_t)id)) {
        auto platformView = webViews.at(id).get();
        if (platformView) {
          platformView->UnregisterMethodCallHandler();
        }
        webViews.erase(id);
      }
      result->Success();
    }
    else if (string_equals(methodName, "disposeKeepAlive")) {
      auto keepAliveId = get_fl_map_value<std::string>(*arguments, "keepAliveId");
      disposeKeepAlive(keepAliveId);
      result->Success();
    }
    else {
      result->NotImplemented();
    }
  }

  void InAppWebViewManager::createInAppWebView(const flutter::EncodableMap* arguments, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    auto result_ = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(std::move(result));

    if (!plugin) {
      result_->Error("0", "Cannot create the InAppWebView instance!");
      return;
    }

    auto settingsMap = get_fl_map_value<flutter::EncodableMap>(*arguments, "initialSettings");
    auto urlRequestMap = get_optional_fl_map_value<flutter::EncodableMap>(*arguments, "initialUrlRequest");
    auto initialFile = get_optional_fl_map_value<std::string>(*arguments, "initialFile");
    auto initialDataMap = get_optional_fl_map_value<flutter::EncodableMap>(*arguments, "initialData");
    auto initialUserScriptList = get_optional_fl_map_value<flutter::EncodableList>(*arguments, "initialUserScripts");
    auto webViewEnvironmentId = get_optional_fl_map_value<std::string>(*arguments, "webViewEnvironmentId");
    auto keepAliveId = get_optional_fl_map_value<std::string>(*arguments, "keepAliveId");
    auto windowId = get_optional_fl_map_value<int64_t>(*arguments, "windowId");
    // Default main WebView to hidden on native HWND until Flutter hides the loading overlay;
    // popup WebViews (windowId present) appear immediately inside their dialog.
    auto initiallyVisible = get_fl_map_value<bool>(*arguments, "initiallyVisible", windowId.has_value());

    HWND flutterViewHwnd = plugin->registrar->GetView()->GetNativeWindow();
    RECT bounds = { 0, 0, 1, 1 };
    GetClientRect(flutterViewHwnd, &bounds);

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    // Ensure FLUTTERVIEW clips child HWNDs so Flutter's ANGLE canvas never overpaints WebView2.
    LONG_PTR parentStyle = ::GetWindowLongPtr(flutterViewHwnd, GWL_STYLE);
    if ((parentStyle & WS_CLIPCHILDREN) == 0) {
      ::SetWindowLongPtr(flutterViewHwnd, GWL_STYLE, parentStyle | WS_CLIPCHILDREN);
    }

    // Create child container initially hidden (no WS_VISIBLE) until Dart reports exact bounds
    // so the container never flashes at (0,0) over the 30px desktop top bar during startup.
    auto hwnd = ::CreateWindowExW(
      0,
      windowClass_.lpszClassName,
      L"",
      WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
      0,
      0,
      std::max<LONG>(1, bounds.right - bounds.left),
      std::max<LONG>(1, bounds.bottom - bounds.top),
      flutterViewHwnd,
      nullptr,
      windowClass_.hInstance,
      nullptr);
#else
    auto hwnd = CreateWindowEx(0, windowClass_.lpszClassName, L"", 0, 0,
      0, bounds.right - bounds.left, bounds.bottom - bounds.top,
      flutterViewHwnd,
      nullptr,
      windowClass_.hInstance, nullptr);
#endif

    if (keepAliveId.has_value() && map_contains(keepAliveWebViews, keepAliveId.value())) {
      auto webView = std::move(keepAliveWebViews.at(keepAliveId.value())->view);
      keepAliveWebViews.erase(keepAliveId.value());
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
      if (webView && webView->webViewController) {
        webView->webViewController->put_ParentWindow(hwnd);
      }
      auto viewId = nextViewId_++;
      auto customPlatformView = std::make_unique<CustomPlatformView>(
        plugin->registrar->messenger(),
        hwnd,
        std::move(webView),
        viewId,
        initiallyVisible);
#else
      auto customPlatformView = std::make_unique<CustomPlatformView>(plugin->registrar->messenger(),
        plugin->registrar->texture_registrar(),
        graphics_context(),
        hwnd,
        std::move(webView));
#endif
      auto textureId = customPlatformView->texture_id();
      keepAliveWebViews.insert({ keepAliveId.value(), std::move(customPlatformView) });
      result_->Success(textureId);
      return;
    }

    auto webViewEnvironment = webViewEnvironmentId.has_value() && map_contains(plugin->webViewEnvironmentManager->webViewEnvironments, webViewEnvironmentId.value())
      ? plugin->webViewEnvironmentManager->webViewEnvironments.at(webViewEnvironmentId.value()).get() : nullptr;

    auto initialSettings = std::make_shared<InAppWebViewSettings>(settingsMap);

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    constexpr bool kWillBeSurface = false;
#else
    constexpr bool kWillBeSurface = true;
#endif

    InAppWebView::createInAppWebViewEnv(hwnd, kWillBeSurface, webViewEnvironment, initialSettings,
      [=](wil::com_ptr<ICoreWebView2Environment> webViewEnv,
        wil::com_ptr<ICoreWebView2Controller> webViewController,
        wil::com_ptr<ICoreWebView2CompositionController> webViewCompositionController)
      {
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
        const bool isCreated = (plugin && webViewEnv && webViewController);
#else
        const bool isCreated = (plugin && webViewEnv && webViewController && webViewCompositionController);
#endif
        if (isCreated) {
          std::optional<std::vector<std::shared_ptr<UserScript>>> initialUserScripts = initialUserScriptList.has_value() ?
            functional_map(initialUserScriptList.value(), [](const flutter::EncodableValue& map) { return std::make_shared<UserScript>(std::get<flutter::EncodableMap>(map)); }) :
            std::optional<std::vector<std::shared_ptr<UserScript>>>{};

          InAppWebViewCreationParams params = {
            "",
            std::move(initialSettings),
            initialUserScripts
          };

          auto inAppWebView = std::make_unique<InAppWebView>(plugin, params, hwnd, std::move(webViewEnv), std::move(webViewController), std::move(webViewCompositionController));

          if (windowId.has_value() && map_contains(windowWebViews, windowId.value())) {
            auto windowWebViewArgs = windowWebViews.at(windowId.value()).get();
            windowWebViewArgs->args->put_NewWindow(inAppWebView->webView.get());
            windowWebViewArgs->args->put_Handled(TRUE);
            windowWebViewArgs->deferral->Complete();
            windowWebViews.erase(windowId.value());
          }
          else {
            std::optional<std::shared_ptr<URLRequest>> urlRequest = urlRequestMap.has_value() ? std::make_shared<URLRequest>(urlRequestMap.value()) : std::optional<std::shared_ptr<URLRequest>>{};
            if (urlRequest.has_value()) {
              inAppWebView->loadUrl(urlRequest.value());
            }
            else if (initialFile.has_value()) {
              inAppWebView->loadFile(initialFile.value());
            }
            else if (initialDataMap.has_value()) {
              inAppWebView->loadData(get_fl_map_value<std::string>(initialDataMap.value(), "data"));
            }
          }

#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
          auto viewId = nextViewId_++;
          auto customPlatformView = std::make_unique<CustomPlatformView>(
            plugin->registrar->messenger(),
            hwnd,
            std::move(inAppWebView),
            viewId,
            initiallyVisible);
#else
          auto customPlatformView = std::make_unique<CustomPlatformView>(plugin->registrar->messenger(),
            plugin->registrar->texture_registrar(),
            graphics_context(),
            hwnd,
            std::move(inAppWebView));
#endif

          auto textureId = customPlatformView->texture_id();

          if (keepAliveId.has_value()) {
            customPlatformView->view->initChannel(keepAliveId.value(), std::nullopt);
            keepAliveWebViews.insert({ keepAliveId.value(), std::move(customPlatformView) });
          }
          else {
            customPlatformView->view->initChannel(textureId, std::nullopt);
            webViews.insert({ textureId, std::move(customPlatformView) });
          }
          result_->Success(textureId);
        }
        else {
          if (hwnd && ::IsWindow(hwnd)) {
            ::DestroyWindow(hwnd);
          }
          result_->Error("0", "Cannot create the InAppWebView instance!");
        }
      }
    );
  }

  void InAppWebViewManager::disposeKeepAlive(const std::string& keepAliveId)
  {
    if (map_contains(keepAliveWebViews, keepAliveId)) {
      auto platformView = keepAliveWebViews.at(keepAliveId).get();
      if (platformView) {
        platformView->UnregisterMethodCallHandler();
      }
      keepAliveWebViews.erase(keepAliveId);
    }
  }

#ifndef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
  bool InAppWebViewManager::isGraphicsCaptureSessionSupported()
  {
    HSTRING className;
    HSTRING_HEADER classNameHeader;

    if (FAILED(rohelper_->GetStringReference(
      RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureSession,
      &className, &classNameHeader))) {
      return false;
    }

    ABI::Windows::Graphics::Capture::IGraphicsCaptureSessionStatics*
      capture_session_statics;
    if (FAILED(rohelper_->GetActivationFactory(
      className,
      __uuidof(
        ABI::Windows::Graphics::Capture::IGraphicsCaptureSessionStatics),
      (void**)&capture_session_statics))) {
      return false;
    }

    boolean is_supported = false;
    if (FAILED(capture_session_statics->IsSupported(&is_supported))) {
      return false;
    }

    return !!is_supported;
  }
#endif

  InAppWebViewManager::~InAppWebViewManager()
  {
    debugLog("dealloc InAppWebViewManager");
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    if (plugin && plugin->registrar && topLevelWindowProcDelegateId_ >= 0) {
      plugin->registrar->UnregisterTopLevelWindowProcDelegate(topLevelWindowProcDelegateId_);
      topLevelWindowProcDelegateId_ = -1;
    }
#endif
    webViews.clear();
    keepAliveWebViews.clear();
    for (auto& entry : windowWebViews) {
      if (entry.second) {
        if (entry.second->args) entry.second->args->put_Handled(TRUE);
        if (entry.second->deferral) entry.second->deferral->Complete();
      }
    }
    windowWebViews.clear();
    UnregisterClass(windowClass_.lpszClassName, windowClass_.hInstance);
#ifdef FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND
    if (containerBgBrush_) {
      ::DeleteObject(containerBgBrush_);
      containerBgBrush_ = nullptr;
    }
#endif
    plugin = nullptr;
  }
}
