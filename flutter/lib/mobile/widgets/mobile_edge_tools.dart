import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

enum ShortcutPreset { office, code }

/// ToDesk-style translucent side rails for mobile remote control:
/// - Left edge (flush): collapsible shortcut keys with switchable presets (办公 / Code).
/// - Right edge (flush): collapsible smooth scroll buttons / wheel track + Keyboard & App Switcher;
///   tapping App Switcher swaps the right rail to icon-based app switching controls and back.
///
/// Placed outside [RawTouchGestureDetectorRegion] so touches here never leak
/// as unintended mouse clicks or pans onto the remote canvas.
class MobileEdgeTools extends StatefulWidget {
  final FFI ffi;
  final bool visible;
  final bool isPortrait;
  final bool keyboardIsVisible;
  final bool leftExpanded;
  final ValueChanged<bool> onLeftExpandedChanged;
  final bool rightExpanded;
  final ValueChanged<bool> onRightExpandedChanged;
  final bool showAppSwitcher;
  final VoidCallback onToggleAppSwitcher;
  final VoidCallback onOpenKeyboard;
  final VoidCallback onPastePhoneClipboard;
  final VoidCallback onPastePhoneImage;

  const MobileEdgeTools({
    super.key,
    required this.ffi,
    required this.visible,
    this.isPortrait = false,
    required this.keyboardIsVisible,
    required this.leftExpanded,
    required this.onLeftExpandedChanged,
    required this.rightExpanded,
    required this.onRightExpandedChanged,
    required this.showAppSwitcher,
    required this.onToggleAppSwitcher,
    required this.onOpenKeyboard,
    required this.onPastePhoneClipboard,
    required this.onPastePhoneImage,
  });

  @override
  State<MobileEdgeTools> createState() => _MobileEdgeToolsState();
}

class _MobileEdgeToolsState extends State<MobileEdgeTools> {
  static ShortcutPreset _lastPreset = ShortcutPreset.office;

  ShortcutPreset _preset = _lastPreset;

  Timer? _scrollRepeatTimer;
  Timer? _backspaceDelayTimer;
  Timer? _backspaceRepeatTimer;
  Future<void> _comboChain = Future<void>.value();
  int _wheelEdgeHoldDir = 0;
  double _wheelAccum = 0.0;
  double _wheelIndicatorOffset = 0.0;
  bool _wheelDragging = false;
  bool _rightQuickKeysOpen = false;
  bool _backspacePressed = false;

  static const double _kRailWidth = 46.0;
  static const double _kRightRailWidth = 42.0;
  static const double _kWheelStepPx = 10.0;
  static const Duration _kRepeatDelay = Duration(milliseconds: 65);
  static const Color _kPanelBg = Color(0xAD16181D);
  static const Color _kBorderColor = Color(0x40FFFFFF);

  InputModel get _input => widget.ffi.inputModel;

  @override
  void dispose() {
    _stopScrollRepeat();
    _stopBackspaceRepeat();
    super.dispose();
  }

  void _startBackspaceRepeat() {
    _stopBackspaceRepeat();
    _stopScrollRepeat();
    _sendKey('VK_BACK');
    if (mounted) {
      setState(() => _backspacePressed = true);
    }
    _backspaceDelayTimer = Timer(const Duration(milliseconds: 360), () {
      if (!mounted) return;
      _backspaceRepeatTimer =
          Timer.periodic(const Duration(milliseconds: 55), (_) {
        if (!mounted) {
          _stopBackspaceRepeat();
          return;
        }
        _input.inputKey('VK_BACK');
      });
    });
  }

  void _stopBackspaceRepeat() {
    _backspaceDelayTimer?.cancel();
    _backspaceDelayTimer = null;
    _backspaceRepeatTimer?.cancel();
    _backspaceRepeatTimer = null;
    if (_backspacePressed && mounted) {
      setState(() => _backspacePressed = false);
    } else {
      _backspacePressed = false;
    }
  }

