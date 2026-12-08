import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import '../config/env_config.dart';
import 'kiosk_security_service.dart';

class AssessmentDetector {
  static final AssessmentDetector _instance = AssessmentDetector._internal();
  factory AssessmentDetector() => _instance;
  AssessmentDetector._internal();

  final KioskSecurityService _kioskService = KioskSecurityService();

  /// Callback when supervisor panel is requested via in-page shortcut
  VoidCallback? onSupervisorRequested;

  /// Callback when the page DOM is ready (interactive/complete) with the current URL
  ValueChanged<String>? onDomReady;

  /// Callback when an Office document or Office URI scheme link is clicked inside the page
  ValueChanged<String>? onExternalOrOfficeUrlRequested;

  /// Latest user/exam context reported by the WebView DOM
  final Map<String, String> lastExamContext = {};

  // JavaScript snippet injected into every web page loaded
  static const String injectedScript = """
    (function() {
      // Idempotency guard: never install listeners/intervals/patches twice per document.
      if (window.__araDetectorInstalled) return;
      window.__araDetectorInstalled = true;

      // 1. Apple WKWebView compatibility guards for MediaRecorder & getDisplayMedia:
      // - Prevents macOS WKWebView from popping up a blocking native OS screen-sharing
      //   picker modal sheet during Kiosk mode when startScreenRecordingLite() runs,
      //   while keeping camera proctoring (getUserMedia) 100% active.
      // - Normalizes unsupported "video/webm;codecs=vp8" mimeType on Apple WebKit.
      try {
        var ua = navigator.userAgent || '';
        var isAppleWebKit = /Macintosh|Mac OS X|iPhone|iPad|iPod/i.test(ua) &&
                            typeof window.webkit !== 'undefined';
        if (isAppleWebKit && navigator.mediaDevices && typeof navigator.mediaDevices.getDisplayMedia === 'function') {
          navigator.mediaDevices.getDisplayMedia = function() {
            return Promise.reject(new DOMException('Screen recording is managed by ARA Desktop Kiosk.', 'NotAllowedError'));
          };
        }
        if (typeof window.MediaRecorder === 'function') {
          var OriginalMediaRecorder = window.MediaRecorder;
          var PatchedMediaRecorder = function(stream, options) {
            var safeOptions = options;
            try {
              if (options && options.mimeType && typeof OriginalMediaRecorder.isTypeSupported === 'function') {
                if (!OriginalMediaRecorder.isTypeSupported(options.mimeType)) {
                  safeOptions = Object.assign({}, options);
                  delete safeOptions.mimeType;
                }
              }
            } catch (_) {}
            return new OriginalMediaRecorder(stream, safeOptions);
          };
          PatchedMediaRecorder.prototype = OriginalMediaRecorder.prototype;
          if (typeof OriginalMediaRecorder.isTypeSupported === 'function') {
            PatchedMediaRecorder.isTypeSupported = OriginalMediaRecorder.isTypeSupported.bind(OriginalMediaRecorder);
          }
          window.MediaRecorder = PatchedMediaRecorder;
        }
      } catch (_) {}

      // Expose helper API for web portal to invoke if custom integration is used
      window.setAraAssessmentMode = function(mode) {
        if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
          window.flutter_inappwebview.callHandler('onAssessmentStateChange', mode);
        }
      };

      function resolvePortalBaseUrl() {
        try {
          var origin = window.location.origin || '';
          var path = window.location.pathname || '';
          if (path.indexOf('/new_ara') === 0) {
            return origin + '/new_ara';
          }
          if (path.indexOf('/assess') === 0) {
            return origin + '/assess';
          }
          var parts = path.split('/').filter(Boolean);
          if (parts.length > 0 && ['login', 'home', 'exam', 'user', 'violation', 'dashboard', 'result'].indexOf(parts[0].toLowerCase()) === -1) {
            return origin + '/' + parts[0];
          }
          return origin;
        } catch (_) {
          return '';
        }
      }

      function setStorageIfChanged(key, val) {
        try {
          if (!val) return;
          if (localStorage.getItem(key) !== val) {
            localStorage.setItem(key, val);
          }
        } catch (_) {}
      }

      var lastContextSignature = '';
      function syncExamContextFromDOM() {
        try {
          var userEl = document.getElementById('hid_user_id');
          var examEl = document.getElementById('hid_exam_id');
          var classEl = document.getElementById('hid_class_id');
          var respEl = document.getElementById('hid_response');

          var userID = (userEl && userEl.value) ? String(userEl.value).trim() : (localStorage.getItem('ara_last_user_id') || '');
          var examID = (examEl && examEl.value) ? String(examEl.value).trim() : (localStorage.getItem('ara_last_exam_id') || '');
          var classID = (classEl && classEl.value) ? String(classEl.value).trim() : (localStorage.getItem('ara_last_class_id') || '');
          var responseID = (respEl && respEl.value) ? String(respEl.value).trim() : (localStorage.getItem('ara_last_response_id') || '');
          var baseUrl = resolvePortalBaseUrl();

          if (userEl && userEl.value) setStorageIfChanged('ara_last_user_id', userID);
          if (examEl && examEl.value) setStorageIfChanged('ara_last_exam_id', examID);
          if (classEl && classEl.value) setStorageIfChanged('ara_last_class_id', classID);
          if (respEl && respEl.value) setStorageIfChanged('ara_last_response_id', responseID);
          if (baseUrl) setStorageIfChanged('ara_last_base_url', baseUrl);

          var ctx = {
            baseUrl: baseUrl || localStorage.getItem('ara_last_base_url') || '',
            userID: userID,
            examID: examID,
            classID: classID,
            responseID: responseID
          };
          var sig = JSON.stringify(ctx);
          if (sig !== lastContextSignature) {
            lastContextSignature = sig;
            if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              window.flutter_inappwebview.callHandler('onExamContextUpdate', ctx);
            }
          }
          return ctx;
        } catch (_) {
          return {};
        }
      }

      // Global bridge called by ARA Desktop/Mobile native KioskSecurityService when a violation occurs
      window.recordAraDesktopViolation = function(violationType, violationLabel, description, source) {
        try {
          if (typeof window.recordAraViolation === 'function') {
            window.recordAraViolation(
              violationType || 'app_exit',
              violationLabel || 'Keluar dari Aplikasi',
              description || '',
              source || 'ara_desktop',
              5000
            );
            return true;
          }
          var ctx = syncExamContextFromDOM();
          var baseUrl = ctx.baseUrl || resolvePortalBaseUrl();
          if (!baseUrl) return false;

          var formData = new URLSearchParams();
          if (ctx.userID) formData.append('userID', ctx.userID);
          if (ctx.examID) formData.append('examID', ctx.examID);
          if (ctx.classID) formData.append('classID', ctx.classID);
          if (ctx.responseID) formData.append('responseID', ctx.responseID);
          formData.append('violation_type', violationType || 'app_exit');
          formData.append('violation_label', violationLabel || 'Keluar dari Aplikasi');
          formData.append('description', description || '');
          formData.append('source', source || 'ara_desktop');
          formData.append('platform', navigator.userAgent || 'ara_desktop');

          fetch(baseUrl.replace(/\\/\$/, '') + '/Violation/record', {
            method: 'POST',
            headers: {
              'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
              'X-Requested-With': 'XMLHttpRequest'
            },
            body: formData.toString(),
            credentials: 'same-origin',
            keepalive: true
          }).catch(function() {});
          return true;
        } catch (_) {
          return false;
        }
      };

      // Prevent browser-level history back navigation (popstate guard without redundant entries)
      try {
        if (!history.state || !history.state.__araGuard) {
          history.replaceState({ __araGuard: true }, document.title, location.href);
        }
        window.addEventListener('popstate', function() {
          history.pushState({ __araGuard: true }, document.title, location.href);
        });
      } catch (_) {}

      // Listen for emergency dev keys (ignored in release) and block browser back shortcuts
      document.addEventListener('keydown', function(e) {
        if (e.key === 'Escape' || (e.ctrlKey && (e.key === 'q' || e.key === 'Q'))) {
          if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
            window.flutter_inappwebview.callHandler('onDevExitTrigger');
          }
        }
        // Block Alt+Left / Alt+Right browser back/forward shortcuts
        if (e.altKey && (e.key === 'ArrowLeft' || e.key === 'ArrowRight' || e.keyCode === 37 || e.keyCode === 39)) {
          e.preventDefault();
          e.stopPropagation();
          return false;
        }
        // Block Backspace from triggering browser back when not inside a text input
        if (e.key === 'Backspace' || e.keyCode === 8) {
          var el = document.activeElement;
          var tag = el ? el.tagName.toUpperCase() : '';
          var isEditable = (tag === 'INPUT' || tag === 'TEXTAREA' || (el && el.isContentEditable));
          if (!isEditable) {
            e.preventDefault();
            e.stopPropagation();
            return false;
          }
        }
      });

      var lastReportedMode = '';

      function reportMode(mode) {
        if (mode === lastReportedMode) return;
        lastReportedMode = mode;
        if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
          window.flutter_inappwebview.callHandler('onAssessmentStateChange', mode);
        }
      }

      // Periodic DOM observer to detect essay indicators or exam buttons
      function detectStateFromDOM() {
        syncExamContextFromDOM();
        var pathname = window.location.pathname.toLowerCase();
        var segments = pathname.split('/').filter(function(s) { return s.length > 0; });

        function hasAnySegment(list) {
          for (var i = 0; i < segments.length; i++) {
            for (var j = 0; j < list.length; j++) {
              if (segments[i] === list[j]) return true;
            }
          }
          return false;
        }

        // Explicit exit / non-exam routes (exact path segments to prevent /exam/logika or /ujian/step-1 false-normal!)
        var isExplicitNormal = pathname === '' ||
                               pathname === '/' ||
                               pathname === '/assess' ||
                               pathname === '/assess/' ||
                               pathname === '/new_ara' ||
                               pathname === '/new_ara/' ||
                               hasAnySegment([
                                 'login', 'logout', 'register', 'dashboard', 'profile',
                                 'biodata', 'verifikasi', 'verification', 'instruksi',
                                 'instruction', 'jadwal', 'schedule', 'password',
                                 'pelanggaran', 'account', 'home', 'selesai', 'finish'
                               ]);

        if (isExplicitNormal) {
          reportMode('normal');
          return;
        }

        // Active exam routes / DOM markers take precedence over generic segments (/user, /step, /log)
        var isExam = hasAnySegment([
                       'ujian', 'exam', 'soal', 'cbt', 'quiz', 'mulai', 'kerjakan',
                       'essay', 'esai', 'uraian', 'test', 'start'
                     ]) ||
                     document.querySelector('.timer') !== null ||
                     document.querySelector('.exam-timer') !== null ||
                     document.getElementById('answerText') !== null ||
                     document.querySelector('.cke_editor_answerText') !== null;

        if (isExam) {
          reportMode('exam');
        } else {
          reportMode('normal');
        }
      }

      // Neutralize window.print() so pages/scripts cannot open the native Print-to-PDF Save-As dialog
      if (!window.__araPrintPatched) {
        window.__araPrintPatched = true;
        try {
          window.print = function() {};
        } catch (_) {}
      }

      var hasReportedDomReady = false;
      function notifyDomReady() {
        try {
          var href = window.location.href || '';
          if (href && href !== 'about:blank' && (document.readyState === 'interactive' || document.readyState === 'complete')) {
            if (!hasReportedDomReady && window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              hasReportedDomReady = true;
              window.flutter_inappwebview.callHandler('onDomReady', href);
            }
          }
        } catch (_) {}
      }

      // Intercept window.alert() with an in-page DOM modal so the OK button is
      // always clickable across Windows WebView2 (offscreen texture), macOS, and mobile.
      if (!window.__araAlertPatched) {
        window.__araAlertPatched = true;
        var _nativeAlert = window.alert ? window.alert.bind(window) : null;
        window.alert = function(msg) {
          try {
            var text = (msg === undefined || msg === null) ? '' : String(msg);
            var existing = document.getElementById('ara-inpage-alert-overlay');
            if (existing && existing.parentNode) {
              existing.parentNode.removeChild(existing);
            }
            var overlay = document.createElement('div');
            overlay.id = 'ara-inpage-alert-overlay';
            overlay.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:rgba(0,0,0,0.45);display:flex;align-items:center;justify-content:center;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;';

            var box = document.createElement('div');
            box.style.cssText = 'background:#ffffff;color:#1f2937;border-radius:12px;box-shadow:0 20px 45px rgba(0,0,0,0.28);max-width:440px;width:90%;padding:22px 24px;box-sizing:border-box;';

            var header = document.createElement('div');
            header.style.cssText = 'font-size:13px;font-weight:600;color:#6b7280;margin-bottom:8px;';
            header.textContent = 'ara-assessment.com';

            var body = document.createElement('div');
            body.style.cssText = 'font-size:15px;line-height:1.5;color:#111827;margin-bottom:20px;white-space:pre-wrap;word-break:break-word;';
            body.textContent = text;

            var footer = document.createElement('div');
            footer.style.cssText = 'display:flex;justify-content:flex-end;';

            var btn = document.createElement('button');
            btn.type = 'button';
            btn.textContent = 'OK';
            btn.style.cssText = 'background:#0078d4;color:#ffffff;border:none;border-radius:6px;padding:8px 22px;font-size:14px;font-weight:600;cursor:pointer;outline:none;';

            var closeModal = function() {
              if (overlay && overlay.parentNode) {
                overlay.parentNode.removeChild(overlay);
              }
              document.removeEventListener('keydown', onKeyDown, true);
            };
            var onKeyDown = function(ev) {
              if (ev.key === 'Enter' || ev.key === 'Escape' || ev.key === ' ') {
                ev.preventDefault();
                closeModal();
              }
            };
            btn.addEventListener('click', closeModal);
            document.addEventListener('keydown', onKeyDown, true);

            footer.appendChild(btn);
            box.appendChild(header);
            box.appendChild(body);
            box.appendChild(footer);
            overlay.appendChild(box);
            (document.body || document.documentElement).appendChild(overlay);
            setTimeout(function() { try { btn.focus(); } catch (_) {} }, 20);
          } catch (_) {
            if (_nativeAlert) _nativeAlert(msg);
          }
        };
      }

      // Intercept clicks on Office document links or ms-word/ms-excel/ms-powerpoint schemes
      document.addEventListener('click', function(e) {
        try {
          var target = e.target;
          while (target && target !== document && (!target.tagName || target.tagName.toUpperCase() !== 'A')) {
            target = target.parentNode;
          }
          if (!target || !target.href) return;
          var href = String(target.href).trim();
          if (!href) return;
          var lower = href.toLowerCase();
          var isOfficeScheme = lower.indexOf('ms-word:') === 0 ||
                               lower.indexOf('ms-excel:') === 0 ||
                               lower.indexOf('ms-powerpoint:') === 0 ||
                               lower.indexOf('ms-office:') === 0;
          var cleanPath = lower.split('?')[0].split('#')[0];
          var isOfficeExt = cleanPath.endsWith('.doc') ||
                            cleanPath.endsWith('.docx') ||
                            cleanPath.endsWith('.xls') ||
                            cleanPath.endsWith('.xlsx') ||
                            cleanPath.endsWith('.ppt') ||
                            cleanPath.endsWith('.pptx');
          if (isOfficeScheme || isOfficeExt) {
            if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              e.preventDefault();
              e.stopPropagation();
              window.flutter_inappwebview.callHandler('onExternalOrOfficeUrl', href);
            }
          }
        } catch (_) {}
      }, true);

      // Event-driven detection (DOMContentLoaded, load, navigation, debounced DOM mutations)
      // plus a low-overhead 4s fallback skipped whenever the document is hidden.
      var detectDebounceTimer = null;
      function scheduleDetectFromDOM() {
        if (detectDebounceTimer) return;
        detectDebounceTimer = setTimeout(function() {
          detectDebounceTimer = null;
          notifyDomReady();
          detectStateFromDOM();
        }, 250);
      }

      document.addEventListener('DOMContentLoaded', function() {
        notifyDomReady();
        detectStateFromDOM();
        try {
          if (typeof MutationObserver === 'function' && document.body) {
            var observer = new MutationObserver(scheduleDetectFromDOM);
            observer.observe(document.body, { childList: true, subtree: false });
          }
        } catch (_) {}
      });
      window.addEventListener('load', function() {
        notifyDomReady();
        detectStateFromDOM();
      });
      window.addEventListener('hashchange', scheduleDetectFromDOM);
      window.addEventListener('popstate', scheduleDetectFromDOM);
      if (document.readyState === 'interactive' || document.readyState === 'complete') {
        setTimeout(function() {
          notifyDomReady();
          detectStateFromDOM();
        }, 50);
      }
      setInterval(function() {
        if (document.hidden) return;
        if (!hasReportedDomReady) notifyDomReady();
        detectStateFromDOM();
      }, 12000);
    })();
  """;

