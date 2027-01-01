import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse_widgets.dart';
import 'package:flutter_hbb/mobile/widgets/gesture_help.dart';
import 'package:flutter_hbb/mobile/widgets/mobile_camera_pip.dart';
import 'package:flutter_hbb/mobile/widgets/mobile_edge_tools.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_svg/svg.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/remote_input.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../utils/image.dart';
import '../widgets/dialog.dart';
import '../widgets/custom_scale_widget.dart';

final initText = '1' * 1024;

// Workaround for Android (default input method, Microsoft SwiftKey keyboard) when using physical keyboard.
// When connecting a physical keyboard, `KeyEvent.physicalKey.usbHidUsage` are wrong is using Microsoft SwiftKey keyboard.
// https://github.com/flutter/flutter/issues/159384
// https://github.com/flutter/flutter/issues/159383
void _disableAndroidSoftKeyboard({bool? isKeyboardVisible}) {
  if (isAndroid) {
    if (isKeyboardVisible != true) {
      // `enable_soft_keyboard` will be set to `true` when clicking the keyboard icon, in `openKeyboard()`.
      gFFI.invokeMethod("enable_soft_keyboard", false);
    }
  }
}

bool handleMobileLocalKeyEvent(KeyEvent event,
    {required bool remoteFocused, required InputModel inputModel}) {
  if (event is KeyUpEvent && inputModel.isViewOnly) {
    // View-only skips normal modifier cleanup; stale physical keys would
    // otherwise look like touch selections in the input helper.
    inputModel.handleKeyUpEventModifiers(event);
  }
  if (!remoteFocused &&
      event is KeyUpEvent &&
      const [
        PhysicalKeyboardKey.controlLeft,
        PhysicalKeyboardKey.controlRight,
        PhysicalKeyboardKey.altLeft,
        PhysicalKeyboardKey.altRight,
        PhysicalKeyboardKey.shiftLeft,
        PhysicalKeyboardKey.shiftRight,
        PhysicalKeyboardKey.metaLeft,
        PhysicalKeyboardKey.metaRight,
      ].contains(event.physicalKey)) {
    // Local UI may consume key-ups while the remote input path still owns
    // the modifiers pressed before focus moved.
    inputModel.handleKeyEvent(event);
  }
  return false;
}

