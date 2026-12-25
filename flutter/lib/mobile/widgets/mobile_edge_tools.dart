import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';

enum ShortcutPreset { office, code }

/// ToDesk-style translucent side rails for mobile remote control:
/// - Left edge: collapsible shortcut keys with switchable presets (办公 / Code)
///   and a temporary App Switcher panel controlled from the top menu bar.
/// - Right edge: collapsible smooth scroll buttons / wheel track + quick mouse clicks.
///
/// Placed outside [RawTouchGestureDetectorRegion] so touches here never leak
/// as unintended mouse clicks or pans onto the remote canvas.
class MobileEdgeTools extends StatefulWidget {
  final FFI ffi;
  final bool keyboardIsVisible;
  final bool leftExpanded;
  final ValueChanged<bool> onLeftExpandedChanged;
  final bool showAppSwitcher;
  final VoidCallback onCloseAppSwitcher;

  const MobileEdgeTools({
    super.key,
    required this.ffi,
    required this.keyboardIsVisible,
    required this.leftExpanded,
    required this.onLeftExpandedChanged,
    required this.showAppSwitcher,
    required this.onCloseAppSwitcher,
  });

  @override
  State<MobileEdgeTools> createState() => _MobileEdgeToolsState();
}

class _MobileEdgeToolsState extends State<MobileEdgeTools> {
  static ShortcutPreset _lastPreset = ShortcutPreset.office;

  bool _rightExpanded = true;
  ShortcutPreset _preset = _lastPreset;

  Timer? _scrollRepeatTimer;
  double _wheelAccum = 0.0;
  double _wheelIndicatorOffset = 0.0;
  bool _wheelDragging = false;

  static const double _kRailWidth = 48.0;
  static const double _kRightRailWidth = 42.0;
  static const double _kWheelStepPx = 10.0;
  static const Duration _kRepeatDelay = Duration(milliseconds: 65);
  static const Color _kPanelBg = Color(0xAD16181D);
  static const Color _kBorderColor = Color(0x40FFFFFF);

  InputModel get _input => widget.ffi.inputModel;

  @override
  void dispose() {
    _stopScrollRepeat();
    super.dispose();
  }

  void _startScrollRepeat(int dir) {
    _stopScrollRepeat();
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
  }

  void _sendCombo({
    bool ctrl = false,
    bool alt = false,
    bool shift = false,
    bool command = false,
    required String key,
  }) {
    final oldCtrl = _input.ctrl;
    final oldAlt = _input.alt;
    final oldShift = _input.shift;
    final oldCmd = _input.command;
    _input.ctrl = ctrl;
    _input.alt = alt;
    _input.shift = shift;
    _input.command = command;
    _input.inputKey(key);
    _input.ctrl = oldCtrl;
    _input.alt = oldAlt;
    _input.shift = oldShift;
    _input.command = oldCmd;
    HapticFeedback.lightImpact();
  }

  void _sendKey(String key) {
    _input.inputKey(key);
    HapticFeedback.lightImpact();
  }

