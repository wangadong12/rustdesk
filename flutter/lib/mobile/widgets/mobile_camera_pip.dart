import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart'
    if (dart.library.html) 'package:flutter_hbb/web/bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/image.dart' as img;
import 'package:uuid/uuid.dart';

class _CameraDisplayInfo {
  final int width;
  final int height;
  final String name;
  const _CameraDisplayInfo({
    required this.width,
    required this.height,
    this.name = '',
  });
}

/// Self-contained floating picture-in-picture remote camera viewer for mobile.
/// Runs an independent `isViewCamera: true` session reusing the active desktop
/// session's `connToken`, so it never disturbs `gFFI` or triggers main-canvas
/// rebuilds. Defaults to a compact window near the top and supports smooth
/// drag-to-move, corner-handle resize, and two-finger pinch resize.
class MobileCameraPip extends StatefulWidget {
  final String peerId;
  final SessionID parentSessionId;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;
  final bool isPortrait;
  final double topSafeInset;
  final VoidCallback onClose;

  const MobileCameraPip({
    super.key,
    required this.peerId,
    required this.parentSessionId,
    this.password,
    this.isSharedPassword,
    this.forceRelay,
    required this.isPortrait,
    required this.topSafeInset,
    required this.onClose,
  });

  @override
  State<MobileCameraPip> createState() => _MobileCameraPipState();
}

class _MobileCameraPipState extends State<MobileCameraPip> {
  static const double _kHeaderHeight = 28.0;
  static const double _kMinWidth = 136.0;
  static const double _kMinHeight = 108.0;

  SessionID? _sessionId;
  StreamSubscription<EventToUI>? _streamSub;
  bool _closed = false;
  bool _decodingFrame = false;
  bool _triedManualPassword = false;

  ui.Image? _frameImage;
  List<_CameraDisplayInfo> _displays = [];
  int _currentDisplay = 0;
  String? _statusText = '正在连接摄像头...';
  String? _errorText;

  // Floating window geometry (initialized lazily from viewport size).
  bool _geomInitialized = false;
  double _left = 12.0;
  double _top = 12.0;
  double _width = 220.0;
  double _height = 158.0;