class RemotePage extends StatefulWidget {
  RemotePage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay})
      : super(key: key);

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  @override
  State<RemotePage> createState() => _RemotePageState(id);
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  static const _volumeKeysChannel =
      MethodChannel('org.rustdesk.custom/volume_keys');
  static const double _kTopBarHeight = 52.0;
  static int _activePageSeq = 0;

  late final int _pageSeq;
  final RxInt _uiRevision = 0.obs;

  Timer? _timer;
  bool _showBar = !isWebDesktop;
  bool _showGestureHelp = false;
  bool _showEdgeTools = true;
  bool _leftShortcutsExpanded = false;
  bool _rightScrollExpanded = true;
  bool _rightScrollBeforeAppSwitcher = true;
  bool _showAppSwitcher = false;
  bool _showCameraPip = false;
  bool _screenshotMode = false;
  ui.Image? _screenshotFrozenImage;
  double _screenshotScale = 1.0;
  double _screenshotImgLeft = 0.0;
  double _screenshotImgTop = 0.0;
  bool _interceptVolumeKeys = isAndroid;
  final ValueNotifier<_TapRippleData?> _tapRippleNotifier =
      ValueNotifier<_TapRippleData?>(null);
  int _tapRippleSeq = 0;
  String _value = '';
  Orientation? _currentOrientation;
  final _uniqueKey = UniqueKey();
  Timer? _iosKeyboardWorkaroundTimer;

  void _updateUi([VoidCallback? fn]) {
    if (!mounted) return;
    fn?.call();
    _uiRevision.value++;
    setState(() {});
  }

  final _blockableOverlayState = BlockableOverlayState();

  final keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> keyboardSubscription;
  final FocusNode _mobileFocusNode = FocusNode();
  final FocusNode _physicalFocusNode = FocusNode();
  var _showEdit = false; // use soft keyboard
  bool _keyboardWasVisible = false;

  Worker? _waylandKeyboardGateWorker;
  bool _waylandKeyboardGateInitialized = false;

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;

  final TextEditingController _textController =
      TextEditingController(text: initText);

  _RemotePageState(String id) {
    initSharedStates(id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();
  }

  @override
  void initState() {
    super.initState();
    _pageSeq = ++_activePageSeq;
    gFFI.dialogManager.dismissAll();
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pageSeq != _activePageSeq) return;
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (isAndroid) {
        unawaited(_volumeKeysChannel.invokeMethod('set_cutout_fullscreen', true));
      }
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    WakelockManager.enable(_uniqueKey);
    _physicalFocusNode.requestFocus();
    HardwareKeyboard.instance.addHandler(_handleLocalKeyEvent);
    gFFI.inputModel.listenToMouse(true);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    keyboardSubscription =
        keyboardVisibilityController.onChange.listen(onSoftKeyboardChanged);
    gFFI.chatModel
        .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
    _blockableOverlayState.applyFfi(gFFI);
    gFFI.imageModel.addCallbackOnFirstImage((String peerId) {
      gFFI.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: gFFI.sessionId));
      if (gFFI.recordingModel.start) {
        showToast(translate('Automatically record outgoing sessions'));
      }
      _disableAndroidSoftKeyboard(
          isKeyboardVisible: keyboardVisibilityController.isVisible);
      // Automatically push phone clipboard to remote PC right after connecting
      // so right-click Paste / Ctrl+V works immediately.
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted && _pageSeq == _activePageSeq) {
          trySyncClipboard();
        }
      });
      // Seed shortcut action callbacks once the session is ready, so that
      // global keyboard shortcuts work even if the user never opens the
      // toolbar menu. The returned list is intentionally discarded — the
      // side effect of registering callbacks (inside toolbarControls) is
      // what we want here.
      if (mounted) {
        toolbarControls(context, widget.id, gFFI);
        // Mobile has no DesktopTabController, so tab-switch shortcuts will
        // log a no-handler debug line if a user binds one.
        registerSessionShortcutActions(gFFI);
        _registerMobileChatShortcut();
        registerToolbarShortcuts(context, widget.id, gFFI);
      }
    });
    WidgetsBinding.instance.addObserver(this);

    inputModel.keyboardInputAllowed = true;

    if (isAndroid) {
      _volumeKeysChannel.setMethodCallHandler(_handleVolumeKeyCall);
      _syncVolumeKeyIntercept();
      unawaited(_volumeKeysChannel.invokeMethod('start_keep_alive'));
    }

    // Wayland sessions may use clipboard-based text input on the controlled side.
    // Require explicit user confirmation before allowing soft-keyboard and
    // clipboard-assisted text input. Physical keyboard events are not gated here.
    _waylandKeyboardGateWorker = ever(gFFI.ffiModel.pi.isSet, (bool isSet) {
      if (isSet) {
        _initWaylandKeyboardGateIfNeeded();
      }
    });
    if (gFFI.ffiModel.pi.isSet.value) {
      _initWaylandKeyboardGateIfNeeded();
    }
  }

  @override
  Future<void> dispose() async {
    final isCurrentPage = _pageSeq == _activePageSeq;
    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _iosKeyboardWorkaroundTimer?.cancel();
    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    _tapRippleNotifier.dispose();
    _waylandKeyboardGateWorker?.dispose();
    _screenshotFrozenImage?.dispose();
    _screenshotFrozenImage = null;
    if (isCurrentPage) {
      // Close the session up-front so teardown happens synchronously on pop.
      unawaited(bind.sessionClose(sessionId: sessionId));
      gFFI.dialogManager.dismissAll();
      gFFI.dialogManager.hideMobileActionsOverlay(store: false);
      gFFI.inputModel.listenToMouse(false);
      gFFI.imageModel.disposeImage();
      gFFI.cursorModel.disposeImages();
      clearWaylandKeyboardPromptSuppressedForConnection(sessionId.toString());
      if (isAndroid) {
        unawaited(_volumeKeysChannel.invokeMethod('stop_keep_alive'));
        unawaited(_volumeKeysChannel.invokeMethod('set_intercept', false));
        unawaited(
            _volumeKeysChannel.invokeMethod('set_cutout_fullscreen', false));
        _volumeKeysChannel.setMethodCallHandler(null);
      }
      inputModel.keyboardInputAllowed = true;
    }
    // https://github.com/flutter/flutter/issues/64935
    super.dispose();
    await keyboardSubscription.cancel();
    WakelockManager.disable(_uniqueKey);
    if (!isCurrentPage || _pageSeq != _activePageSeq) {
      return;
    }
    await gFFI.invokeMethod("enable_soft_keyboard", true);
    if (_pageSeq != _activePageSeq) return;
    await gFFI.close();
    if (_pageSeq != _activePageSeq) return;
    gFFI.dialogManager.dismissAll();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
    if (_pageSeq != _activePageSeq) return;
    removeSharedStates(widget.id);
    // `on_voice_call_closed` should be called when the connection is ended.
    // The inner logic of `on_voice_call_closed` will check if the voice call is active.
    // Only one client is considered here for now.
    gFFI.chatModel.onVoiceCallClosed("End connection");
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      gFFI.ffiModel.onAndroidAppBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      gFFI.ffiModel.onAndroidAppResumed();
      trySyncClipboard();
      // Android 10+ sometimes delays clipboard focus slightly after resume.
      Future.delayed(const Duration(milliseconds: 250), () {
        if (mounted && _pageSeq == _activePageSeq) {
          trySyncClipboard();
        }
      });
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (isAndroid) {
        _syncVolumeKeyIntercept();
        unawaited(
            _volumeKeysChannel.invokeMethod('set_cutout_fullscreen', true));
      }
    }
  }

  // For client side
  // When switching from other app to this app, try to sync clipboard.
  void trySyncClipboard() {
    gFFI.invokeMethod("try_sync_clipboard");
  }

  bool _shouldGateKeyboardForWayland() {
    if (!(isAndroid || isIOS)) return false;
    final pi = gFFI.ffiModel.pi;
    return pi.platform == kPeerPlatformLinux && pi.isWayland;
  }

  void _initWaylandKeyboardGateIfNeeded() {
    if (!mounted) return;
    if (_waylandKeyboardGateInitialized) return;
    if (!_shouldGateKeyboardForWayland()) return;

    _waylandKeyboardGateInitialized = true;

    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (!shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = true;
      return;
    }

    inputModel.keyboardInputAllowed = false;

    // Ensure soft keyboard is not active before user confirms.
    _showEdit = false;
    gFFI.invokeMethod("enable_soft_keyboard", false);
    _mobileFocusNode.unfocus();
    _physicalFocusNode.requestFocus();
    _updateUi();
  }

  // to-do: It should be better to use transparent color instead of the bgColor.
  // But for now, the transparent color will cause the canvas to be white.
  // I'm sure that the white color is caused by the Overlay widget in BlockableOverlay.
  // But I don't know why and how to fix it.
  Widget emptyOverlay(Color bgColor) => BlockableOverlay(
        /// the Overlay key will be set with _blockableOverlayState in BlockableOverlay
        /// see override build() in [BlockableOverlay]
        state: _blockableOverlayState,
        underlying: Container(
          color: bgColor,
        ),
      );

  void onSoftKeyboardChanged(bool visible) {
    // Keep immersive sticky mode even when soft keyboard is shown so the
    // system status bar never pops in and shoves the remote screen downward.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (!visible) {
      // Only collapse the menu bar when closing the remote soft keyboard
      // (_showEdit), NOT when closing a login/password dialog keyboard.
      if (_showEdit) {
        _keyboardWasVisible = false;
        _showEdit = false;
        _showGestureHelp = false;
        _showBar = false;
      } else {
        _keyboardWasVisible = false;
      }
      // [pi.version.isNotEmpty] -> check ready or not, avoid login without soft-keyboard
      if (gFFI.chatModel.chatWindowOverlayEntry == null &&
          gFFI.ffiModel.pi.version.isNotEmpty) {
        gFFI.invokeMethod("enable_soft_keyboard", false);
      }

      if (isIOS) {
        _iosKeyboardWorkaroundTimer?.cancel();
        _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 100), () {
          if (!mounted || gFFI.chatModel.inputNode.hasFocus) return;
          _physicalFocusNode.unfocus();
          _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 50), () {
            if (!mounted || gFFI.chatModel.inputNode.hasFocus) return;
            _physicalFocusNode.requestFocus();
          });
        });
      }
    } else {
      _keyboardWasVisible = true;
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = null;
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        _mobileFocusNode.requestFocus();
      });
    }
    _updateUi();
  }

  void _handleIOSSoftKeyboardInput(String newValue) {
    var oldValue = _value;
    _value = newValue;
    var i = newValue.length - 1;
    for (; i >= 0 && newValue[i] != '1'; --i) {}
    var j = oldValue.length - 1;
    for (; j >= 0 && oldValue[j] != '1'; --j) {}
    if (i < j) j = i;
    var subNewValue = newValue.substring(j + 1);
    var subOldValue = oldValue.substring(j + 1);

    // get common prefix of subNewValue and subOldValue
    var common = 0;
    for (;
        common < subOldValue.length &&
            common < subNewValue.length &&
            subNewValue[common] == subOldValue[common];
        ++common) {}

    // get newStr from subNewValue
    var newStr = "";
    if (subNewValue.length > common) {
      newStr = subNewValue.substring(common);
    }

    // Set the value to the old value and early return if is still composing. (1 && 2)
    // 1. The composing range is valid
    // 2. The new string is shorter than the composing range.
    if (_textController.value.isComposingRangeValid) {
      final composingLength = _textController.value.composing.end -
          _textController.value.composing.start;
      if (composingLength > newStr.length) {
        _value = oldValue;
        return;
      }
    }

    // Delete the different part in the old value.
    for (i = 0; i < subOldValue.length - common; ++i) {
      inputModel.inputKey('VK_BACK');
    }

    // Input the new string.
    if (newStr.length > 1) {
      bind.sessionInputString(sessionId: sessionId, value: newStr);
    } else {
      inputChar(newStr);
    }
  }

  void _handleNonIOSSoftKeyboardInput(String newValue) {
    var oldValue = _value;
    _value = newValue;
    if (oldValue.isNotEmpty &&
        newValue.isNotEmpty &&
        oldValue[0] == '1' &&
        newValue[0] != '1') {
      // clipboard
      oldValue = '';
    }
    // This length-only diff assumes the IME appends at the end. If an IME
    // leaves the caret inside paired punctuation, later insertions can replay
    // the closing symbol: "()" -> "(a)" sends ")" instead of "a". This is a
    // client text-diff issue, independent of the host keyboard layout.
    if (newValue.length == oldValue.length) {
      // ?
    } else if (newValue.length < oldValue.length) {
      final char = 'VK_BACK';
      inputModel.inputKey(char);
    } else {
      final content = newValue.substring(oldValue.length);
      if (content.length > 1) {
        if (oldValue != '' &&
            content.length == 2 &&
            (content == '""' ||
                content == '()' ||
                content == '[]' ||
                content == '<>' ||
                content == "{}" ||
                content == '”“' ||
                content == '《》' ||
                content == '（）' ||
                content == '【】')) {
          // can not only input content[0], because when input ], [ are also auo insert, which cause ] never be input
          bind.sessionInputString(sessionId: sessionId, value: content);
          _openKeyboardUnlocked();
          return;
        }
        bind.sessionInputString(sessionId: sessionId, value: content);
      } else {
        inputChar(content);
      }
    }
  }

  // handle mobile virtual keyboard
  void handleSoftKeyboardInput(String newValue) {
    if (!inputModel.keyboardInputAllowed) {
      return;
    }
    if (isIOS) {
      _handleIOSSoftKeyboardInput(newValue);
    } else {
      _handleNonIOSSoftKeyboardInput(newValue);
    }
  }

  void inputChar(String char) {
    if (!inputModel.keyboardInputAllowed) {
      return;
    }
    if (char == '\n') {
      char = 'VK_RETURN';
    } else if (char == ' ') {
      char = 'VK_SPACE';
    }
    inputModel.inputKey(char);
  }

  void openKeyboard() {
    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = false;
      showWaylandKeyboardInputWarningDialog(
        id: widget.id,
        connectionId: sessionId.toString(),
        ffi: gFFI,
        onEnable: () async {
          _openKeyboardUnlocked();
        },
      );
      return;
    }
    _openKeyboardUnlocked();
  }

  void _openKeyboardUnlocked() {
    inputModel.keyboardInputAllowed = true;
    gFFI.invokeMethod("enable_soft_keyboard", true);
    // destroy first, so that our _value trick can work
    _value = initText;
    _textController.text = _value;
    _updateUi(() => _showEdit = false);
    _timer?.cancel();
    _timer = Timer(kMobileDelaySoftKeyboard, () {
      // show now, and sleep a while to requestFocus to
      // make sure edit ready, so that keyboard won't show/hide/show/hide happen
      _updateUi(() => _showEdit = true);
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        _mobileFocusNode.requestFocus();
      });
    });
  }

  Widget _barWidget(BuildContext ctx, bool hasDisplays,
      {required bool isPortrait, required bool kbVisible}) {
    if (!hasDisplays) return const Offstage();
    // In portrait mode, hide the bottom menu bar while soft keyboard is open so
    // KeyHelpTools sits pixel-flush right above the keyboard.
    if (isPortrait && kbVisible) return const Offstage();
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: isPortrait
          ? [
              if (_showGestureHelp) getGestureHelp(ctx),
              if (_showBar) getTopAppBar(ctx, isPortrait: true),
            ]
          : [
              if (_showBar) getTopAppBar(ctx, isPortrait: false),
              if (_showGestureHelp) getGestureHelp(ctx),
            ],
    );
    if (isPortrait) {
      return SafeArea(top: false, bottom: true, child: content);
    }
    return content;
  }

  Future<dynamic> _handleVolumeKeyCall(MethodCall call) async {
    if (!mounted) return null;
    if (call.method == 'scroll') {
      final dir = (call.arguments as int?) ?? 0;
      if (dir != 0) {
        gFFI.inputModel.scroll(dir);
        HapticFeedback.selectionClick();
      }
    } else if (call.method == 'toggle_mode') {
      gFFI.ffiModel.toggleTouchMode();
      final isTouch = gFFI.ffiModel.touchMode;
      bind.mainSetLocalOption(
          key: kOptionTouchMode, value: isTouch ? 'Y' : 'N');
      HapticFeedback.mediumImpact();
      showToast(isTouch ? '触控模式' : '鼠标模式');
      _updateUi();
    } else if (call.method == 'toggle_lock_canvas') {
      final nextLocked = !gFFI.canvasModel.locked;
      gFFI.canvasModel.setLocked(nextLocked);
      HapticFeedback.mediumImpact();
      showToast(nextLocked ? '已固定画布' : '已取消固定画布');
      _updateUi();
    }
    return null;
  }

  void _syncVolumeKeyIntercept() {
    if (!isAndroid) return;
    unawaited(_volumeKeysChannel.invokeMethod(
        'set_intercept', _interceptVolumeKeys));
  }

  void _toggleVolumeKeyIntercept() {
    _updateUi(() => _interceptVolumeKeys = !_interceptVolumeKeys);
    _syncVolumeKeyIntercept();
    HapticFeedback.selectionClick();
    showToast(_interceptVolumeKeys
        ? '已接管音量键（滚动 / 双击+切模式 / 双击-固定画布）'
        : '已释放音量键给系统');
  }

  Future<void> _pastePhoneClipboard() async {
    HapticFeedback.selectionClick();
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isEmpty) {
        showToast('手机剪贴板为空');
        return;
      }
      final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      final lines = normalized.split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].isNotEmpty) {
          await bind.sessionInputString(sessionId: sessionId, value: lines[i]);
        }
        if (i < lines.length - 1) {
          inputModel.inputKey('VK_RETURN');
        }
      }
      showToast('已粘贴 (${text.length} 字)');
    } catch (_) {
      showToast('读取手机剪贴板失败');
    }
  }

  Future<void> _pastePhoneImage() async {
    HapticFeedback.selectionClick();
    try {
      final picker = ImagePicker();
      final XFile? file = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 90,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        showToast('图片读取为空');
        return;
      }
      if (bytes.length > 10 * 1024 * 1024) {
        showToast('图片过大（超过 10MB）');
        return;
      }
      await bind.sessionPasteImage(sessionId: sessionId, data: bytes);
      showToast('已发送图片并粘贴');
    } catch (_) {
      showToast('选择图片失败');
    }
  }

  void _enterRegionScreenshotMode() {
    HapticFeedback.selectionClick();
    final img = gFFI.imageModel.image;
    if (img == null) {
      showToast('当前暂无远程画面可截图');
      return;
    }
    // Clone the live frame so incoming video updates (which dispose the old
    // ImageModel._image immediately) never invalidate our frozen screenshot.
    ui.Image cloned;
    try {
      cloned = img.clone();
    } catch (_) {
      showToast('画面正在刷新，请稍后再点截图');
      return;
    }
    final prevFrozen = _screenshotFrozenImage;
    final c = gFFI.canvasModel;
    var s = c.scale;
    if (gFFI.ffiModel.isPeerLinux) {
      final displays = gFFI.ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        s = s / displays[0].scale;
      }
    }
    if (s <= 0) s = 1.0;
    final adjust = c.getAdjustY();
    final imgLeft = (c.x / s).toInt() * s;
    final imgTop = ((c.y + adjust) / s).toInt() * s;
    _updateUi(() {
      _showEdit = false;
      _showGestureHelp = false;
      _screenshotFrozenImage = cloned;
      _screenshotScale = s;
      _screenshotImgLeft = imgLeft;
      _screenshotImgTop = imgTop;
      _screenshotMode = true;
    });
    if (prevFrozen != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => prevFrozen.dispose());
    }
  }

  void _exitRegionScreenshotMode() {
    final prevFrozen = _screenshotFrozenImage;
    if (!_screenshotMode && prevFrozen == null) return;
    _updateUi(() {
      _screenshotMode = false;
      _screenshotFrozenImage = null;
    });
    if (prevFrozen != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => prevFrozen.dispose());
    }
  }

  Future<Uint8List?> _cropScreenshotToPng(Rect screenRect) async {
    ui.Image? img = _screenshotFrozenImage;
    ui.Image? tempClone;
    if (img == null) {
      final live = gFFI.imageModel.image;
      if (live == null) return null;
      tempClone = live.clone();
      img = tempClone;
    }
    try {
      final s = _screenshotScale > 0 ? _screenshotScale : 1.0;
      final imgW = img.width.toDouble();
      final imgH = img.height.toDouble();
      final srcLeft =
          ((screenRect.left - _screenshotImgLeft) / s).clamp(0.0, imgW);
      final srcTop =
          ((screenRect.top - _screenshotImgTop) / s).clamp(0.0, imgH);
      final srcRight =
          ((screenRect.right - _screenshotImgLeft) / s).clamp(0.0, imgW);
      final srcBottom =
          ((screenRect.bottom - _screenshotImgTop) / s).clamp(0.0, imgH);
      final cropW = (srcRight - srcLeft).round();
      final cropH = (srcBottom - srcTop).round();
      if (cropW < 2 || cropH < 2) return null;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(srcLeft, srcTop, cropW.toDouble(), cropH.toDouble()),
        Rect.fromLTWH(0, 0, cropW.toDouble(), cropH.toDouble()),
        Paint()..filterQuality = FilterQuality.none,
      );
      final picture = recorder.endRecording();
      final cropped = await picture.toImage(cropW, cropH);
      final byteData = await cropped.toByteData(format: ui.ImageByteFormat.png);
      cropped.dispose();
      picture.dispose();
      return byteData?.buffer.asUint8List();
    } finally {
      tempClone?.dispose();
    }
  }

  Future<void> _sendCroppedScreenshotToPc(Rect screenRect) async {
    HapticFeedback.selectionClick();
    try {
      final bytes = await _cropScreenshotToPng(screenRect);
      if (bytes == null || bytes.isEmpty) {
        showToast('请先框选远程画面区域');
        return;
      }
      if (bytes.length > 10 * 1024 * 1024) {
        showToast('截图过大（超过 10MB）');
        return;
      }
      _exitRegionScreenshotMode();
      await bind.sessionPasteImage(sessionId: sessionId, data: bytes);
      showToast('已截图并写入电脑剪贴板/粘贴');
    } catch (e) {
      debugPrint('Failed to send cropped screenshot to PC: $e');
      showToast('发送截图失败');
    }
  }

  Future<void> _saveCroppedScreenshotToPhone(Rect screenRect) async {
    HapticFeedback.selectionClick();
    try {
      final bytes = await _cropScreenshotToPng(screenRect);
      if (bytes == null || bytes.isEmpty) {
        showToast('请先框选远程画面区域');
        return;
      }
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final filename =
          'rustdesk_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.png';
      _exitRegionScreenshotMode();
      if (isAndroid) {
        final ok = await _volumeKeysChannel.invokeMethod<bool>(
              'save_screenshot_png',
              {'bytes': bytes, 'filename': filename},
            ) ??
            false;
        showToast(ok ? '已保存截图到相册 (Pictures/RustDesk)' : '保存截图失败');
      } else {
        showToast('当前平台暂不支持相册保存');
      }
    } catch (e) {
      debugPrint('Failed to save cropped screenshot to phone: $e');
      showToast('保存截图失败');
    }
  }

  void _toggleAppSwitcher() {
    HapticFeedback.selectionClick();
    if (!_showAppSwitcher) {
      _rightScrollBeforeAppSwitcher = _rightScrollExpanded;
      _updateUi(() {
        _showEdgeTools = true;
        _showAppSwitcher = true;
        _showGestureHelp = false;
      });
      // Request live taskbar window list + icons from custom Windows host.
      bind.sessionListTaskbarApps(sessionId: sessionId);
    } else {
      _updateUi(() {
        _showAppSwitcher = false;
        _rightScrollExpanded = _rightScrollBeforeAppSwitcher;
      });
    }
  }

  void _showTapRipple(Offset localPos) {
    if (!mounted) return;
    _tapRippleSeq++;
    _tapRippleNotifier.value = _TapRippleData(localPos, _tapRippleSeq);
  }

  void _clearTapRipple(int seq) {
    if (!mounted || _tapRippleSeq != seq) return;
    _tapRippleNotifier.value = null;
  }

  Widget _barExpandButton({
    required bool isPortrait,
    required double bottomSafeInset,
  }) =>
      Positioned(
        top: isPortrait ? null : 6,
        bottom: isPortrait ? (10 + bottomSafeInset) : null,
        right: 8,
        child: Material(
          color: MyTheme.accent.withOpacity(0.9),
          elevation: 4,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => _updateUi(() => _showBar = true),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Icon(
                isPortrait ? Icons.expand_less : Icons.expand_more,
                color: Colors.white,
                size: 22,
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final keyboardIsVisible =
        keyboardVisibilityController.isVisible && _showEdit;
    final showActionButton = keyboardIsVisible || _showGestureHelp;
    final outerMediaQuery = MediaQuery.of(context);
    final keyboardInset = outerMediaQuery.viewInsets.bottom;
    final bottomSafeInset = outerMediaQuery.padding.bottom;

    return WillPopScope(
      onWillPop: () async {
        clientClose(sessionId, gFFI);
        return false;
      },
      child: Scaffold(
          resizeToAvoidBottomInset: false,
          // workaround for https://github.com/rustdesk/rustdesk/issues/3131
          floatingActionButtonLocation: keyboardIsVisible
              ? FABLocation(
                  FloatingActionButtonLocation.endFloat,
                  0,
                  -(keyboardInset > 0 ? keyboardInset + 28.0 : 20.0),
                )
              : null,
          floatingActionButton: !showActionButton
              ? null
              : FloatingActionButton(
                  mini: true,
                  child: Icon(
                    Icons.expand_more,
                    color: Colors.white,
                  ),
                  backgroundColor: MyTheme.accent,
                  onPressed: () {
                    _updateUi(() {
                      if (keyboardIsVisible) {
                        _keyboardWasVisible = false;
                        _showEdit = false;
                        _showGestureHelp = false;
                        _showBar = false;
                        gFFI.invokeMethod("enable_soft_keyboard", false);
                        _mobileFocusNode.unfocus();
                        _physicalFocusNode.requestFocus();
                      } else if (_showGestureHelp) {
                        _showGestureHelp = false;
                      }
                    });
                  }),
          body: BlockableOverlay(
            state: _blockableOverlayState,
            underlying: Obx(() {
              // Read all reactive observables unconditionally so GetX never
              // throws "improper use" and every _updateUi() rebuilds inside
              // the Overlay entry immediately.
              final _ = _uiRevision.value;
              final piIsSet = gFFI.ffiModel.pi.isSet.value;
              final waitForFirstImage = gFFI.ffiModel.waitForFirstImage.value;
              final hasDisplays = gFFI.ffiModel.pi.displays.isNotEmpty;
              final isPhysicalMouse = inputModel.isPhysicalMouse.value;
              final chatKeyboardRequested =
                  gFFI.chatModel.softKeyboardRequested.value;
              final relativeMouse = gFFI.inputModel.relativeMouseMode.value;
              if (piIsSet && !waitForFirstImage) {
                gFFI.ffiModel.tryShowAndroidActionsOverlay();
              }
              return Builder(builder: (innerCtx) {
                // Subscribe to Provider models inside the Overlay subtree so
                // touchMode / locked / permissions changes rebuild immediately.
                Provider.of<FfiModel>(innerCtx);
                Provider.of<CanvasModel>(innerCtx);
                final liveMq = MediaQuery.of(innerCtx);
                final liveKeyboardInset =
                    liveMq.viewInsets.bottom > 0 ? liveMq.viewInsets.bottom : keyboardInset;
                final liveBottomSafe =
                    liveMq.padding.bottom > 0 ? liveMq.padding.bottom : bottomSafeInset;
                final liveTopSafe = liveMq.padding.top > 0
                    ? liveMq.padding.top
                    : outerMediaQuery.padding.top;
                final kbVisible = keyboardVisibilityController.isVisible &&
                    (_showEdit || chatKeyboardRequested);
                return getRawPointerAndKeyBody(
                  innerCtx,
                  Container(
                    color: kColorCanvas,
                    child: isWebDesktop
                        ? getBodyForDesktopWithListener(innerCtx)
                        : SafeArea(
                            top: false,
                            bottom: false,
                            child:
                                OrientationBuilder(builder: (ctx, orientation) {
                              final isPortrait =
                                  orientation == Orientation.portrait;
                              if (_currentOrientation != orientation) {
                                Timer(const Duration(milliseconds: 200), () {
                                  gFFI.dialogManager
                                      .resetMobileActionsOverlay(ffi: gFFI);
                                  _currentOrientation = orientation;
                                  gFFI.canvasModel.updateViewStyle();
                                });
                              }
                              final bar = _barWidget(
                                ctx,
                                hasDisplays,
                                isPortrait: isPortrait,
                                kbVisible: kbVisible,
                              );
                              final canvasArea = Expanded(
                                child: ClipRect(
                                  child: withKeyHelpTools(
                                    isPhysicalMouse
                                        ? getBodyForMobile()
                                        : RawTouchGestureDetectorRegion(
                                            child: getBodyForMobile(),
                                            ffi: gFFI,
                                            onTouchTapFeedback: _showTapRipple,
                                          ),
                                    hasDisplays: hasDisplays,
                                    chatKeyboardRequested:
                                        chatKeyboardRequested,
                                    relativeMouseMode: relativeMouse,
                                    isPortrait: isPortrait,
                                    keyboardInset: liveKeyboardInset,
                                    topSafeInset: liveTopSafe,
                                    bottomSafeInset: liveBottomSafe,
                                  ),
                                ),
                              );
                              return Container(
                                color: MyTheme.canvasColor,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: isPortrait
                                      ? [canvasArea, bar]
                                      : [bar, canvasArea],
                                ),
                              );
                            }),
                          ),
                  ),
                );
              });
            }),
          )),
    );
  }

  bool _handleLocalKeyEvent(KeyEvent event) => handleMobileLocalKeyEvent(event,
      remoteFocused: _physicalFocusNode.hasPrimaryFocus, inputModel: inputModel);

  Widget getRawPointerAndKeyBody(BuildContext ctx, Widget child) {
    final ffiModel = Provider.of<FfiModel>(ctx);
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: inputModel,
      // Disable RawKeyFocusScope before the connecting is established.
      // The "Delete" key on the soft keyboard may be grabbed when inputting the password dialog.
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? RawKeyFocusScope(
              focusNode: _physicalFocusNode,
              inputModel: inputModel,
              child: child)
          : child,
    );
  }

  Widget _slimBarIcon({
    required Widget icon,
    required VoidCallback? onPressed,
    String? tooltip,
    bool active = false,
  }) {
    final button = Container(
      margin: const EdgeInsets.symmetric(horizontal: 2),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Material(
          color: active ? Colors.white.withOpacity(0.24) : Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onPressed,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: IconTheme(
                  data: IconThemeData(
                    color: onPressed == null ? Colors.white38 : Colors.white,
                    size: 24,
                  ),
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null && tooltip.isNotEmpty) {
      return Tooltip(message: tooltip, child: button);
    }
    return button;
  }

  Widget getTopAppBar(BuildContext ctx, {required bool isPortrait}) {
    final ffiModel = Provider.of<FfiModel>(ctx);
    return Material(
      elevation: 4,
      color: MyTheme.accent,
      child: SizedBox(
        height: _kTopBarHeight,
        child: Row(
          mainAxisSize: MainAxisSize.max,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Row(
                    children: <Widget>[
                          _slimBarIcon(
                            icon: const Icon(Icons.clear),
                            tooltip: '断开',
                            onPressed: () {
                              clientClose(sessionId, gFFI);
                            },
                          ),
                          if (bind.mainGetBuildinOption(
                                  key: kOptionHideToolbarDisplaySettings) !=
                              'Y')
                            _slimBarIcon(
                              icon: const Icon(Icons.tv),
                              tooltip: '显示',
                              onPressed: () {
                                _updateUi(() => _showEdit = false);
                                showOptions(
                                    ctx, widget.id, gFFI.dialogManager);
                              },
                            )
                        ] +
                        (isWebDesktop || ffiModel.viewOnly || !ffiModel.keyboard
                            ? []
                            : gFFI.ffiModel.isPeerAndroid
                                ? [
                                    _slimBarIcon(
                                        icon: const Icon(Icons.keyboard),
                                        onPressed: openKeyboard),
                                    _slimBarIcon(
                                      icon: const Icon(Icons.build),
                                      onPressed: () => gFFI.dialogManager
                                          .toggleMobileActionsOverlay(
                                              ffi: gFFI),
                                    )
                                  ]
                                : [
                                    _slimBarIcon(
                                        icon: const Icon(Icons.keyboard),
                                        tooltip: '键盘',
                                        onPressed: openKeyboard),
                                    _slimBarIcon(
                                        icon:
                                            const Icon(Icons.content_paste_go),
                                        tooltip: '粘贴手机剪贴板',
                                        onPressed: _pastePhoneClipboard),
                                    _slimBarIcon(
                                        icon: const Icon(
                                            Icons.add_photo_alternate_outlined),
                                        tooltip: '一键贴图',
                                        onPressed: _pastePhoneImage),
                                    _slimBarIcon(
                                        icon: const Icon(
                                            Icons.content_cut_rounded),
                                        tooltip: '区域截图',
                                        active: _screenshotMode,
                                        onPressed: _screenshotMode
                                            ? _exitRegionScreenshotMode
                                            : _enterRegionScreenshotMode),
                                    if (bind.mainGetBuildinOption(
                                                key:
                                                    kOptionHideToolbarViewCamera) !=
                                            'Y' &&
                                        !isViewCameraMenuHidden())
                                      _slimBarIcon(
                                        icon: Icon(_showCameraPip
                                            ? Icons.videocam
                                            : Icons.videocam_outlined),
                                        tooltip:
                                            _showCameraPip ? '关闭摄像头' : '看摄像头',
                                        active: _showCameraPip,
                                        onPressed: () {
                                          HapticFeedback.selectionClick();
                                          _updateUi(() => _showCameraPip =
                                              !_showCameraPip);
                                        },
                                      ),
                                    if (bind.mainGetBuildinOption(
                                            key:
                                                kOptionHideToolbarKeyboardSettings) !=
                                        'Y')
                                      _slimBarIcon(
                                        icon: Icon(gFFI.ffiModel.touchMode
                                            ? Icons.touch_app
                                            : Icons.mouse),
                                        tooltip: '触控/鼠标',
                                        active: _showGestureHelp,
                                        onPressed: () => _updateUi(() =>
                                            _showGestureHelp =
                                                !_showGestureHelp),
                                      ),
                                    _slimBarIcon(
                                      icon: const Icon(Icons.apps_rounded),
                                      tooltip: '切换应用',
                                      active: _showAppSwitcher,
                                      onPressed: _toggleAppSwitcher,
                                    ),
                                    _slimBarIcon(
                                      icon: Icon(gFFI.canvasModel.locked
                                          ? Icons.lock
                                          : Icons.lock_open),
                                      tooltip: gFFI.canvasModel.locked
                                          ? '取消固定画布'
                                          : '固定画布',
                                      active: gFFI.canvasModel.locked,
                                      onPressed: () {
                                        final nextLocked =
                                            !gFFI.canvasModel.locked;
                                        gFFI.canvasModel.setLocked(nextLocked);
                                        HapticFeedback.selectionClick();
                                        showToast(nextLocked
                                            ? '已固定画布'
                                            : '已取消固定画布');
                                        _updateUi();
                                      },
                                    ),
                                    _slimBarIcon(
                                      icon: Icon(_showEdgeTools
                                          ? Icons.view_column
                                          : Icons.view_column_outlined),
                                      tooltip:
                                          _showEdgeTools ? '隐藏两侧快捷键' : '显示两侧快捷键',
                                      active: _showEdgeTools,
                                      onPressed: () {
                                        HapticFeedback.selectionClick();
                                        _updateUi(() {
                                          _showEdgeTools = !_showEdgeTools;
                                          if (!_showEdgeTools &&
                                              _showAppSwitcher) {
                                            _showAppSwitcher = false;
                                            _rightScrollExpanded =
                                                _rightScrollBeforeAppSwitcher;
                                          }
                                        });
                                      },
                                    ),
                                    if (isAndroid)
                                      _slimBarIcon(
                                        icon: Icon(_interceptVolumeKeys
                                            ? Icons.volume_up
                                            : Icons.volume_off),
                                        tooltip: _interceptVolumeKeys
                                            ? '已接管音量键'
                                            : '已释放音量键',
                                        active: _interceptVolumeKeys,
                                        onPressed: _toggleVolumeKeyIntercept,
                                      ),
                                  ]) +
                        (isWeb
                            ? []
                            : <Widget>[
                                futureBuilder(
                                    future: gFFI.invokeMethod("get_value",
                                        "KEY_IS_SUPPORT_VOICE_CALL"),
                                    hasData: (isSupportVoiceCall) =>
                                        _slimBarIcon(
                                          icon: isAndroid && isSupportVoiceCall
                                              ? SvgPicture.asset(
                                                  'assets/chat.svg',
                                                  width: 22,
                                                  height: 22,
                                                  colorFilter: ColorFilter.mode(
                                                      Colors.white,
                                                      BlendMode.srcIn))
                                              : const Icon(Icons.message),
                                          onPressed: () => isAndroid &&
                                                  isSupportVoiceCall
                                              ? showChatOptions(widget.id)
                                              : onPressedTextChat(widget.id),
                                        ))
                              ]) +
                        [
                          _slimBarIcon(
                            icon: const Icon(Icons.more_vert),
                            tooltip: '更多',
                            onPressed: () {
                              _updateUi(() => _showEdit = false);
                              showActions(widget.id);
                            },
                          ),
                        ]),
              ),
            ),
            _slimBarIcon(
              icon: Icon(isPortrait ? Icons.expand_more : Icons.expand_less),
              tooltip: '收起',
              onPressed: gFFI.ffiModel.waitForFirstImage.isTrue
                  ? null
                  : () {
                      _updateUi(() {
                        _showBar = !_showBar;
                        if (!_showBar) _showGestureHelp = false;
                      });
                    },
            ),
          ],
        ),
      ),
    );
  }

  bool get showCursorPaint =>
      !gFFI.ffiModel.isPeerAndroid &&
      !gFFI.canvasModel.cursorEmbedded &&
      !gFFI.inputModel.relativeMouseMode.value &&
      !gFFI.ffiModel.touchMode;

  // The key bar sits above the canvas, outside its gesture region: a touch on the bar must not
  // also reach the canvas recognizers, which would send it to the remote as a mouse event.
  // The cursor and the touch-mode virtual mouse stay above the bar, as they were inside the canvas
  // stack. The mouse-mode virtual mouse stays inside the region: see getBodyForMobile.
  Widget withKeyHelpTools(
    Widget body, {
    required bool hasDisplays,
    required bool chatKeyboardRequested,
    required bool relativeMouseMode,
    required bool isPortrait,
    required double keyboardInset,
    required double topSafeInset,
    required double bottomSafeInset,
  }) {
    final kbVisible = keyboardVisibilityController.isVisible &&
        (_showEdit || chatKeyboardRequested);
    final showCursor = !gFFI.ffiModel.isPeerAndroid &&
        !gFFI.canvasModel.cursorEmbedded &&
        !relativeMouseMode &&
        !gFFI.ffiModel.touchMode;
    // Place KeyHelpTools at bottom in portrait (or directly above soft keyboard
    // whenever keyboard is open in any orientation).
    final placeKeysAtBottom = isPortrait || (kbVisible && keyboardInset > 0);
    final double keysBottom = kbVisible
        ? keyboardInset
        : (isPortrait && !_showBar ? bottomSafeInset : 0.0);
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        // Non-positioned SizedBox.expand guarantees the Stack always fills
        // canvasArea (preventing 0-width collapse when docked keyboard opens)
        // WITHOUT using StackFit.expand (which would expand CursorPaint's
        // CustomPaint to full screen and swallow all touches!).
        SizedBox.expand(child: body),
        Positioned.fill(
          child: IgnorePointer(
            child: ValueListenableBuilder<_TapRippleData?>(
              valueListenable: _tapRippleNotifier,
              builder: (_, ripple, __) {
                if (ripple == null) return const SizedBox.shrink();
                return Stack(
                  children: [
                    _TapRippleOverlay(
                      key: ValueKey<int>(ripple.seq),
                      position: ripple.position,
                      onFinished: () => _clearTapRipple(ripple.seq),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
        MobileEdgeTools(
          ffi: gFFI,
          visible: _showEdgeTools && !_screenshotMode,
          isPortrait: isPortrait,
          keyboardIsVisible: kbVisible || _showGestureHelp,
          leftExpanded: _leftShortcutsExpanded,
          onLeftExpandedChanged: (v) =>
              _updateUi(() => _leftShortcutsExpanded = v),
          rightExpanded: _rightScrollExpanded,
          onRightExpandedChanged: (v) =>
              _updateUi(() => _rightScrollExpanded = v),
          showAppSwitcher: _showAppSwitcher,
          onToggleAppSwitcher: _toggleAppSwitcher,
          onOpenKeyboard: openKeyboard,
          onPastePhoneClipboard: _pastePhoneClipboard,
          onPastePhoneImage: _pastePhoneImage,
        ),
        if (!_showBar && !kbVisible && !_screenshotMode && hasDisplays)
          _barExpandButton(
            isPortrait: isPortrait,
            bottomSafeInset: bottomSafeInset,
          ),
        Positioned(
          left: 0,
          right: 0,
          top: placeKeysAtBottom ? null : 0.0,
          bottom: placeKeysAtBottom ? keysBottom : null,
          child: KeyHelpTools(
            keyboardIsVisible: kbVisible,
            showGestureHelp: _showGestureHelp,
            isAtBottom: placeKeysAtBottom,
          ),
        ),
        if (showCursor) IgnorePointer(child: CursorPaint(widget.id)),
        if (gFFI.ffiModel.touchMode && !_screenshotMode)
          FloatingMouse(
            ffi: gFFI,
          ),
        if (_showCameraPip && !_screenshotMode && hasDisplays)
          Positioned.fill(
            child: MobileCameraPip(
              peerId: widget.id,
              parentSessionId: sessionId,
              password: widget.password,
              isSharedPassword: widget.isSharedPassword,
              forceRelay: widget.forceRelay,
              isPortrait: isPortrait,
              topSafeInset: topSafeInset,
              onClose: () => _updateUi(() => _showCameraPip = false),
            ),
          ),
        if (_screenshotMode)
          Positioned.fill(
            child: _RegionScreenshotOverlay(
              frozenImage: _screenshotFrozenImage,
              imgLeft: _screenshotImgLeft,
              imgTop: _screenshotImgTop,
              imageBounds: _screenshotFrozenImage == null
                  ? null
                  : Rect.fromLTWH(
                      _screenshotImgLeft,
                      _screenshotImgTop,
                      _screenshotFrozenImage!.width * _screenshotScale,
                      _screenshotFrozenImage!.height * _screenshotScale,
                    ),
              scale: _screenshotScale,
              onSendToPc: _sendCroppedScreenshotToPc,
              onSaveToPhone: _saveCroppedScreenshotToPhone,
              onCancel: _exitRegionScreenshotMode,
            ),
          ),
      ],
    );
  }

  Widget getBodyForMobile() {
    return Container(
        color: MyTheme.canvasColor,
        child: Stack(children: () {
          final paints = [
            ImagePaint(ffiModel: gFFI.ffiModel),
            Positioned(
              top: 10,
              right: 10,
              child: QualityMonitor(gFFI.qualityMonitorModel),
            ),
            SizedBox(
              width: 0,
              height: 0,
              child: !_showEdit
                  ? Container()
                  : TextFormField(
                      textInputAction: TextInputAction.newline,
                      autocorrect: false,
                      // Flutter 3.16.9 Android.
                      // `enableSuggestions` causes secure keyboard to be shown.
                      // https://github.com/flutter/flutter/issues/139143
                      // https://github.com/flutter/flutter/issues/146540
                      // enableSuggestions: false,
                      autofocus: true,
                      focusNode: _mobileFocusNode,
                      maxLines: null,
                      controller: _textController,
                      // trick way to make backspace work always
                      keyboardType: TextInputType.multiline,
                      // `onChanged` may be called depending on the input method if this widget is wrapped in
                      // `Focus(onKeyEvent: ..., child: ...)`
                      // For `Backspace` button in the soft keyboard:
                      // en/fr input method:
                      //      1. The button will not trigger `onKeyEvent` if the text field is not empty.
                      //      2. The button will trigger `onKeyEvent` if the text field is empty.
                      // ko/zh/ja input method: the button will trigger `onKeyEvent`
                      //                     and the event will not popup if `KeyEventResult.handled` is returned.
                      onChanged: handleSoftKeyboardInput,
                    ).workaroundFreezeLinuxMint(),
            ),
          ];
          // Holding a virtual button while another finger drags needs both pointers in the canvas
          // recognizers (isSpecialHoldDragActive), so these stay inside the gesture region.
          if (!gFFI.ffiModel.touchMode) {
            paints.add(FloatingMouseWidgets(
              ffi: gFFI,
            ));
          }
          return paints;
        }()));
  }

  Widget getBodyForDesktopWithListener(BuildContext ctx) {
    final ffiModel = Provider.of<FfiModel>(ctx);
    var paints = <Widget>[ImagePaint(ffiModel: ffiModel)];
    if (showCursorPaint) {
      final cursor = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      if (ffiModel.keyboard || cursor) {
        paints.add(CursorPaint(widget.id));
      }
    }
    return Container(
        color: MyTheme.canvasColor, child: Stack(children: paints));
  }

  List<TTextMenu> _getMobileActionMenus() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformAndroid ||
        !gFFI.ffiModel.keyboard) {
      return [];
    }
    final enabled = versionCmp(gFFI.ffiModel.pi.version, '1.2.7') >= 0;
    if (!enabled) return [];
    return [
      TTextMenu(
        child: Text(translate('Back')),
        onPressed: () => gFFI.inputModel.onMobileBack(),
      ),
      TTextMenu(
        child: Text(translate('Home')),
        onPressed: () => gFFI.inputModel.onMobileHome(),
      ),
      TTextMenu(
        child: Text(translate('Apps')),
        onPressed: () => gFFI.inputModel.onMobileApps(),
      ),
      TTextMenu(
        child: Text(translate('Volume up')),
        onPressed: () => gFFI.inputModel.onMobileVolumeUp(),
      ),
      TTextMenu(
        child: Text(translate('Volume down')),
        onPressed: () => gFFI.inputModel.onMobileVolumeDown(),
      ),
      TTextMenu(
        child: Text(translate('Power')),
        onPressed: () => gFFI.inputModel.onMobilePower(),
      ),
    ];
  }

  void showActions(String id) async {
    final media = MediaQuery.of(context);
    final isPortrait = media.orientation == Orientation.portrait;
    final x = 120.0;
    final y = isPortrait
        ? (media.size.height - _kTopBarHeight - media.padding.bottom)
        : _kTopBarHeight;
    final mobileActionMenus = _getMobileActionMenus();
    final menus = toolbarControls(context, id, gFFI);

    final List<PopupMenuEntry<int>> more = [
      ...mobileActionMenus
          .asMap()
          .entries
          .map((e) =>
              PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
          .toList(),
      if (mobileActionMenus.isNotEmpty) PopupMenuDivider(),
      ...menus
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
              child: e.value.getChild(),
              value: e.key + mobileActionMenus.length))
          .toList(),
    ];
    () async {
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: more,
        elevation: 8,
      );
      if (index != null) {
        if (index < mobileActionMenus.length) {
          mobileActionMenus[index].onPressed?.call();
        } else if (index < mobileActionMenus.length + more.length) {
          menus[index - mobileActionMenus.length].onPressed?.call();
        }
      }
    }();
  }

  void _registerMobileChatShortcut() {
    if (!isMobile) return;
    gFFI.shortcutModel.register(kShortcutActionToggleChat,
        () => onPressedTextChat(widget.id, requestSoftKeyboard: false));
  }

  onPressedTextChat(String id, {bool requestSoftKeyboard = true}) {
    if (gFFI.chatModel.chatWindowOverlayEntry == null) {
      _updateUi(() => _showEdit = false);
    }
    gFFI.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
    gFFI.chatModel.toggleChatOverlay(requestSoftKeyboard: requestSoftKeyboard);
  }

  showChatOptions(String id) async {
    onPressVoiceCall() => bind.sessionRequestVoiceCall(sessionId: sessionId);
    onPressEndVoiceCall() => bind.sessionCloseVoiceCall(sessionId: sessionId);

    makeTextMenu(String label, Widget icon, VoidCallback onPressed,
            {TextStyle? labelStyle}) =>
        TTextMenu(
          child: Text(translate(label), style: labelStyle),
          trailingIcon: Transform.scale(
            scale: (isDesktop || isWebDesktop) ? 0.8 : 1,
            child: IgnorePointer(
              child: IconButton(
                onPressed: null,
                icon: icon,
              ),
            ),
          ),
          onPressed: onPressed,
        );

    final isInVoice = [
      VoiceCallStatus.waitingForResponse,
      VoiceCallStatus.connected
    ].contains(gFFI.chatModel.voiceCallStatus.value);
    if (!isInVoice &&
        bind.mainGetBuildinOption(key: kOptionHideToolbarVoiceCall) == 'Y') {
      onPressedTextChat(id);
      return;
    }
    final menus = [
      makeTextMenu('Text chat', Icon(Icons.message, color: MyTheme.accent),
          () => onPressedTextChat(widget.id)),
      isInVoice
          ? makeTextMenu(
              'End voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter:
                    ColorFilter.mode(Colors.redAccent, BlendMode.srcIn),
              ),
              onPressEndVoiceCall,
              labelStyle: TextStyle(color: Colors.redAccent))
          : makeTextMenu(
              'Voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter: ColorFilter.mode(MyTheme.accent, BlendMode.srcIn),
              ),
              onPressVoiceCall),
    ];

    final menuItems = menus
        .asMap()
        .entries
        .map((e) => PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
        .toList();
    Future.delayed(Duration.zero, () async {
      final media = MediaQuery.of(context);
      final isPortrait = media.orientation == Orientation.portrait;
      final x = 120.0;
      final y = isPortrait
          ? (media.size.height - _kTopBarHeight - media.padding.bottom)
          : _kTopBarHeight;
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: menuItems,
        elevation: 8,
      );
      if (index != null && index < menus.length) {
        menus[index].onPressed?.call();
      }
    });
  }

  /// aka changeTouchMode
  Widget getGestureHelp(BuildContext ctx) {
    return Material(
        elevation: 6,
        color: Theme.of(ctx).bottomAppBarTheme.color ??
            Theme.of(ctx).colorScheme.surface,
        child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.45,
            ),
            child: SingleChildScrollView(
                controller: ScrollController(),
                padding: EdgeInsets.symmetric(vertical: 10),
                child: GestureHelp(
                  touchMode: gFFI.ffiModel.touchMode,
                  onTouchModeChange: (t) {
                    gFFI.ffiModel.toggleTouchMode();
                    final v = gFFI.ffiModel.touchMode ? 'Y' : 'N';
                    bind.mainSetLocalOption(key: kOptionTouchMode, value: v);
                    _updateUi();
                  },
                  virtualMouseMode: gFFI.ffiModel.virtualMouseMode,
                  inputModel: gFFI.inputModel,
                ))));
  }

  // * Currently mobile does not enable map mode
  // void changePhysicalKeyboardInputMode() async {
  //   var current = await bind.sessionGetKeyboardMode(id: widget.id) ?? "legacy";
  //   gFFI.dialogManager.show((setState, close) {
  //     void setMode(String? v) async {
  //       await bind.sessionSetKeyboardMode(id: widget.id, value: v ?? "");
  //       setState(() => current = v ?? '');
  //       Future.delayed(Duration(milliseconds: 300), close);
  //     }
  //
  //     return CustomAlertDialog(
  //         title: Text(translate('Physical Keyboard Input Mode')),
  //         content: Column(mainAxisSize: MainAxisSize.min, children: [
  //           getRadio('Legacy mode', 'legacy', current, setMode),
  //           getRadio('Map mode', 'map', current, setMode),
  //         ]));
  //   }, clickMaskDismiss: true);
  // }
}