  void _tapMouse(MouseButtons button) {
    _input.tap(button);
    HapticFeedback.selectionClick();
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

    if (pi.displays.isEmpty ||
        ffiModel.viewOnly ||
        !ffiModel.keyboard ||
        ffiModel.isPeerAndroid ||
        widget.keyboardIsVisible) {
      _stopScrollRepeat();
      return const SizedBox.shrink();
    }

    final size = MediaQuery.of(context).size;
    final maxRailHeight = (size.height - 64.0).clamp(120.0, size.height);

    final showLeftPanel = widget.showAppSwitcher || widget.leftExpanded;

    return Stack(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 4.0),
            child: showLeftPanel
                ? (widget.showAppSwitcher
                    ? _buildAppSwitcherRail(maxRailHeight)
                    : _buildLeftRail(maxRailHeight))
                : _buildEdgeHandle(
                    icon: Icons.keyboard_alt_outlined,
                    tooltip: '快捷键',
                    onTap: () => widget.onLeftExpandedChanged(true),
                    isLeft: true,
                  ),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 4.0),
            child: _rightExpanded
                ? _buildRightRail(maxRailHeight)
                : _buildEdgeHandle(
                    icon: Icons.swap_vert,
                    tooltip: '滚轮',
                    onTap: () => setState(() => _rightExpanded = true),
                    isLeft: false,
                  ),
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
          width: 26.0,
          height: 48.0,
          decoration: BoxDecoration(
            color: _kPanelBg,
            borderRadius: BorderRadius.horizontal(
              left: isLeft ? const Radius.circular(4) : const Radius.circular(12),
              right: isLeft ? const Radius.circular(12) : const Radius.circular(4),
            ),
            border: Border.all(color: _kBorderColor, width: 0.8),
          ),
          child: Icon(icon, color: Colors.white.withOpacity(0.9), size: 16.0),
        ),
      ),
    );
  }

  Widget _buildRailContainer({
    required Widget child,
    required double maxHeight,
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
          borderRadius: BorderRadius.circular(12.0),
          border: Border.all(color: _kBorderColor, width: 0.8),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12.0),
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
    double height = 28.0,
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
        height: 22.0,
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
        height: 21.0,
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
      _buildKeyButton(label: '退格', onTap: () => _sendKey('VK_BACK')),
      _buildKeyButton(label: 'Del', onTap: () => _sendKey('VK_DELETE')),
      _buildKeyButton(label: 'Enter', onTap: () => _sendKey('VK_ENTER')),
      const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
      _buildKeyButton(
        label: isMac ? '⌘C' : '^C',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_C'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘V' : '^V',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_V'),
      ),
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
        label: '^C',
        onTap: () => _sendCombo(ctrl: true, key: 'VK_C'),
      ),
      _buildKeyButton(
        label: isMac ? '⌘V' : '^V',
        onTap: () => _sendCombo(ctrl: !isMac, command: isMac, key: 'VK_V'),
      ),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCollapseButton(
            icon: Icons.chevron_left,
            onTap: () => widget.onLeftExpandedChanged(false),
          ),
          _buildPresetToggle(),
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

  Widget _buildAppSwitcherRail(double maxHeight) {
    final platform = widget.ffi.ffiModel.pi.platform;
    final isMac = platform == kPeerPlatformMacOS;
    final isWin = platform == kPeerPlatformWindows;

    return _buildRailContainer(
      maxHeight: maxHeight,
      width: 54.0,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCollapseButton(
            icon: Icons.close,
            width: 48.0,
            onTap: widget.onCloseAppSwitcher,
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 3.0),
            child: Text(
              '切换应用',
              style: TextStyle(color: Colors.white70, fontSize: 9.0),
            ),
          ),
          const Divider(color: Colors.white24, height: 5.0, thickness: 0.5),
          _buildKeyButton(
            label: '任务视图',
            width: 48.0,
            height: 34.0,
            active: true,
            onTap: () => isMac
                ? _sendCombo(ctrl: true, key: 'VK_UP')
                : _sendCombo(command: true, key: 'VK_TAB'),
          ),
          _buildKeyButton(
            label: '上一个',
            width: 48.0,
            height: 32.0,
            onTap: () => _sendCombo(
                alt: !isMac, command: isMac, shift: true, key: 'VK_TAB'),
          ),
          _buildKeyButton(
            label: '下一个',
            width: 48.0,
            height: 32.0,
            onTap: () => _sendCombo(alt: !isMac, command: isMac, key: 'VK_TAB'),
          ),
          if (isWin) ...[
            const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
            _buildKeyButton(
              label: '显示桌面',
              width: 48.0,
              height: 32.0,
              onTap: () => _sendCombo(command: true, key: 'VK_D'),
            ),
            _buildKeyButton(
              label: '任务管理',
              width: 48.0,
              height: 32.0,
              onTap: () =>
                  _sendCombo(ctrl: true, shift: true, key: 'VK_ESCAPE'),
            ),
          ],
          const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
          _buildKeyButton(
            label: isMac ? '⌘Q' : '关闭窗口',
            width: 48.0,
            height: 30.0,
            active: true,
            accentBg: const Color(0xB3D94646),
            onTap: () => isMac
                ? _sendCombo(command: true, key: 'VK_Q')
                : _sendCombo(alt: true, key: 'VK_F4'),
          ),
        ],
      ),
    );
  }

  Widget _buildScrollRepeatButton({
    required IconData icon,
    required int direction,
  }) {
    return Listener(
      onPointerDown: (_) => _startScrollRepeat(direction),
      onPointerUp: (_) => _stopScrollRepeat(),
      onPointerCancel: (_) => _stopScrollRepeat(),
      child: Container(
        width: _kRightRailWidth - 6.0,
        height: 34.0,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.10),
          borderRadius: BorderRadius.circular(8.0),
          border: Border.all(color: Colors.white12, width: 0.7),
        ),
        child: Icon(icon, color: Colors.white, size: 22.0),
      ),
    );
  }

  Widget _buildWheelTrack() {
    const double trackHeight = 104.0;
    const double thumbHeight = 28.0;
    const double maxOffset = (trackHeight - thumbHeight) / 2.0;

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
        setState(() {
          _wheelIndicatorOffset =
              (_wheelIndicatorOffset + dy * 0.6).clamp(-maxOffset, maxOffset);
        });
        _wheelAccum += dy;
        while (_wheelAccum.abs() >= _kWheelStepPx) {
          // Pull up (dy < 0) -> scroll up (1); pull down (dy > 0) -> scroll down (-1).
          final stepDir = _wheelAccum < 0 ? 1 : -1;
          _input.scroll(stepDir);
          _wheelAccum += _wheelAccum < 0 ? _kWheelStepPx : -_kWheelStepPx;
        }
      },
      onVerticalDragEnd: (_) {
        _wheelAccum = 0.0;
        setState(() {
          _wheelDragging = false;
          _wheelIndicatorOffset = 0.0;
        });
      },
      onVerticalDragCancel: () {
        _wheelAccum = 0.0;
        setState(() {
          _wheelDragging = false;
          _wheelIndicatorOffset = 0.0;
        });
      },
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
            Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: List.generate(
                5,
                (_) => Container(
                  width: 14.0,
                  height: 1.0,
                  color: Colors.white24,
                ),
              ),
            ),
            Transform.translate(
              offset: Offset(0, _wheelIndicatorOffset),
              child: Container(
                width: 24.0,
                height: thumbHeight,
                decoration: BoxDecoration(
                  color: _wheelDragging
                      ? MyTheme.accent
                      : Colors.white.withOpacity(0.32),
                  borderRadius: BorderRadius.circular(6.0),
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

  Widget _buildRightRail(double maxHeight) {
    return _buildRailContainer(
      maxHeight: maxHeight,
      width: _kRightRailWidth,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCollapseButton(
            icon: Icons.chevron_right,
            width: _kRightRailWidth - 6.0,
            onTap: () => setState(() => _rightExpanded = false),
          ),
          const Divider(color: Colors.white24, height: 6.0, thickness: 0.5),
          _buildScrollRepeatButton(
            icon: Icons.keyboard_arrow_up,
            direction: 1,
          ),
          _buildWheelTrack(),
          _buildScrollRepeatButton(
            icon: Icons.keyboard_arrow_down,
            direction: -1,
          ),
          const Divider(color: Colors.white24, height: 8.0, thickness: 0.5),
          _buildKeyButton(
            label: '左键',
            width: _kRightRailWidth - 6.0,
            onTap: () => _tapMouse(MouseButtons.left),
          ),
          _buildKeyButton(
            label: '右键',
            width: _kRightRailWidth - 6.0,
            onTap: () => _tapMouse(MouseButtons.right),
          ),
        ],
      ),
    );
  }
}