  // Gesture scratch values for smooth pinch-scale + drag.
  double _scaleStartWidth = 220.0;
  double _scaleStartHeight = 158.0;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    _closed = true;
    _closeSession();
    _frameImage?.dispose();
    _frameImage = null;
    super.dispose();
  }

  void _closeSession() {
    final sub = _streamSub;
    _streamSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final sid = _sessionId;
    _sessionId = null;
    if (sid != null) {
      unawaited(bind.sessionClose(sessionId: sid));
    }
  }

  void _connect() {
    _closeSession();
    if (_closed) return;

    final sid = Uuid().v4obj();
    _sessionId = sid;
    _triedManualPassword = false;
    _displays = [];
    _currentDisplay = 0;
    if (mounted) {
      setState(() {
        _errorText = null;
        _statusText = '正在连接摄像头...';
      });
    }

    final connToken =
        bind.sessionGetConnToken(sessionId: widget.parentSessionId);
    final loginMethod = bind.sessionGetCommonSync(
            sessionId: widget.parentSessionId,
            key: 'login_method',
            param: '') ??
        '';

    final addErr = bind.sessionAddSync(
      sessionId: sid,
      id: widget.peerId,
      isFileTransfer: false,
      isViewCamera: true,
      isPortForward: false,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: widget.forceRelay ?? false,
      password: widget.password ?? '',
      isSharedPassword: widget.isSharedPassword ?? false,
      connToken: connToken,
      loginMethod: loginMethod,
    );
    if (addErr.isNotEmpty) {
      if (mounted) {
        setState(() {
          _errorText = '摄像头会话创建失败';
          _statusText = null;
        });
      }
      return;
    }

    final stream = bind.sessionStart(sessionId: sid, id: widget.peerId);
    _streamSub = stream.listen(
      (message) {
        if (_closed || sid != _sessionId) return;
        if (message is EventToUI_Event) {
          _handleEvent(sid, message.field0);
        } else if (message is EventToUI_Rgba) {
          _handleRgba(sid, message.field0);
        }
      },
      onError: (Object err) {
        if (_closed || sid != _sessionId || !mounted) return;
        setState(() {
          _errorText = '摄像头流异常';
          _statusText = null;
        });
      },
    );
  }

  void _handleEvent(SessionID sid, String raw) {
    if (raw == 'close') return;
    Map<String, dynamic> evt;
    try {
      final decoded = json.decode(raw);
      if (decoded is! Map<String, dynamic>) return;
      evt = decoded;
    } catch (_) {
      return;
    }
    final name = evt['name'];
    if (name == 'peer_info' || name == 'sync_peer_info') {
      final parsed = <_CameraDisplayInfo>[];
      try {
        final rawDisplays = evt['displays'];
        final list = rawDisplays is String
            ? (json.decode(rawDisplays) as List<dynamic>)
            : (rawDisplays is List ? rawDisplays : const []);
        for (final item in list) {
          if (item is Map) {
            final w = int.tryParse('${item['width']}') ?? 0;
            final h = int.tryParse('${item['height']}') ?? 0;
            final dName = item['name']?.toString() ?? '';
            parsed.add(_CameraDisplayInfo(width: w, height: h, name: dName));
          }
        }
      } catch (_) {}
      final cur = int.tryParse('${evt['current_display'] ?? 0}') ?? 0;
      if (mounted && !_closed && sid == _sessionId) {
        setState(() {
          if (parsed.isNotEmpty) {
            _displays = parsed;
            _currentDisplay = cur.clamp(0, parsed.length - 1);
            if (_frameImage == null) {
              _statusText = '等待摄像头画面...';
            }
          } else if (name == 'peer_info') {
            _errorText = '电脑端未检测到可用摄像头';
            _statusText = null;
          }
        });
      }
    } else if (name == 'msgbox') {
      final type = evt['type']?.toString() ?? '';
      final title = evt['title']?.toString() ?? '';
      final text = evt['text']?.toString() ?? '';
      if (text == kMsgboxTextWaitingForImage) {
        if (mounted && _frameImage == null) {
          setState(() {
            _statusText = '等待摄像头画面...';
            _errorText = null;
          });
        }
        return;
      }
      if (type == 'input-password' || type == 're-input-password') {
        final pw = widget.password ?? '';
        if (pw.isNotEmpty && !_triedManualPassword) {
          _triedManualPassword = true;
          bind.sessionLogin(
            sessionId: sid,
            osUsername: '',
            osPassword: '',
            password: pw,
            remember: false,
          );
          return;
        }
        if (mounted) {
          setState(() {
            _errorText = '摄像头需要密码验证（请在电脑端允许免密/查看摄像头）';
            _statusText = null;
          });
        }
        return;
      }
      if (type == 'error' ||
          title == 'Connection Error' ||
          type.contains('error')) {
        final msg = text.isNotEmpty
            ? translate(text)
            : (title.isNotEmpty ? translate(title) : '摄像头连接失败');
        if (mounted) {
          setState(() {
            _errorText = msg;
            _statusText = null;
          });
        }
      }
    } else if (name == 'close_connection') {
      if (mounted && !_closed) {
        setState(() {
          _errorText ??= '摄像头连接已断开';
          _statusText = null;
        });
      }
    }
  }

  Future<void> _handleRgba(SessionID sid, int display) async {
    if (_decodingFrame) {
      platformFFI.nextRgba(sid, display);
      return;
    }
    _decodingFrame = true;
    try {
      final sz = platformFFI.getRgbaSize(sid, display);
      if (sz == 0) return;
      final rgba = platformFFI.getRgba(sid, display, sz);
      if (rgba == null || rgba.isEmpty) return;

      _CameraDisplayInfo? info;
      if (display >= 0 && display < _displays.length) {
        info = _displays[display];
      } else if (_displays.isNotEmpty) {
        info = _displays.first;
      }
      if (info == null || info.width <= 0 || info.height <= 0) return;
      if (rgba.length < info.width * info.height * 4) return;

      final decoded = await img.decodeImageFromPixels(
        rgba,
        info.width,
        info.height,
        (isWeb || isWindows || isLinux)
            ? ui.PixelFormat.rgba8888
            : ui.PixelFormat.bgra8888,
      );
      if (decoded == null) return;
      if (!mounted || _closed || sid != _sessionId) {
        decoded.dispose();
        return;
      }
      final prev = _frameImage;
      setState(() {
        _frameImage = decoded;
        _statusText = null;
        _errorText = null;
      });
      if (prev != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => prev.dispose());
      }
    } catch (_) {
    } finally {
      _decodingFrame = false;
      if (!_closed && sid == _sessionId) {
        platformFFI.nextRgba(sid, display);
      }
    }
  }

  void _switchCamera() {
    final sid = _sessionId;
    if (sid == null || _displays.length <= 1) return;
    HapticFeedback.selectionClick();
    final nextIdx = (_currentDisplay + 1) % _displays.length;
    setState(() {
      _currentDisplay = nextIdx;
      _statusText = '正在切换摄像头...';
    });
    bind.sessionSwitchDisplay(
      isDesktop: isDesktop,
      sessionId: sid,
      value: Int32List.fromList([nextIdx]),
    );
  }

  void _ensureGeometry(Size viewport) {
    final maxW = viewport.width;
    final maxH = viewport.height;
    if (maxW <= 0 || maxH <= 0) return;
    if (!_geomInitialized) {
      _geomInitialized = true;
      _width = widget.isPortrait
          ? min(maxW * 0.58, 236.0)
          : min(maxW * 0.36, 224.0);
      _width = _width.clamp(_kMinWidth, max(_kMinWidth, maxW - 16.0));
      _height = (_width * 0.72)
          .clamp(_kMinHeight, max(_kMinHeight, maxH * 0.55));
      _left = ((maxW - _width) / 2.0).clamp(4.0, max(4.0, maxW - _width - 4.0));
      final desiredTop = widget.isPortrait ? (widget.topSafeInset + 10.0) : 10.0;
      _top = desiredTop.clamp(4.0, max(4.0, maxH - _height - 4.0));
    } else {
      _clampToViewport(viewport);
    }
  }

  void _clampToViewport(Size viewport) {
    final maxW = max(_kMinWidth, viewport.width * 0.94);
    final maxH = max(_kMinHeight, viewport.height * 0.78);
    _width = _width.clamp(_kMinWidth, maxW);
    _height = _height.clamp(_kMinHeight, maxH);
    _left = _left.clamp(0.0, max(0.0, viewport.width - _width));
    _top = _top.clamp(0.0, max(0.0, viewport.height - _height));
  }

  Widget _headerIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color color = Colors.white,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6.0),
        onTap: onTap,
        child: SizedBox(
          width: 26.0,
          height: 24.0,
          child: Icon(icon, color: color, size: 15.0),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, constraints) {
      final viewport = Size(constraints.maxWidth, constraints.maxHeight);
      _ensureGeometry(viewport);

      final titleLabel = _displays.length > 1
          ? '摄像头 ${_currentDisplay + 1}/${_displays.length}'
          : '摄像头';

      return Stack(
        children: [
          Positioned(
            left: _left,
            top: _top,
            width: _width,
            height: _height,
            child: Material(
              color: Colors.transparent,
              elevation: 8.0,
              borderRadius: BorderRadius.circular(12.0),
              clipBehavior: Clip.antiAlias,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xF012151B),
                  borderRadius: BorderRadius.circular(12.0),
                  border: Border.all(
                    color: Colors.white.withOpacity(0.28),
                    width: 1.0,
                  ),
                ),
                child: Stack(
                  children: [
                    // Main draggable & pinch-resizable camera body
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onScaleStart: (_) {
                          _scaleStartWidth = _width;
                          _scaleStartHeight = _height;
                        },
                        onScaleUpdate: (details) {
                          setState(() {
                            if (details.pointerCount >= 2 &&
                                (details.scale - 1.0).abs() > 0.01) {
                              final centerX = _left + _width / 2.0;
                              final centerY = _top + _height / 2.0;
                              _width = _scaleStartWidth * details.scale;
                              _height = _scaleStartHeight * details.scale;
                              _left = centerX - _width / 2.0;
                              _top = centerY - _height / 2.0;
                            } else {
                              _left += details.focalPointDelta.dx;
                              _top += details.focalPointDelta.dy;
                            }
                            _clampToViewport(viewport);
                          });
                        },
                        child: Column(
                          children: [
                            // Compact top title bar
                            Container(
                              height: _kHeaderHeight,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6.0),
                              decoration: const BoxDecoration(
                                color: Color(0xE61D222C),
                                border: Border(
                                  bottom: BorderSide(
                                    color: Colors.white12,
                                    width: 0.6,
                                  ),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 7.0,
                                    height: 7.0,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _frameImage != null
                                          ? const Color(0xFF34D399)
                                          : (_errorText != null
                                              ? Colors.redAccent
                                              : Colors.amberAccent),
                                    ),
                                  ),
                                  const SizedBox(width: 5.0),
                                  Expanded(
                                    child: Text(
                                      titleLabel,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.0,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  if (_displays.length > 1)
                                    _headerIcon(
                                      icon: Icons.cameraswitch_outlined,
                                      tooltip: '切换摄像头',
                                      onTap: _switchCamera,
                                    ),
                                  _headerIcon(
                                    icon: Icons.refresh_rounded,
                                    tooltip: '重连摄像头',
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      _connect();
                                    },
                                  ),
                                  _headerIcon(
                                    icon: Icons.close_rounded,
                                    tooltip: '关闭摄像头',
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      widget.onClose();
                                    },
                                  ),
                                ],
                              ),
                            ),
                            // Video viewport
                            Expanded(
                              child: Container(
                                width: double.infinity,
                                color: Colors.black,
                                child: _frameImage != null
                                    ? CustomPaint(
                                        painter: _CameraFramePainter(
                                          image: _frameImage!,
                                        ),
                                        size: Size.infinite,
                                      )
                                    : Center(
                                        child: Padding(
                                          padding: const EdgeInsets.all(8.0),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (_errorText == null) ...[
                                                const SizedBox(
                                                  width: 18.0,
                                                  height: 18.0,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2.0,
                                                    color: Colors.white70,
                                                  ),
                                                ),
                                                const SizedBox(height: 6.0),
                                              ],
                                              Text(
                                                _errorText ??
                                                    _statusText ??
                                                    '正在连接...',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  color: _errorText != null
                                                      ? Colors.orangeAccent
                                                      : Colors.white70,
                                                  fontSize: 11.0,
                                                ),
                                              ),
                                              if (_errorText != null) ...[
                                                const SizedBox(height: 6.0),
                                                InkWell(
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                  onTap: _connect,
                                                  child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                        horizontal: 10.0,
                                                        vertical: 4.0),
                                                    decoration: BoxDecoration(
                                                      color: MyTheme.accent,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              12),
                                                    ),
                                                    child: const Text(
                                                      '重试',
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 11.0,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Bottom-right single-finger resize grip
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (details) {
                          setState(() {
                            _width += details.delta.dx;
                            _height += details.delta.dy;
                            _clampToViewport(viewport);
                          });
                        },
                        child: Container(
                          width: 28.0,
                          height: 28.0,
                          alignment: Alignment.bottomRight,
                          padding: const EdgeInsets.all(4.0),
                          decoration: const BoxDecoration(
                            color: Color(0x55000000),
                            borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(8.0),
                            ),
                          ),
                          child: const Icon(
                            Icons.open_in_full_rounded,
                            size: 13.0,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    });
  }
}

class _CameraFramePainter extends CustomPainter {
  final ui.Image image;
  const _CameraFramePainter({required this.image});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final imgSize = Size(image.width.toDouble(), image.height.toDouble());
    if (imgSize.width <= 0 || imgSize.height <= 0) return;
    final fitted = applyBoxFit(BoxFit.contain, imgSize, size);
    final dst = Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    final src = Offset.zero & imgSize;
    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(covariant _CameraFramePainter oldDelegate) =>
      oldDelegate.image != image;
}