  /// Returns true if [url] belongs to the official ARA portal host (strict HTTPS in Release;
  /// localhost/LAN allowed in non-release debug builds).
  static bool isAllowedPortalUrl(
    String url, {
    bool? releaseHardenedOverride,
  }) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    final hardened = releaseHardenedOverride ?? EnvConfig.isReleaseHardened;
    if (hardened) {
      if (scheme != 'https') return false;
    } else if (scheme != 'http' && scheme != 'https') {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host == 'ara-assessment.com' || host.endsWith('.ara-assessment.com')) {
      return true;
    }
    if (!hardened &&
        (host == 'localhost' ||
            host == '127.0.0.1' ||
            host.startsWith('192.168.') ||
            host.startsWith('10.'))) {
      return true;
    }
    return false;
  }

  /// Returns true when [url] maps to an active exam route.
  static const Set<String> _explicitNormalSegments = {
    'login',
    'logout',
    'register',
    'dashboard',
    'profile',
    'biodata',
    'verifikasi',
    'verification',
    'instruksi',
    'instruction',
    'jadwal',
    'schedule',
    'password',
    'pelanggaran',
    'account',
    'home',
    'selesai',
    'finish',
  };

  static const Set<String> _examRouteSegments = {
    'ujian',
    'exam',
    'soal',
    'essay',
    'esai',
    'uraian',
    'test',
    'cbt',
    'quiz',
    'mulai',
    'kerjakan',
    'start',
  };

  static bool _isExplicitNormalPath(Uri uri) {
    final path = uri.path.toLowerCase();
    if (path == '' ||
        path == '/' ||
        path == '/new_ara' ||
        path == '/new_ara/' ||
        path == '/assess' ||
        path == '/assess/') {
      return true;
    }
    final segments = uri.pathSegments.map((s) => s.toLowerCase()).where((s) => s.isNotEmpty);
    return segments.any(_explicitNormalSegments.contains);
  }

  static bool isExamRouteUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    if (_isExplicitNormalPath(uri)) {
      return false;
    }
    final segments = uri.pathSegments.map((s) => s.toLowerCase()).where((s) => s.isNotEmpty);
    return segments.any(_examRouteSegments.contains);
  }

  void registerJsHandlers(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'onAssessmentStateChange',
      callback: (args) async {
        if (args.isNotEmpty) {
          final modeStr = args[0].toString().toLowerCase();
          // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
          // In release builds, verify the live WebView URL before allowing JS to downgrade
          // Exam -> Normal mode so untrusted scripts cannot call setAraAssessmentMode('normal').
          if (EnvConfig.isReleaseHardened &&
              _kioskService.currentMode != AssessmentMode.normal &&
              (modeStr == 'normal' || modeStr == 'idle')) {
            try {
              final currentUri = await controller.getUrl();
              final currentUrlStr = currentUri?.toString() ?? '';
              if (!isAllowedPortalUrl(currentUrlStr) || isExamRouteUrl(currentUrlStr)) {
                debugPrint('[AssessmentDetector] Rejected JS downgrade to $modeStr on URL: $currentUrlStr');
                return;
              }
              // Also refuse downgrade if active exam DOM markers are still present on the page
              final hasExamDom = await controller.evaluateJavascript(
                source:
                    'Boolean(document.querySelector(".timer, .exam-timer, #answerText, .cke_editor_answerText"))',
              );
              if (hasExamDom == true || hasExamDom?.toString().toLowerCase() == 'true') {
                debugPrint('[AssessmentDetector] Rejected JS downgrade while exam DOM markers remain active.');
                return;
              }
            } catch (e) {
              debugPrint('[AssessmentDetector] Unable to verify URL/DOM for JS downgrade ($e); keeping exam lock.');
              return;
            }
          }
          debugPrint('[AssessmentDetector] JS reported mode: $modeStr');
          handleModeChange(modeStr);
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onExamContextUpdate',
      callback: (args) {
        if (args.isNotEmpty && args[0] is Map) {
          final map = Map<String, dynamic>.from(args[0] as Map);
          map.forEach((key, value) {
            if (value != null && value.toString().isNotEmpty) {
              lastExamContext[key] = value.toString();
            }
          });
          debugPrint('[AssessmentDetector] Updated exam context: $lastExamContext');
        }
      },
    );

    if (!EnvConfig.isReleaseHardened) {
      controller.addJavaScriptHandler(
        handlerName: 'onDevExitTrigger',
        callback: (args) {
          if (_kioskService.isDevMode) {
            debugPrint('[AssessmentDetector] Dev exit triggered via WebView JS shortcut');
            _kioskService.exitApp();
          }
        },
      );

      controller.addJavaScriptHandler(
        handlerName: 'onSupervisorPanelTrigger',
        callback: (args) {
          debugPrint('[AssessmentDetector] Supervisor panel triggered via WebView JS shortcut');
          onSupervisorRequested?.call();
        },
      );
    }

    controller.addJavaScriptHandler(
      handlerName: 'onDomReady',
      callback: (args) {
        final url = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        debugPrint('[AssessmentDetector] JS reported DOM ready for URL: $url');
        onDomReady?.call(url);
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onExternalOrOfficeUrl',
      callback: (args) {
        final url = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        if (url.isNotEmpty) {
          debugPrint('[AssessmentDetector] JS intercepted Office/external URL: $url');
          onExternalOrOfficeUrlRequested?.call(url);
        }
      },
    );
  }

  String? _lastEvaluatedUrl;
  AssessmentMode? _lastEvaluatedMode;

  void evaluateUrl(String url) {
    if (_kioskService.isManualOverride) {
      debugPrint('[AssessmentDetector] Manual Mode Lock is ACTIVE. Ignoring evaluateUrl($url).');
      return;
    }

    final normalizedUrl = url.trim();
    if (_lastEvaluatedUrl == normalizedUrl && _lastEvaluatedMode == _kioskService.currentMode) {
      return;
    }

    final uri = Uri.tryParse(normalizedUrl);
    if (uri == null) return;

    final path = uri.path.toLowerCase();
    debugPrint('[AssessmentDetector] Evaluated URL path: $path (full: $normalizedUrl)');

    // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
    // NEVER allow an untrusted / non-portal URL to unlock an active exam back to Normal mode.
    if (_kioskService.currentMode != AssessmentMode.normal && !isAllowedPortalUrl(normalizedUrl)) {
      debugPrint('[AssessmentDetector] Ignored non-portal URL during active exam: $normalizedUrl');
      return;
    }

    // 1. Explicit exit / non-exam routes (exact path segments)
    if (_isExplicitNormalPath(uri)) {
      _kioskService.setMode(AssessmentMode.normal);
      _lastEvaluatedUrl = normalizedUrl;
      _lastEvaluatedMode = _kioskService.currentMode;
      return;
    }

    // 2. Unified Exam routes (exact path segments so /exam/logika or /ujian/step-1 stay locked)
    if (isExamRouteUrl(normalizedUrl)) {
      _kioskService.setMode(AssessmentMode.exam);
      _lastEvaluatedUrl = normalizedUrl;
      _lastEvaluatedMode = _kioskService.currentMode;
      return;
    }

    // 3. Safe fallback: Non-exam portal routes restore normal mode if currently in exam
    if (_kioskService.currentMode != AssessmentMode.normal) {
      _kioskService.setMode(AssessmentMode.normal);
    }
    _lastEvaluatedUrl = normalizedUrl;
    _lastEvaluatedMode = _kioskService.currentMode;
  }

  void handleModeChange(String mode) {
    if (_kioskService.isManualOverride) {
      debugPrint('[AssessmentDetector] Manual Mode Lock is ACTIVE. Ignoring handleModeChange($mode).');
      return;
    }

    switch (mode) {
      case 'strict':
      case 'exam':
      case 'essay':
        _kioskService.setMode(AssessmentMode.exam);
        break;
      case 'normal':
      case 'idle':
      default:
        _kioskService.setMode(AssessmentMode.normal);
        break;
    }
  }
}