class KeyHelpTools extends StatefulWidget {
  final bool keyboardIsVisible;
  final bool showGestureHelp;
  final bool isAtBottom;

  /// need to show by external request, etc [keyboardIsVisible] or [changeTouchMode]
  bool get requestShow => keyboardIsVisible || showGestureHelp;

  KeyHelpTools({
    required this.keyboardIsVisible,
    required this.showGestureHelp,
    this.isAtBottom = false,
  });

  @override
  State<KeyHelpTools> createState() => _KeyHelpToolsState();
}

class _KeyHelpToolsState extends State<KeyHelpTools> {
  var _more = false;
  var _fn = false;
  var _pin = false;
  final _keyboardVisibilityController = KeyboardVisibilityController();
  final _key = GlobalKey();

  InputModel get inputModel => gFFI.inputModel;

  Widget wrap(String text, void Function() onPressed,
      {bool? active, IconData? icon}) {
    return TextButton(
        style: TextButton.styleFrom(
          minimumSize: Size(0, 0),
          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 9.75),
          //adds padding inside the button
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          //limits the touch area to the button area
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5.0),
          ),
          backgroundColor: active == true ? MyTheme.accent80 : null,
        ),
        child: icon != null
            ? Icon(icon, size: 14, color: Colors.white)
            : Text(translate(text),
                style: TextStyle(color: Colors.white, fontSize: 11)),
        onPressed: onPressed);
  }

  _updateRect() {
    // When KeyHelpTools is docked at the bottom (portrait or above keyboard),
    // report Rect.zero so CanvasModel.getAdjustY() stays 0 and never shoves
    // the remote desktop downward off-screen into a black void.
    if (widget.isAtBottom) {
      gFFI.cursorModel
          .keyHelpToolsVisibilityChanged(Rect.zero, widget.keyboardIsVisible);
      return;
    }
    RenderObject? renderObject = _key.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      Offset pos = renderObject.localToGlobal(Offset.zero);
      gFFI.cursorModel.keyHelpToolsVisibilityChanged(
          Rect.fromLTWH(pos.dx, 0, size.width, size.height),
          widget.keyboardIsVisible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = HardwareKeyboard.instance;
    // Keep touch selections visible without physical modifiers opening the bar.
    final hasTouchModifier = (inputModel.ctrl && !keyboard.isControlPressed) ||
        (inputModel.alt && !keyboard.isAltPressed) ||
        (inputModel.shift && !keyboard.isShiftPressed) ||
        (inputModel.command && !keyboard.isMetaPressed);
    if (!_pin && !hasTouchModifier && !widget.requestShow) {
      gFFI.cursorModel
          .keyHelpToolsVisibilityChanged(null, widget.keyboardIsVisible);
      return Offstage();
    }
    final size = MediaQuery.of(context).size;

    final pi = gFFI.ffiModel.pi;
    final isMac = pi.platform == kPeerPlatformMacOS;
    final isWin = pi.platform == kPeerPlatformWindows;
    final isLinux = pi.platform == kPeerPlatformLinux;
    final modifiers = <Widget>[
      wrap('Ctrl ', () {
        setState(() => inputModel.ctrl = !inputModel.ctrl);
      }, active: inputModel.ctrl),
      wrap(' Alt ', () {
        setState(() => inputModel.alt = !inputModel.alt);
      }, active: inputModel.alt),
      wrap('Shift', () {
        setState(() => inputModel.shift = !inputModel.shift);
      }, active: inputModel.shift),
      wrap(isMac ? ' Cmd ' : ' Win ', () {
        setState(() => inputModel.command = !inputModel.command);
      }, active: inputModel.command),
    ];
    final keys = <Widget>[
      wrap(
          ' Fn ',
          () => setState(
                () {
                  _fn = !_fn;
                  if (_fn) {
                    _more = false;
                  }
                },
              ),
          active: _fn),
      wrap(
          '',
          () => setState(
                () => _pin = !_pin,
              ),
          active: _pin,
          icon: Icons.push_pin),
      wrap(
          ' ... ',
          () => setState(
                () {
                  _more = !_more;
                  if (_more) {
                    _fn = false;
                  }
                },
              ),
          active: _more),
    ];
    final fn = <Widget>[
      SizedBox(width: 9999),
    ];
    for (var i = 1; i <= 12; ++i) {
      final name = 'F$i';
      fn.add(wrap(name, () {
        inputModel.inputKey('VK_$name');
      }));
    }
    final more = <Widget>[
      SizedBox(width: 9999),
      wrap('Esc', () {
        inputModel.inputKey('VK_ESCAPE');
      }),
      wrap('Tab', () {
        inputModel.inputKey('VK_TAB');
      }),
      wrap('Home', () {
        inputModel.inputKey('VK_HOME');
      }),
      wrap('End', () {
        inputModel.inputKey('VK_END');
      }),
      wrap('Ins', () {
        inputModel.inputKey('VK_INSERT');
      }),
      wrap('Del', () {
        inputModel.inputKey('VK_DELETE');
      }),
      wrap('PgUp', () {
        inputModel.inputKey('VK_PRIOR');
      }),
      wrap('PgDn', () {
        inputModel.inputKey('VK_NEXT');
      }),
      // to-do: support PrtScr on Mac
      if (isWin || isLinux)
        wrap('PrtScr', () {
          inputModel.inputKey('VK_SNAPSHOT');
        }),
      if (isWin || isLinux)
        wrap('ScrollLock', () {
          inputModel.inputKey('VK_SCROLL');
        }),
      if (isWin || isLinux)
        wrap('Pause', () {
          inputModel.inputKey('VK_PAUSE');
        }),
      if (isWin || isLinux)
        // Maybe it's better to call it "Menu"
        // https://en.wikipedia.org/wiki/Menu_key
        wrap('Menu', () {
          inputModel.inputKey('Apps');
        }),
      wrap('Enter', () {
        inputModel.inputKey('VK_ENTER');
      }),
      SizedBox(width: 9999),
      wrap('', () {
        inputModel.inputKey('VK_LEFT');
      }, icon: Icons.keyboard_arrow_left),
      wrap('', () {
        inputModel.inputKey('VK_UP');
      }, icon: Icons.keyboard_arrow_up),
      wrap('', () {
        inputModel.inputKey('VK_DOWN');
      }, icon: Icons.keyboard_arrow_down),
      wrap('', () {
        inputModel.inputKey('VK_RIGHT');
      }, icon: Icons.keyboard_arrow_right),
      wrap(isMac ? 'Cmd+C' : 'Ctrl+C', () {
        sendPrompt(isMac, 'VK_C');
      }),
      wrap(isMac ? 'Cmd+V' : 'Ctrl+V', () {
        sendPrompt(isMac, 'VK_V');
      }),
      wrap(isMac ? 'Cmd+S' : 'Ctrl+S', () {
        sendPrompt(isMac, 'VK_S');
      }),
    ];
    final space = size.width > 320 ? 4.0 : 2.0;
    // 500 ms is long enough for this widget to be built!
    Future.delayed(Duration(milliseconds: 500), () {
      _updateRect();
    });
    return Container(
        key: _key,
        color: Color(0xAA000000),
        padding: const EdgeInsets.only(top: 4, bottom: 4),
        child: Wrap(
          spacing: space,
          runSpacing: space,
          children: <Widget>[SizedBox(width: 9999)] +
              modifiers +
              keys +
              (_fn ? fn : []) +
              (_more ? more : []),
        ));
  }
}

