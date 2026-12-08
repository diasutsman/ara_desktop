import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '_static_channel.dart';

const MethodChannel _pluginChannel = IN_APP_WEBVIEW_STATIC_CHANNEL;

class CustomFlutterViewControllerValue {
  const CustomFlutterViewControllerValue({
    required this.isInitialized,
  });

  final bool isInitialized;

  CustomFlutterViewControllerValue copyWith({
    bool? isInitialized,
  }) {
    return CustomFlutterViewControllerValue(
      isInitialized: isInitialized ?? this.isInitialized,
    );
  }

  CustomFlutterViewControllerValue.uninitialized()
      : this(
          isInitialized: false,
        );
}

/// Controls a native Windows child-HWND WebView2 platform view.
class CustomPlatformViewController
    extends ValueNotifier<CustomFlutterViewControllerValue> {
  final Completer<void> _creatingCompleter = Completer<void>();
  int _viewId = 0;
  bool _isDisposed = false;

  Future<void> get ready => _creatingCompleter.future;

  late MethodChannel _methodChannel;

  CustomPlatformViewController()
      : super(CustomFlutterViewControllerValue.uninitialized());

  /// Toggles native child-HWND visibility for a specific WebView2 view ID without
  /// suspending WebView2 JS/WebRTC execution (`SW_HIDE` / `SW_SHOWNA`).
  static Future<void> setViewVisible(int viewId, bool visible) async {
    try {
      await _pluginChannel.invokeMethod('setViewVisible', {
        'id': viewId,
        'visible': visible,
      });
    } catch (e) {
      debugPrint('[CustomPlatformViewController] setViewVisible($viewId, $visible) error: $e');
    }
  }

  /// Toggles visibility of all active native Windows WebView2 child HWNDs.
  static Future<void> setAllViewsVisible(bool visible, {int? exceptId}) async {
    try {
      await _pluginChannel.invokeMethod('setAllViewsVisible', {
        'visible': visible,
        if (exceptId != null) 'exceptId': exceptId,
      });
    } catch (e) {
      debugPrint('[CustomPlatformViewController] setAllViewsVisible($visible) error: $e');
    }
  }

  /// Initializes the underlying native child-HWND WebView2 view.
  Future<void> initialize({
    Function(int id)? onPlatformViewCreated,
    dynamic arguments,
  }) async {
    if (_isDisposed) {
      if (!_creatingCompleter.isCompleted) {
        _creatingCompleter.complete();
      }
      return;
    }
    try {
      final createdId = await _pluginChannel.invokeMethod<int>(
        'createInAppWebView',
        arguments,
      );
      if (createdId == null || _isDisposed) {
        if (!_creatingCompleter.isCompleted) {
          _creatingCompleter.complete();
        }
        return;
      }
      _viewId = createdId;

      _methodChannel =
          MethodChannel('com.pichillilorenzo/custom_platform_view_$_viewId');

      _methodChannel.setMethodCallHandler((call) {
        throw MissingPluginException('Unknown method ${call.method}');
      });

      value = value.copyWith(isInitialized: true);

      if (!_creatingCompleter.isCompleted) {
        _creatingCompleter.complete();
      }

      onPlatformViewCreated?.call(_viewId);
    } catch (e, st) {
      debugPrint('[CustomPlatformViewController] initialize error: $e\n$st');
      if (!_creatingCompleter.isCompleted) {
        _creatingCompleter.complete();
      }
    }
  }

  @override
  Future<void> dispose() async {
    final wasInitialized = value.isInitialized;
    await _creatingCompleter.future;
    if (!_isDisposed) {
      _isDisposed = true;
      if (wasInitialized || value.isInitialized) {
        await _pluginChannel.invokeMethod('dispose', {'id': _viewId});
      }
    }
    super.dispose();
  }

  Future<void> setFpsLimit([int? maxFps = 0]) async {
    if (_isDisposed || !value.isInitialized) return;
    return _methodChannel.invokeMethod('setFpsLimit', maxFps);
  }

  Future<void> setVisible(bool visible) async {
    if (_isDisposed || !value.isInitialized) return;
    return _methodChannel.invokeMethod('setVisible', visible);
  }

  Future<void> _setBounds(
    Offset position,
    Size size,
    double scaleFactor,
  ) async {
    if (_isDisposed || !value.isInitialized) return;
    return _methodChannel.invokeMethod('setBounds', [
      position.dx,
      position.dy,
      size.width,
      size.height,
      scaleFactor,
    ]);
  }
}

class CustomPlatformView extends StatefulWidget {
  final double? scaleFactor;
  final FilterQuality filterQuality;
  final dynamic creationParams;
  final Function(int id)? onPlatformViewCreated;

  const CustomPlatformView({
    super.key,
    this.creationParams,
    this.onPlatformViewCreated,
    this.scaleFactor,
    this.filterQuality = FilterQuality.none,
  });

  @override
  State<CustomPlatformView> createState() => _CustomPlatformViewState();
}

class _CustomPlatformViewState extends State<CustomPlatformView>
    with WidgetsBindingObserver {
  final GlobalKey _key = GlobalKey();
  final _controller = CustomPlatformViewController();

  Offset? _lastReportedPosition;
  Size? _lastReportedSize;
  double? _lastReportedScale;
  bool _boundsSyncScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _controller.initialize(
      onPlatformViewCreated: (id) {
        widget.onPlatformViewCreated?.call(id);
        if (mounted) {
          setState(() {});
          _scheduleBoundsSync();
          Future<void>.delayed(const Duration(milliseconds: 120), () {
            if (mounted) _reportBounds();
          });
          Future<void>.delayed(const Duration(milliseconds: 350), () {
            if (mounted) _reportBounds();
          });
        }
      },
      arguments: widget.creationParams,
    );

    _scheduleBoundsSync();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _scheduleBoundsSync();
  }

  void _scheduleBoundsSync() {
    if (_boundsSyncScheduled) return;
    _boundsSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _boundsSyncScheduled = false;
      if (mounted) {
        _reportBounds();
      }
    });
  }

  Future<void> _reportBounds() async {
    await _controller.ready;
    if (!mounted || !_controller.value.isInitialized) return;
    final box = _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.width <= 0 || box.size.height <= 0) {
      return;
    }
    final position = box.localToGlobal(Offset.zero);
    final size = box.size;
    final view = View.maybeOf(context);
    final scale = widget.scaleFactor ?? view?.devicePixelRatio ?? window.devicePixelRatio;

    if (_lastReportedPosition == position &&
        _lastReportedSize == size &&
        _lastReportedScale == scale) {
      return;
    }
    _lastReportedPosition = position;
    _lastReportedSize = size;
    _lastReportedScale = scale;
    unawaited(_controller._setBounds(position, size, scale));
  }

  @override
  Widget build(BuildContext context) {
    _scheduleBoundsSync();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _scheduleBoundsSync();
        return true;
      },
      child: SizeChangedLayoutNotifier(
        child: LayoutBuilder(
          builder: (context, constraints) {
            _scheduleBoundsSync();
            return SizedBox.expand(
              key: _key,
              child: const ColoredBox(color: Color(0xFF2B2B2B)),
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }
}