  void _startScrollRepeat(int dir) {
    if (_wheelEdgeHoldDir == dir && _scrollRepeatTimer != null) return;
    _stopScrollRepeat();
    _wheelEdgeHoldDir = dir;
    _input.scroll(dir);
    HapticFeedback.selectionClick();
    _scrollRepeatTimer = Timer.periodic(_kRepeatDelay, (_) {
      if (!mounted) {
        _stopScrollRepeat();
        return;
      }
      _input.scroll(dir);
    });
  }

  void _stopScrollRepeat() {
    _scrollRepeatTimer?.cancel();
    _scrollRepeatTimer = null;
    _wheelEdgeHoldDir = 0;
  }

  void _sendCombo({
    bool ctrl = false,
    bool alt = false,
    bool shift = false,
    bool command = false,
    required String key,
  }) {
    HapticFeedback.lightImpact();
    // Serialize combo shortcuts with explicit modifier down -> key down ->
    // key up -> modifier up timing. Single-packet `press: true` causes Windows
    // legacy_keyboard_mode to release Ctrl 0ms after key down, which makes
    // Ctrl+C / Ctrl+V randomly fail in Electron/Chrome/WeChat apps.
    _comboChain = _comboChain.then((_) async {
      if (!mounted) return;
      final oldCtrl = _input.ctrl;
      final oldAlt = _input.alt;
      final oldShift = _input.shift;
      final oldCmd = _input.command;
      final pressedMods = <String>[];
      try {
        // Start from currently latched modifiers, then incrementally press any
        // new modifiers while declaring only the already-held modifiers so
        // Windows sync_modifiers never releases an earlier modifier in a
        // multi-modifier chord (e.g. Ctrl+Shift+Esc).
        _input.ctrl = oldCtrl;
        _input.alt = oldAlt;
        _input.shift = oldShift;
        _input.command = oldCmd;

        if (ctrl && !oldCtrl) {
          _input.inputKey('VK_CONTROL', down: true, press: false);
          _input.ctrl = true;
          pressedMods.add('VK_CONTROL');
        }
        if (alt && !oldAlt) {
          _input.inputKey('VK_MENU', down: true, press: false);
          _input.alt = true;
          pressedMods.add('VK_MENU');
        }
        if (shift && !oldShift) {
          _input.inputKey('VK_SHIFT', down: true, press: false);
          _input.shift = true;
          pressedMods.add('VK_SHIFT');
        }
        if (command && !oldCmd) {
          _input.inputKey('Meta', down: true, press: false);
          _input.command = true;
          pressedMods.add('Meta');
        }

        if (pressedMods.isNotEmpty) {
          await Future.delayed(const Duration(milliseconds: 25));
          if (!mounted) return;
        }

        _input.ctrl = ctrl;
        _input.alt = alt;
        _input.shift = shift;
        _input.command = command;
        _input.inputKey(key, down: true, press: false);
        await Future.delayed(const Duration(milliseconds: 35));
        if (!mounted) return;
        _input.inputKey(key, down: false, press: false);

        if (pressedMods.isNotEmpty) {
          await Future.delayed(const Duration(milliseconds: 25));
          _input.ctrl = false;
          _input.alt = false;
          _input.shift = false;
          _input.command = false;
          for (final mod in pressedMods.reversed) {
            _input.inputKey(mod, down: false, press: false);
          }
        }
      } finally {
        _input.ctrl = oldCtrl;
        _input.alt = oldAlt;
        _input.shift = oldShift;
        _input.command = oldCmd;
      }
    }).catchError((_) {});
  }

  void _sendKey(String key) {
    _input.inputKey(key);
    HapticFeedback.lightImpact();
  }