class ImagePaint extends StatelessWidget {
  final FfiModel ffiModel;
  ImagePaint({Key? key, required this.ffiModel}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<ImageModel>(context);
    final c = Provider.of<CanvasModel>(context);
    var s = c.scale;
    if (ffiModel.isPeerLinux) {
      final displays = ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        s = s / displays[0].scale;
      }
    }
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: m.image, x: c.x / s, y: (c.y + adjust) / s, scale: s),
    );
  }
}

class CursorPaint extends StatelessWidget {
  late final String id;
  CursorPaint(this.id);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);
    final s = c.scale;
    double hotx = m.hotx;
    double hoty = m.hoty;
    var image = m.image;
    if (image == null) {
      if (preDefaultCursor.image != null) {
        image = preDefaultCursor.image;
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }
    if (preForbiddenCursor.image != null &&
        !ffiModel.viewOnly &&
        !ffiModel.keyboard &&
        !ShowRemoteCursorState.find(id).value) {
      image = preForbiddenCursor.image;
      hotx = preForbiddenCursor.image!.width / 2;
      hoty = preForbiddenCursor.image!.height / 2;
    }
    if (image == null) {
      return Offstage();
    }

    final minSize = 12.0;
    double mins =
        minSize / (image.width > image.height ? image.width : image.height);
    double factor = 1.0;
    if (s < mins) {
      factor = s / mins;
    }
    final s2 = s < mins ? mins : s;
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: image,
          x: m.x * factor + c.x / s2 - hotx,
          y: m.y * factor + (c.y + adjust) / s2 - hoty,
          scale: s2),
    );
  }
}

void showOptions(
    BuildContext context, String id, OverlayDialogManager dialogManager) async {
  var displays = <Widget>[];
  final pi = gFFI.ffiModel.pi;
  final image = gFFI.ffiModel.getConnectionImageText();
  if (image != null) {
    displays.add(Padding(padding: const EdgeInsets.only(top: 8), child: image));
  }
  final privacyModeState = PrivacyModeState.find(id);
  if (pi.displays.length > 1 &&
      pi.currentDisplay != kAllDisplayValue &&
      (privacyModeState.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyModeState.value))) {
    final cur = pi.currentDisplay;
    final children = <Widget>[];
    final isDarkTheme = MyTheme.currentThemeMode() == ThemeMode.dark;
    final numColorSelected = Colors.white;
    final numColorUnselected = isDarkTheme ? Colors.grey : Colors.black87;
    // We can't use `Theme.of(context).primaryColor` here, the color is:
    // - light theme: 0xff2196f3 (Colors.blue)
    // - dark theme: 0xff212121 (the canvas color?)
    final numBgSelected =
        Theme.of(context).colorScheme.primary.withOpacity(0.6);
    for (var i = 0; i < pi.displays.length; ++i) {
      children.add(InkWell(
          onTap: () {
            if (i == cur) return;
            openMonitorInTheSameTab(i, gFFI, pi);
            gFFI.dialogManager.dismissAll();
          },
          child: Ink(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).hintColor),
                  borderRadius: BorderRadius.circular(2),
                  color: i == cur ? numBgSelected : null),
              child: Center(
                  child: Text((i + 1).toString(),
                      style: TextStyle(
                          color:
                              i == cur ? numColorSelected : numColorUnselected,
                          fontWeight: FontWeight.bold))))));
    }
    displays.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: children,
        )));
  }
  if (displays.isNotEmpty) {
    displays.add(const Divider(color: MyTheme.border));
  }

  List<TRadioMenu<String>> viewStyleRadios =
      await toolbarViewStyle(context, id, gFFI);
  List<TRadioMenu<String>> imageQualityRadios =
      await toolbarImageQuality(context, id, gFFI);
  List<TRadioMenu<String>> codecRadios = await toolbarCodec(context, id, gFFI);
  List<TToggleMenu> cursorToggles = await toolbarCursor(context, id, gFFI);
  List<TToggleMenu> displayToggles =
      await toolbarDisplayToggle(context, id, gFFI);
  if (isMobile) {
    displayToggles.insert(
        0,
        TToggleMenu(
            child: Text(translate('Lock canvas')),
            value: gFFI.canvasModel.locked,
            onChanged: (value) => gFFI.canvasModel.setLocked(value == true)));
  }

  List<TToggleMenu> privacyModeList = [];
  if ((gFFI.ffiModel.pi.features.privacyMode && gFFI.ffiModel.keyboard) ||
      privacyModeState.isNotEmpty) {
    privacyModeList = toolbarPrivacyMode(privacyModeState, context, id, gFFI);
    if (privacyModeList.length == 1) {
      displayToggles.add(privacyModeList[0]);
    }
  }

  dialogManager.show((setState, close, context) {
    var viewStyle =
        (viewStyleRadios.isNotEmpty ? viewStyleRadios[0].groupValue : '').obs;
    var imageQuality =
        (imageQualityRadios.isNotEmpty ? imageQualityRadios[0].groupValue : '')
            .obs;
    var codec = (codecRadios.isNotEmpty ? codecRadios[0].groupValue : '').obs;
    final radios = [
      for (var e in viewStyleRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            viewStyle.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) viewStyle.value = v;
                  }
                : null)),
      // Show custom scale controls when custom view style is selected
      Obx(() => viewStyle.value == kRemoteViewStyleCustom
          ? MobileCustomScaleControls(ffi: gFFI)
          : const SizedBox.shrink()),
      const Divider(color: MyTheme.border),
      for (var e in imageQualityRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            imageQuality.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) imageQuality.value = v;
                  }
                : null)),
      const Divider(color: MyTheme.border),
      for (var e in codecRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            codec.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) codec.value = v;
                  }
                : null)),
      if (codecRadios.isNotEmpty) const Divider(color: MyTheme.border),
    ];
    final rxCursorToggleValues = cursorToggles.map((e) => e.value.obs).toList();
    final cursorTogglesList = cursorToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxCursorToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxCursorToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();

    final rxToggleValues = displayToggles.map((e) => e.value.obs).toList();
    final displayTogglesList = displayToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();
    final toggles = [
      ...cursorTogglesList,
      if (cursorToggles.isNotEmpty) const Divider(color: MyTheme.border),
      ...displayTogglesList,
    ];

    Widget privacyModeWidget = Offstage();
    if (privacyModeList.length > 1) {
      privacyModeWidget = ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: Text(translate('Privacy mode')),
        onTap: () => setPrivacyModeDialog(
            dialogManager, privacyModeList, privacyModeState),
      );
    }

    var popupDialogMenus = List<Widget>.empty(growable: true);
    final resolution = getResolutionMenu(gFFI, id);
    if (resolution != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: resolution.child,
        onTap: () {
          close();
          resolution.onPressed?.call();
        },
      ));
    }
    final virtualDisplayMenu = getVirtualDisplayMenu(gFFI, id);
    if (virtualDisplayMenu != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: virtualDisplayMenu.child,
        onTap: () {
          close();
          virtualDisplayMenu.onPressed?.call();
        },
      ));
    }
    if (popupDialogMenus.isNotEmpty) {
      popupDialogMenus.add(const Divider(color: MyTheme.border));
    }

    return CustomAlertDialog(
      content: Column(
          mainAxisSize: MainAxisSize.min,
          children: displays +
              radios +
              popupDialogMenus +
              toggles +
              [privacyModeWidget]),
    );
  }, clickMaskDismiss: true, backDismiss: true).then((value) {
    _disableAndroidSoftKeyboard();
  });
}