  void _switchPreset(ShortcutPreset preset) {
    if (_preset == preset) return;
    HapticFeedback.selectionClick();
    setState(() {
      _preset = preset;
      _lastPreset = preset;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ffiModel = widget.ffi.ffiModel;
    final pi = ffiModel.pi;

    if (!widget.visible ||
        pi.displays.isEmpty ||
        ffiModel.viewOnly ||
        !ffiModel.keyboard ||
        ffiModel.isPeerAndroid ||
        widget.keyboardIsVisible) {
      _stopScrollRepeat();
      _stopBackspaceRepeat();
      _rightQuickKeysOpen = false;
      return const SizedBox.shrink();
    }

    final size = MediaQuery.of(context).size;
    final maxRailHeight = (size.height - 52.0).clamp(120.0, size.height);
    final showRightPanel = widget.showAppSwitcher || widget.rightExpanded;
    if (widget.showAppSwitcher || !widget.rightExpanded) {
      _rightQuickKeysOpen = false;
    }

    return Stack(
      children: [
        // Left edge flush to screen border
        Align(
          alignment: Alignment.centerLeft,
          child: widget.leftExpanded
              ? _buildLeftRail(maxRailHeight)
              : _buildEdgeHandle(
                  icon: Icons.keyboard_alt_outlined,
                  tooltip: '快捷键',
                  onTap: () => widget.onLeftExpandedChanged(true),
                  isLeft: true,
                ),
        ),
        // Right edge flush to screen border (with optional left-side quick-key flyout).
        // In portrait mode, shift the right rail downward by ~1 cm for thumb ergonomics.
        Align(
          alignment: widget.isPortrait
              ? const Alignment(1.0, 0.30)
              : Alignment.centerRight,
          child: showRightPanel
              ? (widget.showAppSwitcher
                  ? _buildAppSwitcherRail(maxRailHeight)
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (_rightQuickKeysOpen)
                          Padding(
                            padding: const EdgeInsets.only(right: 6.0),
                            child: _buildRightQuickKeysFlyout(maxRailHeight),
                          ),
                        _buildRightRail(maxRailHeight),
                      ],
                    ))
              : _buildEdgeHandle(
                  icon: Icons.swap_vert,
                  tooltip: '滚轮',
                  onTap: () => widget.onRightExpandedChanged(true),
                  isLeft: false,
                ),
        ),
      ],
    );
  }

  Widget _buildEdgeHandle({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    required bool isLeft,
  }) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Tooltip(
        message: tooltip,
        child: Container(
          width: 22.0,
          height: 46.0,
          decoration: BoxDecoration(
            color: _kPanelBg,
            borderRadius: BorderRadius.horizontal(
              left: isLeft ? Radius.zero : const Radius.circular(11),
              right: isLeft ? const Radius.circular(11) : Radius.zero,
            ),
            border: Border(
              top: const BorderSide(color: _kBorderColor, width: 0.8),
              bottom: const BorderSide(color: _kBorderColor, width: 0.8),
              left: isLeft
                  ? BorderSide.none
                  : const BorderSide(color: _kBorderColor, width: 0.8),
              right: isLeft
                  ? const BorderSide(color: _kBorderColor, width: 0.8)
                  : BorderSide.none,
            ),
          ),
          child: Icon(icon, color: Colors.white.withOpacity(0.92), size: 15.0),
        ),
      ),
    );
  }

  Widget _buildRailContainer({
    required Widget child,
    required double maxHeight,
    required bool isLeft,
    double width = _kRailWidth,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: width,
        maxHeight: maxHeight,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: _kPanelBg,
          borderRadius: BorderRadius.horizontal(
            left: isLeft ? Radius.zero : const Radius.circular(11.0),
            right: isLeft ? const Radius.circular(11.0) : Radius.zero,
          ),
          border: Border(
            top: const BorderSide(color: _kBorderColor, width: 0.8),
            bottom: const BorderSide(color: _kBorderColor, width: 0.8),
            left: isLeft
                ? BorderSide.none
                : const BorderSide(color: _kBorderColor, width: 0.8),
            right: isLeft
                ? const BorderSide(color: _kBorderColor, width: 0.8)
                : BorderSide.none,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: ClipRRect(
            borderRadius: BorderRadius.horizontal(
              left: isLeft ? Radius.zero : const Radius.circular(11.0),
              right: isLeft ? const Radius.circular(11.0) : Radius.zero,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 3.0),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyButton({
    required String label,
    required VoidCallback onTap,
    bool active = false,
    double width = _kRailWidth - 6.0,
    double height = 27.0,
    Color? accentBg,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.8),
      child: InkWell(
        borderRadius: BorderRadius.circular(6.0),
        onTap: onTap,
        child: Container(
          width: width,
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? (accentBg ?? MyTheme.accent80)
                : Colors.white.withOpacity(0.08),
            borderRadius: BorderRadius.circular(6.0),
            border: Border.all(
              color: active ? (accentBg ?? MyTheme.accent) : Colors.white12,
              width: 0.7,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2.0),
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10.0,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIconActionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    double width = _kRightRailWidth - 6.0,
    double height = 32.0,
    bool active = false,
    Color? accentBg,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(7.0),
          onTap: () {
            _stopScrollRepeat();
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            width: width,
            height: height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active
                  ? (accentBg ?? MyTheme.accent80)
                  : Colors.white.withOpacity(0.10),
              borderRadius: BorderRadius.circular(7.0),
              border: Border.all(
                color: active ? (accentBg ?? MyTheme.accent) : Colors.white12,
                width: 0.7,
              ),
            ),
            child: Icon(icon, color: Colors.white, size: 18.0),
          ),
        ),
      ),
    );
  }

  Widget _buildCollapseButton({
    required IconData icon,
    required VoidCallback onTap,
    double width = _kRailWidth - 6.0,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(6.0),
      onTap: () {
        _stopScrollRepeat();
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        width: width,
        height: 21.0,
        alignment: Alignment.center,
        child: Icon(icon, color: Colors.white70, size: 15.0),
      ),
    );
  }

  Widget _buildPresetToggle() {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2.0),
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        color: Colors.black26,
        borderRadius: BorderRadius.circular(7.0),
        border: Border.all(color: Colors.white12, width: 0.6),
      ),
      child: Column(
        children: [
          _buildPresetChip('办公', ShortcutPreset.office),
          const SizedBox(height: 1.5),
          _buildPresetChip('Code', ShortcutPreset.code),
        ],
      ),
    );
  }

  Widget _buildPresetChip(String label, ShortcutPreset preset) {
    final selected = _preset == preset;
    return InkWell(
      borderRadius: BorderRadius.circular(5.5),
      onTap: () => _switchPreset(preset),
      child: Container(
        width: _kRailWidth - 11.0,
        height: 20.0,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? MyTheme.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(5.5),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : Colors.white60,
            fontSize: 9.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _buildModifierButtons(bool isMac) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildKeyButton(
          label: 'Ctrl',
          active: _input.ctrl,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _input.ctrl = !_input.ctrl);
          },
        ),
        _buildKeyButton(
          label: 'Alt',
          active: _input.alt,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _input.alt = !_input.alt);
          },
        ),
        _buildKeyButton(
          label: 'Shift',
          active: _input.shift,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _input.shift = !_input.shift);
          },
        ),
        _buildKeyButton(
          label: isMac ? 'Cmd' : 'Win',
          active: _input.command,
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _input.command = !_input.command);
          },
        ),
      ],
    );
  }

  List<Widget> _buildOfficeKeys(bool isMac, bool isWin) {
    return [
      _buildKeyButton(label: 'Esc', onTap: () => _sendKey('VK_ESCAPE')),
      _buildKeyButton(label: 'Tab', onTap: () => _sendKey('VK_TAB')),
      const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
      _buildKeyButton(
        label: isMac ? '⌘X' : '^X',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_X'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘Z' : '^Z',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_Z'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘A' : '^A',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_A'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘S' : '^S',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_S'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘F' : '^F',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_F'),
      ),
      if (isWin)
        _buildKeyButton(
          label: '桌面',
          onTap: () => _sendCombo(command: true, key: 'VK_D'),
        ),
      _buildKeyButton(
        label: isMac ? '⌘Tab' : 'AltTab',
        onTap: () => _sendCombo(alt: !isMac, command: isMac, key: 'VK_TAB'),
      ),
      if (isWin)
        _buildKeyButton(
          label: '任务',
          onTap: () => _sendCombo(ctrl: true, shift: true, key: 'VK_ESCAPE'),
        ),
    ];
  }

  List<Widget> _buildCodeKeys(bool isMac) {
    return [
      _buildKeyButton(label: 'Esc', onTap: () => _sendKey('VK_ESCAPE')),
      _buildKeyButton(label: 'Tab', onTap: () => _sendKey('VK_TAB')),
      _buildKeyButton(label: 'Home', onTap: () => _sendKey('VK_HOME')),
      _buildKeyButton(label: 'End', onTap: () => _sendKey('VK_END')),
      _buildKeyButton(label: '↑', onTap: () => _sendKey('VK_UP')),
      _buildKeyButton(label: '↓', onTap: () => _sendKey('VK_DOWN')),
      _buildKeyButton(label: '←', onTap: () => _sendKey('VK_LEFT')),
      _buildKeyButton(label: '→', onTap: () => _sendKey('VK_RIGHT')),
      const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
      _buildKeyButton(
        label: isMac ? '⌘S' : '^S',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_S'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘Z' : '^Z',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_Z'),
      ),
      _buildKeyButton(
        label: '^/',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_SLASH'),
      ),
      _buildKeyButton(
        label: '^P',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_P'),
      ),
      _buildKeyButton(
        label: '^+P',
        onTap: () => _sendCombo(
            ctrl: !isMac, command: isMac, shift: true, key: 'VK_P'),
      ),
      _buildKeyButton(
        label: '终端',
        onTap: () => _sendCombo(ctrl: true, key: '`'),
      ),
      _buildKeyButton(label: 'F5', onTap: () => _sendKey('VK_F5')),
      _buildKeyButton(label: 'F12', onTap: () => _sendKey('VK_F12')),
    ];
  }

  Widget _buildLeftRail(double maxHeight) {
    final platform = widget.ffi.ffiModel.pi.platform;
    final isMac = platform == kPeerPlatformMacOS;
    final isWin = platform == kPeerPlatformWindows;

    return _buildRailContainer(
      maxHeight: maxHeight,
      isLeft: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCollapseButton(
            icon: Icons.chevron_left,
            onTap: () => widget.onLeftExpandedChanged(false),
          ),
          _buildPresetToggle(),
          const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
          _buildKeyButton(
            label: '手机贴',
            active: true,
            onTap: widget.onPastePhoneClipboard,
          ),
          _buildKeyButton(
            label: '贴图',
            active: true,
            onTap: widget.onPastePhoneImage,
          ),
          const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
          _buildModifierButtons(isMac),
          const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
          ...(_preset == ShortcutPreset.office
              ? _buildOfficeKeys(isMac, isWin)
              : _buildCodeKeys(isMac)),
        ],
      ),
    );
  }

  /// Real remote Windows taskbar app icons + fallback switcher replacing the right scroll rail.
  /// The Return button is pinned at the top outside the scrollable icon list so
  /// you never have to scroll to the bottom to return to the scroll rail.
  Widget _buildAppSwitcherRail(double maxHeight) {
    final platform = widget.ffi.ffiModel.pi.platform;
    final isMac = platform == kPeerPlatformMacOS;
    final isWin = platform == kPeerPlatformWindows;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: _kRightRailWidth,
        maxHeight: maxHeight,
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: _kPanelBg,
          borderRadius: BorderRadius.horizontal(
            left: Radius.circular(11.0),
            right: Radius.zero,
          ),
          border: Border(
            top: BorderSide(color: _kBorderColor, width: 0.8),
            bottom: BorderSide(color: _kBorderColor, width: 0.8),
            left: BorderSide(color: _kBorderColor, width: 0.8),
            right: BorderSide.none,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: ClipRRect(
            borderRadius: const BorderRadius.horizontal(
              left: Radius.circular(11.0),
              right: Radius.zero,
            ),
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(vertical: 4.0, horizontal: 3.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Pinned at the very top: return to scroll rail immediately.
                  _buildIconActionButton(
                    icon: Icons.keyboard_return_rounded,
                    tooltip: '返回滚轮',
                    active: true,
                    height: 28.0,
                    onTap: widget.onToggleAppSwitcher,
                  ),
                  _buildIconActionButton(
                    icon: Icons.refresh_rounded,
                    tooltip: '刷新应用列表',
                    height: 26.0,
                    onTap: () => bind.sessionListTaskbarApps(
                        sessionId: widget.ffi.sessionId),
                  ),
                  const Divider(
                      color: Colors.white24, height: 5.0, thickness: 0.5),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Obx(() {
                        final apps = widget.ffi.ffiModel.taskbarApps;
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (apps.isNotEmpty) ...[
                              for (final app in apps)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 2.0),
                                  child: Tooltip(
                                    message: app.title,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(7.0),
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        bind.sessionActivateTaskbarApp(
                                          sessionId: widget.ffi.sessionId,
                                          hwnd: app.hwnd,
                                        );
                                      },
                                      child: Container(
                                        width: _kRightRailWidth - 6.0,
                                        height: 32.0,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: Colors.white.withOpacity(0.10),
                                          borderRadius:
                                              BorderRadius.circular(7.0),
                                          border: Border.all(
                                              color: Colors.white12,
                                              width: 0.7),
                                        ),
                                        child: app.iconBytes != null
                                            ? Image.memory(
                                                app.iconBytes!,
                                                width: 22.0,
                                                height: 22.0,
                                                fit: BoxFit.contain,
                                                gaplessPlayback: true,
                                                errorBuilder: (_, __, ___) =>
                                                    const Icon(
                                                  Icons.window_rounded,
                                                  color: Colors.white,
                                                  size: 18.0,
                                                ),
                                              )
                                            : const Icon(
                                                Icons.window_rounded,
                                                color: Colors.white,
                                                size: 18.0,
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                            ] else ...[
                              // Graceful fallback when peer is non-Windows or stock RustDesk.
                              _buildIconActionButton(
                                icon: Icons.grid_view_rounded,
                                tooltip: '任务视图',
                                active: true,
                                onTap: () => isMac
                                    ? _sendCombo(ctrl: true, key: 'VK_UP')
                                    : _sendCombo(command: true, key: 'VK_TAB'),
                              ),
                              _buildIconActionButton(
                                icon: Icons.skip_previous_rounded,
                                tooltip: '上一个应用',
                                onTap: () => _sendCombo(
                                    alt: !isMac,
                                    command: isMac,
                                    shift: true,
                                    key: 'VK_TAB'),
                              ),
                              _buildIconActionButton(
                                icon: Icons.skip_next_rounded,
                                tooltip: '下一个应用',
                                onTap: () => _sendCombo(
                                    alt: !isMac,
                                    command: isMac,
                                    key: 'VK_TAB'),
                              ),
                              if (isWin) ...[
                                _buildIconActionButton(
                                  icon: Icons.desktop_windows_rounded,
                                  tooltip: '显示桌面',
                                  onTap: () =>
                                      _sendCombo(command: true, key: 'VK_D'),
                                ),
                                _buildIconActionButton(
                                  icon: Icons.monitor_heart_outlined,
                                  tooltip: '任务管理器',
                                  onTap: () => _sendCombo(
                                      ctrl: true,
                                      shift: true,
                                      key: 'VK_ESCAPE'),
                                ),
                              ],
                            ],
                            const Divider(
                                color: Colors.white24,
                                height: 6.0,
                                thickness: 0.5),
                            _buildIconActionButton(
                              icon: Icons.close_rounded,
                              tooltip: isMac ? '退出应用' : '关闭当前窗口',
                              active: true,
                              accentBg: const Color(0xB3D94646),
                              height: 28.0,
                              onTap: () => isMac
                                  ? _sendCombo(command: true, key: 'VK_Q')
                                  : _sendCombo(alt: true, key: 'VK_F4'),
                            ),
                          ],
                        );
                      }),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWheelTrack() {
    const double trackHeight = 142.0;
    const double thumbHeight = 32.0;
    const double maxOffset = (trackHeight - thumbHeight) / 2.0;
    const double edgeHoldThreshold = maxOffset * 0.72;

    void resetWheel() {
      _stopScrollRepeat();
      _wheelAccum = 0.0;
      if (mounted) {
        setState(() {
          _wheelDragging = false;
          _wheelIndicatorOffset = 0.0;
        });
      }
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (_) {
        _stopScrollRepeat();
        _wheelAccum = 0.0;
        HapticFeedback.selectionClick();
        setState(() => _wheelDragging = true);
      },
      onVerticalDragUpdate: (details) {
        final dy = details.delta.dy;
        final nextOffset =
            (_wheelIndicatorOffset + dy * 0.85).clamp(-maxOffset, maxOffset);
        setState(() {
          _wheelIndicatorOffset = nextOffset;
        });
        // Holding at the top/bottom end continuously scrolls up/down.
        if (nextOffset <= -edgeHoldThreshold) {
          _wheelAccum = 0.0;
          _startScrollRepeat(1);
          return;
        } else if (nextOffset >= edgeHoldThreshold) {
          _wheelAccum = 0.0;
          _startScrollRepeat(-1);
          return;
        }
        if (_wheelEdgeHoldDir != 0) {
          _stopScrollRepeat();
        }
        _wheelAccum += dy;
        while (_wheelAccum.abs() >= _kWheelStepPx) {
          final stepDir = _wheelAccum < 0 ? 1 : -1;
          _input.scroll(stepDir);
          _wheelAccum += _wheelAccum < 0 ? _kWheelStepPx : -_kWheelStepPx;
        }
      },
      onVerticalDragEnd: (_) => resetWheel(),
      onVerticalDragCancel: resetWheel,
      child: Container(
        width: _kRightRailWidth - 6.0,
        height: trackHeight,
        margin: const EdgeInsets.symmetric(vertical: 4.0),
        decoration: BoxDecoration(
          color: _wheelDragging
              ? MyTheme.accent.withOpacity(0.22)
              : Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(10.0),
          border: Border.all(
            color: _wheelDragging ? MyTheme.accent : Colors.white24,
            width: 0.8,
          ),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: 4.0,
              child: Icon(
                Icons.keyboard_arrow_up,
                size: 16.0,
                color: _wheelEdgeHoldDir == 1 ? MyTheme.accent : Colors.white54,
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(
                5,
                (_) => Container(
                  width: 14.0,
                  height: 1.0,
                  margin: const EdgeInsets.symmetric(vertical: 7.0),
                  color: Colors.white24,
                ),
              ),
            ),
            Positioned(
              bottom: 4.0,
              child: Icon(
                Icons.keyboard_arrow_down,
                size: 16.0,
                color:
                    _wheelEdgeHoldDir == -1 ? MyTheme.accent : Colors.white54,
              ),
            ),
            Transform.translate(
              offset: Offset(0, _wheelIndicatorOffset),
              child: Container(
                width: 24.0,
                height: thumbHeight,
                decoration: BoxDecoration(
                  color: _wheelEdgeHoldDir != 0
                      ? MyTheme.accent
                      : (_wheelDragging
                          ? MyTheme.accent.withOpacity(0.85)
                          : Colors.white.withOpacity(0.32)),
                  borderRadius: BorderRadius.circular(7.0),
                ),
                child: const Icon(
                  Icons.drag_handle,
                  size: 16.0,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRightQuickKeysFlyout(double maxHeight) {
    final isMac = widget.ffi.ffiModel.pi.platform == kPeerPlatformMacOS;
    const double flyoutWidth = 50.0;
    const double btnWidth = flyoutWidth - 8.0;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: flyoutWidth,
        maxHeight: maxHeight,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: _kPanelBg,
          borderRadius: BorderRadius.circular(11.0),
          border: Border.all(color: _kBorderColor, width: 0.8),
          boxShadow: const [
            BoxShadow(
              color: Color(0x55000000),
              blurRadius: 8.0,
              offset: Offset(-2, 2),
            ),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(11.0),
            child: SingleChildScrollView(
              padding:
                  const EdgeInsets.symmetric(vertical: 4.0, horizontal: 4.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildCollapseButton(
                    icon: Icons.close,
                    width: btnWidth,
                    onTap: () => setState(() => _rightQuickKeysOpen = false),
                  ),
                  const Divider(
                      color: Colors.white24, height: 5.0, thickness: 0.5),
                  _buildKeyButton(
                    label: '全选',
                    width: btnWidth,
                    height: 28.0,
                    onTap: () => _sendCombo(
                        ctrl: !isMac, command: isMac, key: 'VK_A'),
                  ),
                  _buildKeyButton(
                    label: '复制',
                    width: btnWidth,
                    height: 28.0,
                    onTap: () => _sendCombo(
                        ctrl: !isMac, command: isMac, key: 'VK_C'),
                  ),
                  _buildKeyButton(
                    label: '粘贴',
                    width: btnWidth,
                    height: 28.0,
                    onTap: () => _sendCombo(
                        ctrl: !isMac, command: isMac, key: 'VK_V'),
                  ),
                  _buildKeyButton(
                    label: '删除',
                    width: btnWidth,
                    height: 28.0,
                    onTap: () => _sendKey('VK_DELETE'),
                  ),
                  _buildKeyButton(
                    label: '回车',
                    width: btnWidth,
                    height: 28.0,
                    onTap: () => _sendKey('VK_ENTER'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBackspaceButton() {
    const double btnWidth = _kRightRailWidth - 6.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Tooltip(
        message: '退格（可长按连删）',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _startBackspaceRepeat(),
          onTapUp: (_) => _stopBackspaceRepeat(),
          onTapCancel: _stopBackspaceRepeat,
          child: Container(
            width: btnWidth,
            height: 30.0,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _backspacePressed
                  ? MyTheme.accent80
                  : Colors.white.withOpacity(0.10),
              borderRadius: BorderRadius.circular(7.0),
              border: Border.all(
                color: _backspacePressed ? MyTheme.accent : Colors.white12,
                width: 0.7,
              ),
            ),
            child: const Icon(
              Icons.backspace_outlined,
              color: Colors.white,
              size: 16.0,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRightRail(double maxHeight) {
    const double btnWidth = _kRightRailWidth - 6.0;
    final collapseBtn = _buildCollapseButton(
      icon: Icons.chevron_right,
      width: btnWidth,
      onTap: () {
        setState(() => _rightQuickKeysOpen = false);
        widget.onRightExpandedChanged(false);
      },
    );
    final appSwitcherBtn = _buildIconActionButton(
      icon: Icons.apps_rounded,
      tooltip: '显示应用',
      active: widget.showAppSwitcher,
      onTap: widget.onToggleAppSwitcher,
    );
    final quickKeysBtn = _buildKeyButton(
      label: '快捷',
      width: btnWidth,
      height: 30.0,
      active: _rightQuickKeysOpen,
      onTap: () {
        _stopScrollRepeat();
        HapticFeedback.selectionClick();
        setState(() => _rightQuickKeysOpen = !_rightQuickKeysOpen);
      },
    );
    final backspaceBtn = _buildBackspaceButton();
    final keyboardBtn = _buildIconActionButton(
      icon: Icons.keyboard_alt_outlined,
      tooltip: '调用键盘',
      onTap: widget.onOpenKeyboard,
    );
    final wheelTrack = _buildWheelTrack();
    const divider = Divider(color: Colors.white24, height: 6.0, thickness: 0.5);

    // Backspace is exposed directly on the outer right rail (with hold-to-repeat).
    // In portrait mode, Keyboard sits at the very bottom below the scroll wheel.
    final List<Widget> items = widget.isPortrait
        ? [
            collapseBtn,
            divider,
            appSwitcherBtn,
            quickKeysBtn,
            backspaceBtn,
            divider,
            wheelTrack,
            divider,
            keyboardBtn,
          ]
        : [
            collapseBtn,
            divider,
            appSwitcherBtn,
            divider,
            wheelTrack,
            divider,
            quickKeysBtn,
            backspaceBtn,
            keyboardBtn,
          ];

    return _buildRailContainer(
      maxHeight: maxHeight,
      isLeft: false,
      width: _kRightRailWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: items,
      ),
    );
  }
}