TTextMenu? getVirtualDisplayMenu(FFI ffi, String id) {
  if (!showVirtualDisplayMenu(ffi)) {
    return null;
  }
  return TTextMenu(
    child: Text(translate("Virtual display")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = getVirtualDisplayMenuChildren(ffi, id, close);
        return CustomAlertDialog(
          title: Text(translate('Virtual display')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

TTextMenu? getResolutionMenu(FFI ffi, String id) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  final resolutions = pi.resolutions;
  final display = pi.tryGetDisplayIfNotAllDisplay(display: pi.currentDisplay);

  final visible =
      ffiModel.keyboard && (resolutions.length > 1) && display != null;
  if (!visible) return null;

  return TTextMenu(
    child: Text(translate("Resolution")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = resolutions
            .map((e) => getRadio<String>(
                  Text('${e.width}x${e.height}'),
                  '${e.width}x${e.height}',
                  '${display.width}x${display.height}',
                  (value) {
                    close();
                    bind.sessionChangeResolution(
                      sessionId: ffi.sessionId,
                      display: pi.currentDisplay,
                      width: e.width,
                      height: e.height,
                    );
                  },
                ))
            .toList();
        return CustomAlertDialog(
          title: Text(translate('Resolution')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

Future<void> sendPrompt(bool isMac, String key) async {
  final modKey = isMac ? 'Meta' : 'VK_CONTROL';
  final oldMod = isMac ? gFFI.inputModel.command : gFFI.inputModel.ctrl;
  final oldCtrl = gFFI.inputModel.ctrl;
  final oldAlt = gFFI.inputModel.alt;
  final oldShift = gFFI.inputModel.shift;
  final oldCmd = gFFI.inputModel.command;
  try {
    gFFI.inputModel.ctrl = false;
    gFFI.inputModel.alt = false;
    gFFI.inputModel.shift = false;
    gFFI.inputModel.command = false;
    if (!oldMod) {
      gFFI.inputModel.inputKey(modKey, down: true, press: false);
      await Future.delayed(const Duration(milliseconds: 25));
    }
    gFFI.inputModel.ctrl = !isMac;
    gFFI.inputModel.command = isMac;
    gFFI.inputModel.inputKey(key, down: true, press: false);
    await Future.delayed(const Duration(milliseconds: 35));
    gFFI.inputModel.inputKey(key, down: false, press: false);
    if (!oldMod) {
      await Future.delayed(const Duration(milliseconds: 25));
      gFFI.inputModel.ctrl = false;
      gFFI.inputModel.command = false;
      gFFI.inputModel.inputKey(modKey, down: false, press: false);
    }
  } finally {
    gFFI.inputModel.ctrl = oldCtrl;
    gFFI.inputModel.alt = oldAlt;
    gFFI.inputModel.shift = oldShift;
    gFFI.inputModel.command = oldCmd;
  }
}

class FABLocation extends FloatingActionButtonLocation {
  FloatingActionButtonLocation location;
  double offsetX;
  double offsetY;
  FABLocation(this.location, this.offsetX, this.offsetY);

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry scaffoldGeometry) {
    final offset = location.getOffset(scaffoldGeometry);
    return Offset(offset.dx + offsetX, offset.dy + offsetY);
  }
}

class _TapRippleData {
  final Offset position;
  final int seq;
  const _TapRippleData(this.position, this.seq);
}

enum _CropDragMode { none, newRect, move, tl, tr, bl, br }

/// WeChat-style local 60fps region screenshot overlay.
/// Drag anywhere to draw a selection box, drag corners/body to fine-tune,
/// then send the 1:1 native-resolution crop directly to PC clipboard or phone gallery.
class _RegionScreenshotOverlay extends StatefulWidget {
  final ui.Image? frozenImage;
  final double imgLeft;
  final double imgTop;
  final Rect? imageBounds;
  final double scale;
  final Future<void> Function(Rect screenRect) onSendToPc;
  final Future<void> Function(Rect screenRect) onSaveToPhone;
  final VoidCallback onCancel;

  const _RegionScreenshotOverlay({
    required this.frozenImage,
    required this.imgLeft,
    required this.imgTop,
    required this.imageBounds,
    required this.scale,
    required this.onSendToPc,
    required this.onSaveToPhone,
    required this.onCancel,
  });

  @override
  State<_RegionScreenshotOverlay> createState() =>
      _RegionScreenshotOverlayState();
}

class _RegionScreenshotOverlayState extends State<_RegionScreenshotOverlay> {
  Rect? _rect;
  _CropDragMode _dragMode = _CropDragMode.none;
  Offset _dragAnchor = Offset.zero;
  Rect _rectAtDragStart = Rect.zero;
  bool _busy = false;

  static const double _kHandleHitRadius = 24.0;
  static const double _kMinCropSize = 12.0;

  Rect _clampRectToBounds(Rect r, Size viewport) {
    final maxW = viewport.width;
    final maxH = viewport.height;
    final left = r.left.clamp(0.0, maxW);
    final top = r.top.clamp(0.0, maxH);
    final right = r.right.clamp(0.0, maxW);
    final bottom = r.bottom.clamp(0.0, maxH);
    return Rect.fromLTRB(
      left < right ? left : right,
      top < bottom ? top : bottom,
      left < right ? right : left,
      top < bottom ? bottom : top,
    );
  }

  _CropDragMode _hitTest(Offset p) {
    final r = _rect;
    if (r == null) return _CropDragMode.newRect;
    if ((p - r.topLeft).distance <= _kHandleHitRadius) return _CropDragMode.tl;
    if ((p - r.topRight).distance <= _kHandleHitRadius) return _CropDragMode.tr;
    if ((p - r.bottomLeft).distance <= _kHandleHitRadius) {
      return _CropDragMode.bl;
    }
    if ((p - r.bottomRight).distance <= _kHandleHitRadius) {
      return _CropDragMode.br;
    }
    if (r.contains(p)) return _CropDragMode.move;
    return _CropDragMode.newRect;
  }

  void _onPanStart(DragStartDetails d, Size viewport) {
    if (_busy) return;
    final p = d.localPosition;
    _dragMode = _hitTest(p);
    _dragAnchor = p;
    if (_dragMode == _CropDragMode.newRect) {
      setState(() {
        _rect = Rect.fromPoints(p, p);
      });
    } else {
      _rectAtDragStart = _rect ?? Rect.zero;
    }
  }

  void _onPanUpdate(DragUpdateDetails d, Size viewport) {
    if (_busy) return;
    final p = d.localPosition;
    final clamped = Offset(
      p.dx.clamp(0.0, viewport.width),
      p.dy.clamp(0.0, viewport.height),
    );
    setState(() {
      switch (_dragMode) {
        case _CropDragMode.newRect:
          _rect = _clampRectToBounds(
            Rect.fromPoints(_dragAnchor, clamped),
            viewport,
          );
          break;
        case _CropDragMode.move:
          final delta = clamped - _dragAnchor;
          final w = _rectAtDragStart.width;
          final h = _rectAtDragStart.height;
          final newL =
              (_rectAtDragStart.left + delta.dx).clamp(0.0, viewport.width - w);
          final newT =
              (_rectAtDragStart.top + delta.dy).clamp(0.0, viewport.height - h);
          _rect = Rect.fromLTWH(newL, newT, w, h);
          break;
        case _CropDragMode.tl:
          _rect = _clampRectToBounds(
            Rect.fromPoints(clamped, _rectAtDragStart.bottomRight),
            viewport,
          );
          break;
        case _CropDragMode.tr:
          _rect = _clampRectToBounds(
            Rect.fromPoints(
              Offset(_rectAtDragStart.left, clamped.dy),
              Offset(clamped.dx, _rectAtDragStart.bottom),
            ),
            viewport,
          );
          break;
        case _CropDragMode.bl:
          _rect = _clampRectToBounds(
            Rect.fromPoints(
              Offset(clamped.dx, _rectAtDragStart.top),
              Offset(_rectAtDragStart.right, clamped.dy),
            ),
            viewport,
          );
          break;
        case _CropDragMode.br:
          _rect = _clampRectToBounds(
            Rect.fromPoints(_rectAtDragStart.topLeft, clamped),
            viewport,
          );
          break;
        case _CropDragMode.none:
          break;
      }
    });
  }

  void _onPanEnd(DragEndDetails _) {
    _dragMode = _CropDragMode.none;
    if (_rect != null &&
        (_rect!.width < _kMinCropSize || _rect!.height < _kMinCropSize)) {
      setState(() => _rect = null);
    }
  }

  Widget _actionChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color? bg,
  }) {
    return Material(
      color: bg ?? const Color(0xE622262E),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: 16),
              const SizedBox(width: 4),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, constraints) {
      final viewport = Size(constraints.maxWidth, constraints.maxHeight);
      final r = _rect;
      final hasSelection =
          r != null && r.width >= _kMinCropSize && r.height >= _kMinCropSize;
      final s = widget.scale > 0 ? widget.scale : 1.0;
      final pcW = hasSelection ? (r.width / s).round() : 0;
      final pcH = hasSelection ? (r.height / s).round() : 0;

      // Place action bar right below selection (or above/inside if near bottom).
      double barTop = 12.0;
      if (hasSelection) {
        if (r.bottom + 54.0 <= viewport.height) {
          barTop = r.bottom + 8.0;
        } else if (r.top - 52.0 >= 44.0) {
          barTop = r.top - 48.0;
        } else {
          barTop = (viewport.height - 56.0).clamp(44.0, viewport.height);
        }
      }

      return Stack(
        fit: StackFit.expand,
        children: [
          if (widget.frozenImage != null)
            IgnorePointer(
              child: CustomPaint(
                painter: ImagePainter(
                  image: widget.frozenImage,
                  x: widget.imgLeft / s,
                  y: widget.imgTop / s,
                  scale: s,
                ),
                size: viewport,
              ),
            ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => _onPanStart(d, viewport),
            onPanUpdate: (d) => _onPanUpdate(d, viewport),
            onPanEnd: _onPanEnd,
            child: CustomPaint(
              painter: _RegionCropPainter(rect: hasSelection ? r : null),
              size: viewport,
            ),
          ),
          // Top instruction + quick full-screen / cancel bar
          Positioned(
            top: 10,
            left: 10,
            right: 10,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xCC16181D),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white24, width: 0.7),
                  ),
                  child: Text(
                    hasSelection
                        ? '已选 $pcW × $pcH px（可拖四角微调）'
                        : '拖动框选截图区域',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                if (!hasSelection && widget.imageBounds != null) ...[
                  _actionChip(
                    icon: Icons.fullscreen,
                    label: '全屏',
                    onTap: () {
                      setState(() {
                        _rect = _clampRectToBounds(
                          widget.imageBounds!,
                          viewport,
                        );
                      });
                    },
                  ),
                  const SizedBox(width: 6),
                ],
                _actionChip(
                  icon: Icons.close,
                  label: '取消',
                  onTap: widget.onCancel,
                ),
              ],
            ),
          ),
          if (hasSelection)
            Positioned(
              top: barTop,
              left: 8,
              right: 8,
              child: Center(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    _actionChip(
                      icon: Icons.content_paste_go,
                      label: '贴到电脑',
                      bg: MyTheme.accent,
                      onTap: () async {
                        setState(() => _busy = true);
                        await widget.onSendToPc(r);
                        if (mounted) setState(() => _busy = false);
                      },
                    ),
                    if (isAndroid)
                      _actionChip(
                        icon: Icons.download_rounded,
                        label: '存手机',
                        onTap: () async {
                          setState(() => _busy = true);
                          await widget.onSaveToPhone(r);
                          if (mounted) setState(() => _busy = false);
                        },
                      ),
                    _actionChip(
                      icon: Icons.close,
                      label: '取消',
                      onTap: widget.onCancel,
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    });
  }
}

class _RegionCropPainter extends CustomPainter {
  final Rect? rect;
  const _RegionCropPainter({required this.rect});

  @override
  void paint(Canvas canvas, Size size) {
    final full = Offset.zero & size;
    final veilPaint = Paint()..color = const Color(0x78000000);
    if (rect == null) {
      canvas.drawRect(full, veilPaint);
      return;
    }
    final maskPath = Path.combine(
      PathOperation.difference,
      Path()..addRect(full),
      Path()..addRect(rect!),
    );
    canvas.drawPath(maskPath, veilPaint);

    final borderPaint = Paint()
      ..color = MyTheme.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;
    canvas.drawRect(rect!, borderPaint);

    final handleFill = Paint()..color = Colors.white;
    final handleStroke = Paint()
      ..color = MyTheme.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;
    for (final corner in [
      rect!.topLeft,
      rect!.topRight,
      rect!.bottomLeft,
      rect!.bottomRight,
    ]) {
      canvas.drawCircle(corner, 5.5, handleFill);
      canvas.drawCircle(corner, 5.5, handleStroke);
    }
  }

  @override
  bool shouldRepaint(covariant _RegionCropPainter oldDelegate) =>
      oldDelegate.rect != rect;
}

class _TapRippleOverlay extends StatefulWidget {
  final Offset position;
  final VoidCallback? onFinished;

  const _TapRippleOverlay({
    super.key,
    required this.position,
    this.onFinished,
  });

  @override
  State<_TapRippleOverlay> createState() => _TapRippleOverlayState();
}

class _TapRippleOverlayState extends State<_TapRippleOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    );
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onFinished?.call();
      }
    });
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: widget.position.dx - 24.0,
      top: widget.position.dy - 24.0,
      child: IgnorePointer(
        child: SizedBox(
          width: 48.0,
          height: 48.0,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = Curves.easeOut.transform(_controller.value);
              if (t >= 1.0) return const SizedBox.shrink();
              final size = 10.0 + t * 34.0;
              final opacity = (1.0 - t) * 0.85;
              return Center(
                child: Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withOpacity(opacity),
                      width: 1.8,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
