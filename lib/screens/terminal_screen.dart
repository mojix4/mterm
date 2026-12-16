import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show LongPressGestureRecognizer, PointerDeviceKind, kPrimaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:xterm/xterm.dart';

import '../background.dart';
import '../keybar.dart';
import '../keys.dart';
import '../l10n.dart';
import '../links.dart';
import '../models.dart';
import '../privacy.dart';
import '../selection.dart';
import '../session.dart';
import '../term_search.dart';
import '../store.dart';
import '../themes.dart';
import 'common.dart';
import 'files_screen.dart';
import 'connect_error.dart';
import 'host_edit_screen.dart' show ForwardRuleDialog, HostEditScreen;
import 'key_panel.dart';
import 'quick_connect.dart';
import 'tools_screen.dart';
import '../suggest.dart';

/// Windows / Linux / macOS (hardware keyboard, wide windows).
bool get isDesktop => const {TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.macOS}
    .contains(defaultTargetPlatform);

/// PuTTY-style mouse copy/paste is active (desktop + the Settings switch).
bool get copyOnSelectActive => isDesktop && Store.i.settings.copyOnSelect;

/// Copy-on-select: after a mouse button is released over the terminal, puts
/// the selection (if any) on the clipboard and keeps it highlighted.
void copyOnMouseUp(PointerUpEvent e, TerminalController c, Terminal t) {
  if (e.kind != PointerDeviceKind.mouse || !copyOnSelectActive) return;
  // let the gesture (drag / double-click) finish updating the selection first
  scheduleMicrotask(() {
    final sel = c.selection;
    if (sel == null) return;
    final text = selectionText(t.buffer, sel);
    if (text.trim().isNotEmpty) Clipboard.setData(ClipboardData(text: text));
  });
}

/// Right-click on the terminal (desktop): pastes when copy-on-select is on,
/// unless Shift is held; otherwise [menu] opens the Copy / Paste menu.
Future<void> terminalRightClick(Offset at, Future<void> Function() paste, void Function(Offset) menu) async {
  if (copyOnSelectActive && !HardwareKeyboard.instance.isShiftPressed) {
    await paste();
  } else {
    menu(at);
  }
}

/// Ctrl+Shift+C (Cmd+C on macOS): copies exactly the selected characters
/// (soft-wrapped rows joined, no trailing blanks or newline) instead of
/// xterm's raw buffer text.
class TerminalCopyIntent extends Intent {
  const TerminalCopyIntent();
}

/// Handles [TerminalCopyIntent] for the terminal under it.
Widget terminalCopyActions(TerminalController c, Terminal t, Widget child) => Actions(
      actions: {
        TerminalCopyIntent: CallbackAction<TerminalCopyIntent>(onInvoke: (_) {
          final sel = c.selection;
          if (sel == null) return null;
          final text = selectionText(t.buffer, sel);
          if (text.isNotEmpty) Clipboard.setData(ClipboardData(text: text));
          return null;
        }),
      },
      child: child,
    );

/// Opens a link from the terminal in the browser (replaceable in tests).
Future<void> Function(String url) openLink = (u) async {
  await launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);
};

/// Width from which the terminal can show two sessions side by side.
const splitMinWidth = 900.0;

/// Terminal keyboard shortcuts. Desktop adds Ctrl+Shift+V paste to xterm's
/// Ctrl+V paste and Ctrl+Shift+C copy; mobile keeps xterm's defaults.
Map<ShortcutActivator, Intent> terminalShortcuts() => {
      for (final e in defaultTerminalShortcuts.entries)
        e.key: e.value is CopySelectionTextIntent ? const TerminalCopyIntent() : e.value,
      if (isDesktop)
        const SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true):
            const PasteTextIntent(SelectionChangedCause.keyboard),
    };

class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key, required this.session});
  final TermSession session;
  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  TermSession get s => widget.session;
  final controller = TerminalController();
  final focus = FocusNode();
  final scroll = ScrollController();
  late double fontSize = _baseFont;

  /// The font size this server uses: its own (Themes tab) or the Settings one.
  double get _baseFont => s.host.termFontSize ?? Store.i.settings.fontSize;

  /// The base size [fontSize] last followed; a change made in Settings or the
  /// Themes tab (while this terminal is open) applies at once, pinch-zoom
  /// still works.
  late double _settingsFont = _baseFont;

  // key bar / full key panel
  bool panel = false;
  int panelTab = 0;

  void Function(String)? _vol;

  // search in output
  bool searching = false;
  final searchText = TextEditingController();
  final searchFocus = FocusNode();
  List<TermMatch> matches = [];
  int matchIndex = -1;
  final List<TerminalHighlight> _marks = [];

  // split view (desktop / wide screens)
  bool split = false;
  TermSession? other;

  // pinch to zoom
  final Map<int, Offset> _pointers = {};
  double? _pinchStartDist;
  double _pinchStartFont = 13;

  @override
  void initState() {
    super.initState();
    if (Store.i.settings.wakelock) WakelockPlus.enable();
    s.addListener(_offerSave);
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerSave());
    s.onClipboard = _serverCopied;
    final st = Store.i.settings;
    _vol = (k) {
      final id = k == 'up' ? Store.i.settings.volumeUp : Store.i.settings.volumeDown;
      if (id != 'off' && mounted) _key(id);
    };
    Background.i.onVolume = _vol;
    Background.i.setVolumeKeys(st.volumeUp != 'off' || st.volumeDown != 'off');
  }

  /// OSC 52: the server (tmux / vim) put text on this device's clipboard.
  void _serverCopied(String text) {
    if (mounted) _toast(S.of(context)['clipboardFromServer']);
  }

  /// Quick connect: once logged in, ask (without blocking) whether to keep the server.
  void _offerSave() {
    if (!mounted || !s.transient || s.saveOffered || s.status != SessStatus.connected) return;
    offerSaveHost(context, s);
  }

  @override
  void dispose() {
    _stopEdge();
    _magnifierAt.dispose();
    s.removeListener(_offerSave);
    if (s.onClipboard == _serverCopied) s.onClipboard = null;
    // a terminal opened in this one's place (session switch) keeps its own
    if (identical(Background.i.onVolume, _vol)) {
      Background.i.onVolume = null;
      Background.i.setVolumeKeys(false);
    }
    WakelockPlus.disable();
    _clearMarks();
    controller.dispose();
    focus.dispose();
    scroll.dispose();
    searchText.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  void _setFont(double v, {bool save = true}) {
    final f = v.clamp(8.0, 30.0);
    setState(() => fontSize = f);
    if (save) {
      _settingsFont = f;
      final h = s.host;
      if (h.termFontSize != null) {
        // this server has its own size (Themes tab): zoom changes that one
        h.termFontSize = f;
        if (Store.i.hosts.any((x) => x.id == h.id)) Store.i.updateHost(h);
      } else {
        Store.i.settings.fontSize = f;
        Store.i.saveSettings();
      }
    }
  }

  // Touch gestures on the terminal:
  //  - long press: selects the word / URL / IP:port/path / e-mail / file path
  //    under the finger (soft-wrapped rows joined); dragging before letting
  //    go extends the selection; letting go opens the Copy / Paste menu
  //  - long press + drag sends arrow keys instead when Settings > Terminal >
  //    "Long-press + drag = arrow keys" is on (off by default since v1.0.21;
  //    the joystick key on the bar always sends arrows)
  //  - once text is selected, two handles move its start and end (also across
  //    rows; the terminal scrolls when a handle is dragged near an edge)
  //  - double tap: Tab (Settings > Terminal, on by default)
  DateTime? _downTime;
  Offset? _downPos;
  DateTime? _lastTap;
  Offset? _lastTapPos;

  // long press
  bool _lpActive = false;
  bool _lpArrows = false;
  CellOffset? _lpCell;
  BufferRangeLine? _lpAnchor;
  Offset _arrowAcc = Offset.zero;
  Offset? _lpLast;

  // selection handles
  int? _handlePointer;
  bool _handleIsStart = false;
  CellOffset? _handleFixed;
  Offset? _handleLast;
  // finger position minus the handle's anchor (the selection edge) at touch
  Offset _handleGrab = Offset.zero;
  // where the magnifier looks (stack coordinates) while a handle is dragged
  final _magnifierAt = ValueNotifier<Offset?>(null);

  // scrolling while a selection is dragged near the top / bottom edge
  Timer? _edgeTimer;
  int _edgeDir = 0;
  Offset? _edgePos;
  void Function(Offset)? _edgeApply;

  /// Pixels of drag per arrow key (long press + drag, when switched on).
  static const arrowStep = 16.0;

  /// A long press is recognised a little before xterm's own (500 ms), so
  /// MTerm decides what it does (select / extend / arrows).
  static const longPressTime = Duration(milliseconds: 450);

  void _onDown(PointerDownEvent e) {
    if (e.pointer == _handlePointer) return; // a selection handle has it
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 1 &&
        (e.kind == PointerDeviceKind.touch ||
            (e.kind == PointerDeviceKind.mouse && e.buttons == kPrimaryMouseButton))) {
      _downTime = DateTime.now();
      _downPos = e.position;
    } else {
      _downTime = null;
    }
    if (_pointers.length == 2) {
      _pinchStartDist = _dist();
      _pinchStartFont = fontSize;
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    final d0 = _pinchStartDist;
    if (_pointers.length == 2 && d0 != null && d0 > 0) {
      final f = (_pinchStartFont * _dist() / d0).roundToDouble();
      if (f != fontSize) _setFont(f, save: false);
    }
  }

  void _onUp(PointerEvent e) {
    if (e is PointerUpEvent) {
      _mouseDoubleClick(e);
      copyOnMouseUp(e, controller, s.terminal);
    }
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers.remove(e.pointer);
    if (!_lpActive && e is PointerUpEvent && _pointers.isEmpty && _downTime != null && _downPos != null) {
      if (e.kind == PointerDeviceKind.mouse) {
        _clicked(e.position);
      } else {
        _tapped(e.position);
      }
    }
    _downTime = null;
    if (_pinchStartDist != null && _pointers.length < 2) {
      _pinchStartDist = null;
      _setFont(fontSize);
    }
  }

  Map<Type, GestureRecognizerFactory> get _gestures => {
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(
            debugOwner: this,
            duration: longPressTime,
            supportedDevices: const {
              PointerDeviceKind.touch,
              PointerDeviceKind.stylus,
              PointerDeviceKind.invertedStylus,
            },
          ),
          (r) => r
            ..onLongPressStart = _lpStart
            ..onLongPressMoveUpdate = _lpMove
            ..onLongPressEnd = _lpEnd
            ..onLongPressCancel = _lpReset,
        ),
      };

  /// The terminal cell under global point [g], or null before layout.
  CellOffset? _cellAt(Offset g) {
    final r = _tvKey.currentState?.renderTerminal;
    if (r == null || !r.hasSize || !r.attached) return null;
    return r.getCellOffset(r.globalToLocal(g));
  }

  void _setSel(BufferRange? r) {
    if (r == null) return;
    final b = s.terminal.buffer;
    final n = r.normalized;
    controller.setSelection(b.createAnchorFromOffset(n.begin), b.createAnchorFromOffset(n.end),
        mode: SelectionMode.line);
  }

  void _lpStart(LongPressStartDetails d) {
    if (_handlePointer != null || _pointers.length > 1) return;
    final c = _cellAt(d.globalPosition);
    if (c == null) return;
    _lpActive = true;
    _lpArrows = false;
    _arrowAcc = Offset.zero;
    _lpLast = d.globalPosition;
    _lpCell = c;
    _lpAnchor = smartRangeAt(s.terminal.buffer, c);
    if (_lpAnchor != null) {
      _setSel(_lpAnchor);
    } else {
      controller.clearSelection();
    }
    HapticFeedback.selectionClick();
  }

  void _lpMove(LongPressMoveUpdateDetails d) {
    if (!_lpActive) return;
    final g = d.globalPosition;
    if (Store.i.settings.longPressArrows) {
      _arrowAcc += g - (_lpLast ?? g);
      _lpLast = g;
      final arrows = arrowsFor(_arrowAcc, arrowStep);
      if (arrows.keys.isNotEmpty) {
        if (!_lpArrows) {
          _lpArrows = true;
          controller.clearSelection();
        }
        for (final k in arrows.keys) {
          s.key(specialKeys[k]!);
        }
        _arrowAcc = arrows.rest;
        HapticFeedback.selectionClick();
      }
      return;
    }
    _extendTo(g);
    _edge(g, _extendTo);
  }

  /// Long press + drag: from the token where the press started to the one
  /// (or the cell) under [g].
  void _extendTo(Offset g) {
    final c = _cellAt(g), start = _lpCell;
    if (c == null || start == null) return;
    final b = s.terminal.buffer;
    final anchor = _lpAnchor ?? cellRange(start);
    _setSel(mergeRanges(anchor, smartRangeAt(b, c) ?? cellRange(c)));
  }

  void _lpEnd(LongPressEndDetails d) {
    if (!_lpActive) return;
    final arrows = _lpArrows;
    _lpReset();
    if (arrows) {
      controller.clearSelection();
    } else {
      _showEditMenu(d.globalPosition);
    }
  }

  void _lpReset() {
    _stopEdge();
    _lpActive = false;
    _lpArrows = false;
    _lpCell = null;
    _lpAnchor = null;
  }

  // ---- auto-scroll near the edges while a selection is dragged
  void _edge(Offset g, void Function(Offset) apply) {
    final r = _tvKey.currentState?.renderTerminal;
    if (r == null || !r.hasSize) return;
    _edgePos = g;
    _edgeApply = apply;
    final y = r.globalToLocal(g).dy;
    final lh = r.lineHeight;
    _edgeDir = y < lh ? -1 : (y > r.size.height - lh ? 1 : 0);
    if (_edgeDir == 0) {
      _stopEdge();
      return;
    }
    _edgeTimer ??= Timer.periodic(const Duration(milliseconds: 60), (_) {
      if (!mounted || !scroll.hasClients || _edgeDir == 0) return;
      final p = scroll.position;
      final t = (p.pixels + _edgeDir * lh).clamp(p.minScrollExtent, p.maxScrollExtent).toDouble();
      if (t == p.pixels) return;
      scroll.jumpTo(t);
      final at = _edgePos;
      if (at != null) _edgeApply?.call(at);
    });
  }

  void _stopEdge() {
    _edgeTimer?.cancel();
    _edgeTimer = null;
    _edgeDir = 0;
    _edgeApply = null;
  }

  // ---- selection handles (touch)
  /// Stack position of the bottom-left corner of cell [c].
  Offset? _cellBottom(CellOffset c) {
    final r = _tvKey.currentState?.renderTerminal;
    final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (r == null || box == null || !r.hasSize || !box.hasSize || !r.attached) return null;
    return box.globalToLocal(r.localToGlobal(r.getOffset(c) + Offset(0, r.lineHeight)));
  }

  /// Height of one terminal row in pixels.
  double get _lineHeight => _tvKey.currentState?.renderTerminal.lineHeight ?? 16;

  /// Touch area of a selection handle (the drawn knob is smaller).
  static const handleSize = 48.0;

  /// Size of the magnifier shown above the finger while a handle is dragged.
  static const magnifierSize = Size(132, 52);

  Widget _handles(Color color) => Positioned.fill(
        child: ListenableBuilder(
          listenable: Listenable.merge([controller, scroll, _magnifierAt]),
          builder: (context, _) {
            final sel = controller.selection?.normalized;
            if (sel == null || isDesktop) {
              return const SizedBox.shrink();
            }
            final a = _cellBottom(sel.begin), b = _cellBottom(sel.end);
            final m = _magnifierAt.value;
            return Stack(clipBehavior: Clip.hardEdge, children: [
              if (a != null) _handle(true, a, color),
              if (b != null) _handle(false, b, color),
              if (m != null) _magnifier(m, color),
            ]);
          },
        ),
      );

  /// A loupe above the finger showing the text around the dragged edge 1.6x,
  /// so one character can be picked on a phone.
  Widget _magnifier(Offset at, Color color) {
    final lift = magnifierSize.height / 2 + _lineHeight * 1.5 + 8;
    return Positioned(
      key: const ValueKey('sel-magnifier'),
      left: at.dx - magnifierSize.width / 2,
      top: at.dy - lift - magnifierSize.height / 2,
      child: IgnorePointer(
        child: RawMagnifier(
          size: magnifierSize,
          magnificationScale: 1.6,
          focalPointOffset: Offset(0, lift),
          decoration: MagnifierDecoration(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: color, width: 1.5),
            ),
            shadows: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
          ),
        ),
      ),
    );
  }

  Widget _handle(bool start, Offset at, Color color) => Positioned(
        key: ValueKey(start ? 'sel-handle-start' : 'sel-handle-end'),
        left: at.dx - handleSize / 2,
        top: at.dy - 4,
        width: handleSize,
        height: handleSize,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            final sel = controller.selection?.normalized;
            final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
            if (sel == null || box == null) return;
            _handlePointer = e.pointer;
            _handleIsStart = start;
            _handleFixed = start ? sel.end : sel.begin;
            _handleLast = e.position;
            _handleGrab = e.position - box.localToGlobal(at);
            _magnifierAt.value = at - Offset(0, _lineHeight / 2);
          },
          onPointerMove: (e) {
            if (e.pointer != _handlePointer) return;
            _handleLast = e.position;
            _dragHandle(e.position);
            _edge(e.position, _dragHandle);
          },
          onPointerUp: (e) => _handleUp(e, menu: true),
          onPointerCancel: (e) => _handleUp(e, menu: false),
          child: Align(
            alignment: const Alignment(0, -0.75),
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(start ? 0 : 11),
                  topRight: Radius.circular(start ? 11 : 0),
                  bottomLeft: const Radius.circular(11),
                  bottomRight: const Radius.circular(11),
                ),
                boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 3)],
              ),
            ),
          ),
        ),
      );

  /// Moves the dragged handle one character at a time to the character the
  /// finger points at. The finger is on the knob below the text, so the
  /// point is the handle's own anchor (where the finger grabbed it), lifted
  /// to the middle of the selected character next to it. A start handle takes the character's
  /// left edge, an end handle its right edge; dragging past the other handle
  /// swaps the ends.
  void _dragHandle(Offset g) {
    final fixed = _handleFixed;
    if (fixed == null) return;
    // at rest the aim is the middle of the first (start handle) or last (end
    // handle) selected character, so a touch without a move changes nothing
    final cw = _tvKey.currentState?.renderTerminal.cellSize.width ?? 8;
    final aim = g - _handleGrab + Offset(_handleIsStart ? cw / 2 : -cw / 2, -_lineHeight / 2);
    final c = _cellAt(aim);
    if (c == null) return;
    final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null) _magnifierAt.value = box.globalToLocal(aim);
    final end = CellOffset(c.x + 1, c.y);
    if (_handleIsStart) {
      _setSel(c.isBefore(fixed) ? BufferRangeLine(c, fixed) : BufferRangeLine(fixed, end));
    } else {
      _setSel(fixed.isBefore(end) ? BufferRangeLine(fixed, end) : BufferRangeLine(c, fixed));
    }
  }

  void _handleUp(PointerEvent e, {required bool menu}) {
    if (e.pointer != _handlePointer) return;
    _stopEdge();
    _handlePointer = null;
    _handleFixed = null;
    _magnifierAt.value = null;
    final at = _handleLast ?? e.position;
    if (menu && controller.selection != null) _showEditMenu(at);
  }

  /// The URL under [global] in the terminal, or null.
  String? _linkAt(Offset global) {
    final tv = _tvKey.currentState;
    if (tv == null) return null;
    final r = tv.renderTerminal;
    if (!r.hasSize) return null;
    final c = r.getCellOffset(r.globalToLocal(global));
    return linkAtCell(s.terminal.buffer, c.x, c.y);
  }

  DateTime? _lastClick;
  Offset? _lastClickPos;

  /// Mouse double-click (Windows): selects the same smart token as a long
  /// press on a phone (the value of KEY=VALUE, a whole URL / path / IP),
  /// replacing xterm's plain word selection. Runs before copy-on-select.
  void _mouseDoubleClick(PointerUpEvent e) {
    if (e.kind != PointerDeviceKind.mouse || _downPos == null || (e.position - _downPos!).distance > 4) {
      return;
    }
    final now = DateTime.now(), last = _lastClick, lastPos = _lastClickPos;
    if (last != null && lastPos != null && now.difference(last) < const Duration(milliseconds: 400) &&
        (e.position - lastPos).distance < 6) {
      _lastClick = null;
      final c = _cellAt(e.position);
      final r = c == null ? null : smartRangeAt(s.terminal.buffer, c);
      // xterm's double-tap recognizer handles this pointer after the
      // Listener; take over once it has (still before copy-on-select)
      if (r != null) scheduleMicrotask(() => _setSel(r));
      return;
    }
    _lastClick = now;
    _lastClickPos = e.position;
  }

  /// Mouse click: Ctrl+click on a link opens it.
  void _clicked(Offset at) {
    if ((at - _downPos!).distance > 4 || !HardwareKeyboard.instance.isControlPressed) return;
    final url = _linkAt(at);
    if (url != null) openLink(url);
  }

  /// A short touch tap (a link offers Open / Copy); the second one close in
  /// time and place is a double tap.
  void _tapped(Offset at) {
    final quick = DateTime.now().difference(_downTime!) < const Duration(milliseconds: 300);
    if (!quick || (at - _downPos!).distance > 12) return;
    final url = _linkAt(at);
    if (url != null) {
      _lastTap = null;
      _linkMenu(at, url);
      return;
    }
    final now = DateTime.now();
    final last = _lastTap, lastPos = _lastTapPos;
    if (last != null && lastPos != null && now.difference(last) < const Duration(milliseconds: 350) &&
        (at - lastPos).distance < 40) {
      _lastTap = null;
      if (Store.i.settings.doubleTapTab && s.status == SessStatus.connected) {
        controller.clearSelection(); // the terminal selected a word on the double tap
        s.key(TerminalKey.tab);
        HapticFeedback.selectionClick();
      }
      return;
    }
    _lastTap = now;
    _lastTapPos = at;
  }

  double _dist() {
    final p = _pointers.values.toList();
    return (p[0] - p[1]).distance;
  }

  /// A key from the bar, the key panel or a volume key.
  Future<void> _key(String k) async {
    HapticFeedback.selectionClick();
    if (k == 'paste') return _paste();
    if (k == 'kbd') return _toggleKeyboard();
    sendKey(s, k);
    if (!panel && k != 'ctrl' && k != 'alt') focus.requestFocus();
  }

  /// The bar's icon keys.
  Future<void> _action(String id) async {
    switch (id) {
      case 'snip':
        setState(() {
          panel = true;
          panelTab = 1;
        });
        _hideKeyboard();
      case 'pw':
        final pw = await s.savedPassword();
        if (!mounted) return;
        if (pw.isEmpty) {
          _toast(S.of(context)['noSavedPassword']);
        } else {
          s.sendRaw(pw);
        }
      case 'clip':
        await uploadToTmp(context, s);
      case 'kbd':
        await _toggleKeyboard();
      case 'panel':
        if (panel) {
          setState(() => panel = false);
          focus.requestFocus();
          SystemChannels.textInput.invokeMethod('TextInput.show');
        } else {
          setState(() {
            panel = true;
            panelTab = 0;
          });
          _hideKeyboard();
        }
    }
  }

  final _bodyKey = GlobalKey();

  /// A short message that floats above the key bar (and the key panel), so
  /// it never covers the keys for its two seconds.
  void _toast(String msg) {
    if (!mounted) return;
    var lift = 0.0;
    final body = _bodyKey.currentContext?.findRenderObject() as RenderBox?;
    final term = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (body != null && term != null && body.hasSize && term.hasSize) {
      final bodyBottom = body.localToGlobal(Offset(0, body.size.height)).dy;
      final termBottom = term.localToGlobal(Offset(0, term.size.height)).dy;
      lift = math.max(0, bodyBottom - termBottom);
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const ValueKey('term-toast'),
        content: Text(msg),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(16, 0, 16, lift + 8),
      ));
  }

  void _hideKeyboard() => SystemChannels.textInput.invokeMethod('TextInput.hide');

  Future<void> _toggleKeyboard() async {
    final open = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (open) {
      _hideKeyboard();
    } else {
      if (panel) setState(() => panel = false);
      focus.requestFocus();
      await SystemChannels.textInput.invokeMethod('TextInput.show');
    }
  }

  // ---- sessions (chip bar / desktop tabs)
  void _switchTo(TermSession o) {
    if (identical(o, s)) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      pageBuilder: (_, __, ___) => TerminalScreen(session: o),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
    ));
  }

  /// Next (+1) or previous (-1) open session.
  void _cycle(int d) {
    final list = Sessions.i.list;
    if (list.length < 2) return;
    final i = list.indexOf(s);
    _switchTo(list[(i + d) % list.length]);
  }

  void _closeSession(TermSession x) {
    if (!identical(x, s)) {
      Sessions.i.close(x);
      return;
    }
    final list = Sessions.i.list;
    final i = list.indexOf(s);
    final next = list.length < 2 ? null : list[i + 1 < list.length ? i + 1 : i - 1];
    Sessions.i.close(s);
    if (next != null) {
      _switchTo(next);
    } else {
      Navigator.of(context).pop();
    }
  }

  /// "+" / Ctrl+Shift+T: pick a saved server and open it in a new session.
  Future<void> _newSession() async {
    final l = S.of(context);
    final hosts = Store.i.hosts;
    if (hosts.isEmpty) {
      _toast(l['noHosts']);
      return;
    }
    final h = await showDialog<Host>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(l['newSession']),
        children: [
          for (final h in hosts)
            SimpleDialogOption(
              key: ValueKey('new-session-${h.id}'),
              onPressed: () => Navigator.pop(c, h),
              child: Row(children: [
                Icon(Icons.terminal, color: c.pal.accent, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(hostTitle(h))),
              ]),
            ),
        ],
      ),
    );
    if (h == null || !mounted) return;
    final o = Sessions.i.open(h)..passwordPrompt = passwordPrompt;
    o.connect(hostKeyPrompt);
    _switchTo(o);
  }

  /// Desktop shortcuts: Ctrl+Tab / Ctrl+Shift+Tab switch sessions,
  /// Ctrl+Shift+T opens one, Ctrl+Shift+W closes this one. (Plain Ctrl+W
  /// and Ctrl+T stay with the shell: delete word / swap characters.)
  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent e) {
    if (!isDesktop || e is KeyUpEvent) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    if (!k.isControlPressed || k.isAltPressed) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.tab) {
      if (e is KeyDownEvent) _cycle(k.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (k.isShiftPressed && key == LogicalKeyboardKey.keyT) {
      if (e is KeyDownEvent) _newSession();
      return KeyEventResult.handled;
    }
    if (k.isShiftPressed && key == LogicalKeyboardKey.keyW) {
      if (e is KeyDownEvent) _closeSession(s);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---- links: tap (touch) or Ctrl+click (mouse) on a URL
  Future<void> _linkMenu(Offset at, String url) async {
    final l = S.of(context);
    final size = MediaQuery.sizeOf(context);
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, size.width - at.dx, size.height - at.dy),
      items: [
        PopupMenuItem(
            enabled: false, child: Text(url, maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr)),
        PopupMenuItem(key: const ValueKey('link-open'), value: 'open', child: Text(l['openLink'])),
        PopupMenuItem(key: const ValueKey('link-copy'), value: 'copy', child: Text(l['copyLink'])),
      ],
    );
    if (v == 'open') openLink(url);
    if (v == 'copy') {
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) _toast(l['copied']);
    }
  }

  /// Long press / right-click / handle release: Copy, Paste, Select line,
  /// Select screen, Select all, and Copy link / Open link when the press or
  /// the selection is a link.
  Future<void> _showEditMenu(Offset at) async {
    final l = S.of(context);
    final sel = controller.selection;
    final buf = s.terminal.buffer;
    final text = sel == null ? '' : selectionText(buf, sel);
    final link = (text.isEmpty ? null : linkOfText(text)) ?? _linkAt(at);
    final size = MediaQuery.of(context).size;
    PopupMenuItem<String> item(String v, String label) =>
        PopupMenuItem(key: ValueKey('menu-$v'), value: v, height: 44, child: Text(label));
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy - 56, size.width - at.dx, size.height - at.dy),
      items: [
        if (text.isNotEmpty) item('copy', l['copy']),
        item('paste', l['paste']),
        item('line', l['selectLine']),
        item('screen', l['selectScreen']),
        item('all', l['selectAll']),
        if (link != null) item('copyLink', l['copyLink']),
        if (link != null) item('openLink', l['openLink']),
      ],
    );
    if (!mounted) return;
    switch (v) {
      case 'copy':
        _copy();
      case 'paste':
        controller.clearSelection();
        await _paste();
        focus.requestFocus();
      case 'line':
      case 'screen':
      case 'all':
        final r = _rangeFor(v!, at);
        if (r == null) return;
        _setSel(r);
        await _showEditMenu(at);
      case 'copyLink':
        await Clipboard.setData(ClipboardData(text: link!));
        controller.clearSelection();
        if (mounted) _toast(l['copied']);
      case 'openLink':
        controller.clearSelection();
        openLink(link!);
    }
  }

  /// The range "Select line" / "Select screen" / "Select all" picks.
  BufferRangeLine? _rangeFor(String what, Offset at) {
    final b = s.terminal.buffer;
    final r = _tvKey.currentState?.renderTerminal;
    if (r == null || !r.hasSize) return null;
    switch (what) {
      case 'line':
        final c = _cellAt(at);
        return c == null ? null : lineRangeAt(b, c.y);
      case 'screen':
        final top = r.getCellOffset(Offset.zero).y;
        final bottom = r.getCellOffset(Offset(0, r.size.height - 1)).y;
        return rowsRange(b, top, bottom);
      default:
        return allRange(b);
    }
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final t = d?.text;
    if (t != null && t.isNotEmpty) s.terminal.paste(t);
  }

  void _copy() {
    final sel = controller.selection;
    final l = S.of(context);
    if (sel == null) {
      _toast(l['selectHint']);
      return;
    }
    Clipboard.setData(ClipboardData(text: selectionText(s.terminal.buffer, sel)));
    controller.clearSelection();
    _toast(l['copied']);
  }

  void _snippets() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        maxChildSize: 0.9,
        builder: (c, sc) {
          final items = Store.i.snippets;
          final l = S.of(c);
          final p = c.pal;
          return ListView(controller: sc, padding: const EdgeInsets.fromLTRB(12, 0, 12, 24), children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
              child: Text(l['navSnippets'], style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(l['noSnippetsSaved'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
              ),
            for (final sn in items)
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                leading: Icon(Icons.bolt, color: p.amber),
                title: Text(sn.name),
                subtitle: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Ltr(sn.cmd, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.muted)),
                ),
                trailing: IconButton(
                  tooltip: l['typeOnly'],
                  icon: Icon(Icons.edit_note, color: p.muted),
                  onPressed: () async {
                    Navigator.pop(c);
                    final cmd = await fillSnippetVars(context, sn.cmd);
                    if (cmd == null) return;
                    s.run(cmd, enter: false);
                    focus.requestFocus();
                  },
                ),
                onTap: () async {
                  Navigator.pop(c);
                  final cmd = await fillSnippetVars(context, sn.cmd);
                  if (cmd == null) return;
                  s.run(cmd);
                  focus.requestFocus();
                },
              ),
            if (s.typed.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
                child: Text(l['sessionHistory'], style: TextStyle(color: p.muted, fontSize: 13)),
              ),
              for (final h in s.typed.take(30))
                ListTile(
                  dense: true,
                  leading: Icon(Icons.history, color: p.muted, size: 20),
                  title: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Ltr(h, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13)),
                  ),
                  onTap: () {
                    Navigator.pop(c);
                    s.run(h);
                  },
                ),
            ],
          ]);
        },
      ),
    );
  }

  List<String> _suggestions() => s.terminal.isUsingAltBuffer
      ? const []
      : suggestCommands(s.line, [...s.typed, ...Store.i.history], Store.i.snippets.map((e) => e.cmd));

  // ---- Termius-style prediction popup under the cursor
  final _tvKey = GlobalKey<TerminalViewState>();
  final _stackKey = GlobalKey();
  Rect? _cursor;

  void _trackCursor() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tv = _tvKey.currentState;
      final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
      if (tv == null || box == null || !box.hasSize) return;
      Rect r;
      try {
        final g = tv.globalCursorRect;
        r = box.globalToLocal(g.topLeft) & g.size;
      } catch (_) {
        return;
      }
      if (r != _cursor) setState(() => _cursor = r);
    });
  }

  Widget _predictions(List<String> items, BoxConstraints c, bool light) {
    final r = _cursor;
    if (r == null) return const SizedBox.shrink();
    const itemH = 40.0;
    final h = items.length * itemH;
    const w = 240.0;
    final maxW = math.min(w, c.maxWidth - 8);
    final double left = r.left.clamp(4.0, math.max(4.0, c.maxWidth - maxW - 4)).toDouble();
    final below = r.bottom + 4;
    final top = below + h <= c.maxHeight ? below : math.max(0.0, r.top - h - 4);
    final q = s.line ?? '';
    final bg = light ? const Color(0xFFFFFFFF) : const Color(0xFFE6E9EF);
    const fg = Color(0xFF1B1F27);
    return Positioned(
      left: left,
      top: top,
      width: maxW,
      child: Material(
        key: const ValueKey('predictions'),
        color: bg,
        elevation: 6,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0x33000000))),
        clipBehavior: Clip.antiAlias,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1, thickness: 1, color: Color(0x22000000)),
            InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                s.run(items[i], enter: false);
                focus.requestFocus();
              },
              child: SizedBox(
                height: itemH - (i > 0 ? 1 : 0),
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text.rich(
                      items[i].startsWith(q)
                          ? TextSpan(children: [
                              TextSpan(text: q, style: const TextStyle(fontWeight: FontWeight.w800)),
                              TextSpan(text: items[i].substring(q.length)),
                            ])
                          : TextSpan(text: items[i]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, color: fg),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([s, Store.i, Sessions.i]),
      builder: (context, _) {
        final st = Store.i.settings;
        final base = _baseFont;
        if (base != _settingsFont) {
          _settingsFont = base;
          fontSize = base;
        }
        final l = S.of(context);
        // this server's own look (key panel > Themes) wins over Settings
        final theme = terminalThemeFor(s.host.termTheme ?? st.theme, Theme.of(context).brightness);
        final family = terminalFont(s.host.termFont ?? st.font);
        final light = theme.background.computeLuminance() > 0.5;
        final barBg = light ? const Color(0xFFF0F2F6) : Color.lerp(theme.background, Colors.white, 0.06)!;
        final keyBg = light ? Colors.white : Color.lerp(theme.background, Colors.white, 0.13)!;
        final fg = light ? const Color(0xFF24292F) : const Color(0xFFE6EBF7);
        final sugg = _suggestions();
        if (sugg.isNotEmpty) _trackCursor();
        return Scaffold(
          backgroundColor: theme.background,
          resizeToAvoidBottomInset: true,
          appBar: AppBar(
            backgroundColor: barBg,
            foregroundColor: fg,
            systemOverlayStyle: (light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light)
                .copyWith(statusBarColor: Colors.transparent, systemNavigationBarColor: barBg),
            toolbarHeight: 52,
            titleSpacing: 0,
            title: Row(children: [
              _dot(),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(hostTitle(s.host),
                      style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: fg)),
                  Ltr(s.title?.isNotEmpty == true ? uiText(s.title!) : hostAddress(s.host),
                      style: TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.6))),
                ]),
              ),
            ]),
            actions: [
              if (MediaQuery.sizeOf(context).width >= splitMinWidth)
                IconButton(
                  key: const ValueKey('split-toggle'),
                  tooltip: l['splitView'],
                  isSelected: split,
                  icon: const Icon(Icons.vertical_split_outlined),
                  selectedIcon: const Icon(Icons.vertical_split),
                  onPressed: _toggleSplit,
                ),
              IconButton(tooltip: l['navSnippets'], icon: const Icon(Icons.bolt), onPressed: _snippets),
              IconButton(
                key: const ValueKey('broadcast-toggle'),
                tooltip: l['broadcastTyping'],
                isSelected: Sessions.i.broadcast,
                icon: const Icon(Icons.cell_tower_outlined),
                selectedIcon: Icon(Icons.cell_tower, color: context.pal.amber),
                onPressed: Sessions.i.list.length < 2
                    ? null
                    : () {
                        Sessions.i.setBroadcast(!Sessions.i.broadcast);
                        _toast(l[Sessions.i.broadcast ? 'broadcastOn' : 'broadcastOff']);
                      },
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  switch (v) {
                    case 'copy':
                      _copy();
                    case 'paste':
                      _paste();
                    case 'big':
                      _setFont(fontSize + 1);
                    case 'small':
                      _setFont(fontSize - 1);
                    case 'reconnect':
                      _reconnect();
                    case 'saveServer':
                      saveQuickHost(s);
                    case 'search':
                      _openSearch();
                    case 'files':
                      openFiles(context, s.host, session: s);
                    case 'tools':
                      openTools(context, s.host, session: s);
                    case 'forwards':
                      _forwardsSheet();
                    case 'installKey':
                      _installKey();
                    case 'close':
                      Sessions.i.close(s);
                      Navigator.of(context).pop();
                  }
                },
                itemBuilder: (_) => [
                  if (s.transient) PopupMenuItem(value: 'saveServer', child: Text(l['saveServer'])),
                  PopupMenuItem(value: 'search', child: Text(l['searchOutput'])),
                  PopupMenuItem(value: 'tools', child: Text(l['tools'])),
                  PopupMenuItem(value: 'files', child: Text(l['navFiles'])),
                  if (!s.transient) PopupMenuItem(value: 'forwards', child: Text(l['portForwarding'])),
                  if (!s.transient && s.status == SessStatus.connected)
                    PopupMenuItem(value: 'installKey', child: Text(l['installKey'])),
                  PopupMenuItem(value: 'copy', child: Text(l['copySelection'])),
                  PopupMenuItem(value: 'paste', child: Text(l['paste'])),
                  PopupMenuItem(value: 'big', child: Text(l['fontBigger'])),
                  PopupMenuItem(value: 'small', child: Text(l['fontSmaller'])),
                  PopupMenuItem(value: 'reconnect', child: Text(l['reconnect'])),
                  PopupMenuItem(
                      value: 'close', child: Text(l['closeSession'], style: TextStyle(color: context.pal.red))),
                ],
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(key: _bodyKey, children: [
              SessionBar(
                current: s,
                onSwitch: _switchTo,
                onClose: _closeSession,
                onAdd: _newSession,
                bg: barBg,
                fg: fg,
              ),
              if (searching) _searchBar(barBg, fg),
              Expanded(
                child: _withSplit(Directionality(
                  textDirection: TextDirection.ltr,
                  child: Listener(
                    onPointerDown: _onDown,
                    onPointerMove: _onMove,
                    onPointerUp: _onUp,
                    onPointerCancel: _onUp,
                    child: RawGestureDetector(
                     gestures: _gestures,
                     child: LayoutBuilder(builder: (context, box) => Stack(key: _stackKey, children: [
                      terminalCopyActions(controller, s.terminal, TerminalView(
                        s.terminal,
                        key: _tvKey,
                        controller: controller,
                        focusNode: focus,
                        scrollController: scroll,
                        shortcuts: terminalShortcuts(),
                        // Windows: read keys straight from the keyboard; the IME text
                        // channel can drop typing there.
                        hardwareKeyboardOnly: isDesktop,
                        onKeyEvent: _onKeyEvent,
                        autofocus: true,
                        theme: theme,
                        deleteDetection: true,
                        onSecondaryTapUp: (d, _) => terminalRightClick(d.globalPosition, () async {
                          await _paste();
                          focus.requestFocus();
                        }, _showEditMenu),
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
                        cursorType: cursorTypeFor(st.cursor),
                        textStyle: TerminalStyle(
                          fontSize: fontSize,
                          fontFamily: family,
                          fontFamilyFallback: const ['monospace', 'Vazirmatn', 'Noto Color Emoji'],
                        ),
                      )),
                      if (sugg.isNotEmpty && s.status == SessStatus.connected) _predictions(sugg, box, light),
                      _handles(context.pal.accent),
                      if (s.status == SessStatus.failed)
                        Positioned.fill(
                          child: Directionality(
                            textDirection: l.direction,
                            child: ConnectErrorView(session: s, onRetry: _reconnect, onEdit: s.transient ? null : _editHost),
                          ),
                        ),
                      if (s.status == SessStatus.closed)
                        Positioned(left: 12, right: 12, bottom: 12, child: _reconnectBanner()),
                      if (s.status == SessStatus.connecting)
                        Positioned(
                            left: 12, right: 12, bottom: 12, child: ConnectingBanner(session: s, onCancel: s.close)),
                    ])),
                    ),
                  ),
                ), theme, light),
              ),
              KeyBar(
                session: s,
                bg: barBg,
                keyBg: keyBg,
                fg: fg,
                onKey: _key,
                onAction: _action,
                panelOpen: panel,
              ),
              if (panel)
                KeyPanel(
                  key: ValueKey('panel-$panelTab'),
                  session: s,
                  initialTab: panelTab,
                  onKey: _key,
                  bg: barBg,
                  keyBg: keyBg,
                  fg: fg,
                ),
            ]),
          ),
        );
      },
    );
  }

  // ---- search in output
  void _openSearch() {
    setState(() => searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => searchFocus.requestFocus());
    if (searchText.text.isNotEmpty) _runSearch(searchText.text);
  }

  void _closeSearch() {
    _clearMarks();
    setState(() {
      searching = false;
      matches = [];
      matchIndex = -1;
    });
    focus.requestFocus();
  }

  void _clearMarks() {
    for (final m in _marks) {
      m.dispose();
    }
    _marks.clear();
  }

  void _runSearch(String q) {
    final found = findInBuffer(s.terminal.buffer, q);
    setState(() {
      matches = found;
      // start from the newest match (bottom), like most terminals
      matchIndex = found.isEmpty ? -1 : found.length - 1;
    });
    _showMatch();
  }

  void _step(int d) {
    if (matches.isEmpty) return;
    setState(() => matchIndex = (matchIndex + d) % matches.length);
    _showMatch();
  }

  void _showMatch() {
    _clearMarks();
    if (matches.isEmpty) return;
    final b = s.terminal.buffer;
    final cur = matches[matchIndex];
    // highlight what is near the current match (the whole list could be huge)
    for (final m in matches) {
      if ((m.y - cur.y).abs() > 200) continue;
      if (m.y >= b.lines.length) continue;
      final current = m == cur;
      _marks.add(controller.highlight(
        p1: b.createAnchor(m.x, m.y),
        p2: b.createAnchor(m.x + m.length, m.y),
        color: current ? const Color(0xCCFF9800) : const Color(0x66FFEB3B),
      ));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(cur.y));
  }

  void _scrollTo(int y) {
    if (!scroll.hasClients) return;
    final tv = _tvKey.currentState;
    if (tv == null) return;
    final lh = tv.renderTerminal.lineHeight;
    final pos = scroll.position;
    final target = (y * lh - pos.viewportDimension / 2 + lh).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    scroll.jumpTo(target.toDouble());
  }

  Widget _searchBar(Color bg, Color fg) {
    final l = S.of(context);
    final count = matches.isEmpty ? '0/0' : '${matchIndex + 1}/${matches.length}';
    return Container(
      color: bg,
      padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
      child: Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('term-search'),
            controller: searchText,
            focusNode: searchFocus,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            style: TextStyle(color: fg, fontSize: 14),
            decoration: InputDecoration(
              isDense: true,
              hintText: l['searchOutputHint'],
              prefixIcon: Icon(Icons.search, color: fg.withValues(alpha: 0.6), size: 20),
            ),
            onChanged: _runSearch,
            onSubmitted: (_) {
              _step(-1);
              searchFocus.requestFocus();
            },
          ),
        ),
        const SizedBox(width: 8),
        Text(count, key: const ValueKey('term-search-count'), style: TextStyle(color: fg, fontSize: 12.5)),
        IconButton(
            key: const ValueKey('term-search-prev'),
            tooltip: l['previous'],
            color: fg,
            icon: const Icon(Icons.keyboard_arrow_up),
            onPressed: matches.isEmpty ? null : () => _step(-1)),
        IconButton(
            key: const ValueKey('term-search-next'),
            tooltip: l['next'],
            color: fg,
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: matches.isEmpty ? null : () => _step(1)),
        IconButton(tooltip: l['close'], color: fg, icon: const Icon(Icons.close), onPressed: _closeSearch),
      ]),
    );
  }

  // ---- split view
  Widget _withSplit(Widget main, TerminalTheme theme, bool light) {
    final o = other;
    if (!split || o == null || !Sessions.i.list.contains(o) || MediaQuery.sizeOf(context).width < splitMinWidth) {
      return main;
    }
    return Directionality(
        textDirection: TextDirection.ltr,
        child: Row(children: [
      Expanded(child: main),
      Container(width: 2, color: light ? const Color(0x22000000) : const Color(0x33FFFFFF)),
      Expanded(
        child: SplitPane(
          key: ValueKey(o),
          session: o,
          theme: theme,
          fontSize: fontSize,
          onClose: () => setState(() => split = false),
        ),
      ),
    ]));
  }

  Future<void> _toggleSplit() async {
    if (split) {
      setState(() => split = false);
      return;
    }
    final l = S.of(context);
    final p = context.pal;
    final open = Sessions.i.list.where((x) => x != s).toList();
    final pick = await showDialog<Object>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(l['splitPick']),
        children: [
          for (final x in open)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, x),
              child: Row(children: [
                Icon(Icons.terminal, color: x.status == SessStatus.connected ? p.green : p.muted, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(hostTitle(x.host))),
              ]),
            ),
          if (open.isNotEmpty) const Divider(),
          for (final h in Store.i.hosts)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, h),
              child: Row(children: [
                Icon(Icons.add, color: p.accent, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(hostTitle(h))),
              ]),
            ),
        ],
      ),
    );
    if (pick == null || !mounted) return;
    TermSession o;
    if (pick is TermSession) {
      o = pick;
    } else {
      o = Sessions.i.open(pick as Host)..passwordPrompt = passwordPrompt;
      o.connect(hostKeyPrompt);
    }
    setState(() {
      other = o;
      split = true;
    });
  }

  // ---- port forwarding
  void _forwardsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => ListenableBuilder(
        listenable: Listenable.merge([s, s.forwards, Store.i]),
        builder: (c, _) {
          final l = S.of(c);
          final p = c.pal;
          final live = s.status == SessStatus.connected;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.8),
              child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(12, 0, 12, 20), children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                  child: Text(l['portForwarding'], style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                  child: Text(l['fwdSheetHint'], style: TextStyle(color: p.muted, fontSize: 12.5)),
                ),
                if (s.host.forwards.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(l['noRules'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
                  ),
                for (final r in s.host.forwards)
                  SwitchListTile(
                    key: ValueKey('fwd-${r.id}'),
                    secondary: Icon(r.isDynamic ? Icons.public : Icons.swap_horiz, color: p.accent),
                    title: Align(alignment: AlignmentDirectional.centerStart, child: Ltr(r.summary)),
                    subtitle: Text(
                      s.forwards.errors[r.id] != null
                          ? l.f('fwdError', {'msg': s.forwards.errors[r.id]!})
                          : s.forwards.isRunning(r)
                              ? l.f('fwdActive', {'addr': '127.0.0.1:${s.forwards.boundPort(r)}'})
                              : l['fwdStopped'],
                      style: TextStyle(
                          color: s.forwards.errors[r.id] != null
                              ? p.red
                              : s.forwards.isRunning(r)
                                  ? p.green
                                  : p.muted,
                          fontSize: 12.5),
                    ),
                    value: s.forwards.isRunning(r),
                    onChanged: !live
                        ? null
                        : (v) {
                            if (v) {
                              s.startForward(r);
                            } else {
                              s.forwards.stop(r);
                            }
                          },
                  ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const ValueKey('sheet-add-forward'),
                    icon: const Icon(Icons.add),
                    label: Text(l['addRule']),
                    onPressed: () async {
                      final r = await showDialog<ForwardRule>(context: c, builder: (_) => const ForwardRuleDialog());
                      if (r == null) return;
                      s.host.forwards.add(r);
                      await Store.i.updateHost(s.host);
                      if (r.autoStart) await s.startForward(r);
                    },
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  // ---- install public key
  Future<void> _installKey() async {
    final l = S.of(context);
    final h = s.host;
    final sec = await Store.i.secret(h.id);
    String? line;
    String? newPem;
    if (sec.privateKey.trim().isNotEmpty) {
      line = publicKeyFromPrivate(sec.privateKey, passphrase: sec.passphrase);
    }
    if (!mounted) return;
    final body = line != null ? l['installKeyBody'] : l['installKeyNewBody'];
    if (!await confirm(context, l['installKey'], body, ok: l['install'])) return;
    if (line == null) {
      final g = generateEd25519(comment: 'mterm@${h.user}');
      line = g.publicLine;
      newPem = g.privatePem;
    }
    bool added;
    try {
      added = await s.installPublicKey(line);
    } catch (e) {
      if (mounted) _toast(l.f('opFailed', {'msg': '$e'}));
      return;
    }
    if (newPem != null) await Store.i.saveKey(h.id, newPem.trim());
    if (!mounted) return;
    _toast(added ? l['keyInstalled'] : l['keyAlreadyInstalled']);
    if (h.auth != 'key' && await confirm(context, l['useKeyTitle'], l['useKeyBody'], ok: l['useKey'])) {
      h.auth = 'key';
      await Store.i.updateHost(h);
    }
  }

  void _reconnect() {
    s.passwordPrompt ??= passwordPrompt;
    s.reconnect(hostKeyPrompt);
  }

  /// Opens the server form from the failed-connect card; after a save, retries
  /// with the new details.
  Future<void> _editHost() async {
    final before = Store.i.hosts.where((h) => h.id == s.host.id).firstOrNull;
    if (before == null) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => HostEditScreen(host: before)));
    if (!mounted) return;
    final after = Store.i.hosts.where((h) => h.id == s.host.id).firstOrNull;
    if (after == null || identical(after, before)) return; // cancelled
    s.useEditedHost();
    _reconnect();
  }

  Widget _dot() {
    final p = context.pal;
    final c = switch (s.status) {
      SessStatus.connected => p.green,
      SessStatus.connecting => p.amber,
      _ => p.red,
    };
    return Container(width: 9, height: 9, decoration: BoxDecoration(color: c, shape: BoxShape.circle));
  }

  Widget _reconnectBanner() {
    // The banner sits inside the terminal's forced-LTR area; give it the app's direction back.
    final l = S.of(context);
    final p = context.pal;
    return Directionality(
      textDirection: l.direction,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 10, 10),
        decoration: BoxDecoration(
          color: p.surface2,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.line),
        ),
        // Message and button share a line; a long label (e.g. Russian) wraps the
        // button onto its own line instead of squeezing the message.
        child: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 8,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 150, maxWidth: 520),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(s.status == SessStatus.failed ? Icons.error_outline : Icons.link_off, color: p.red),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(s.status == SessStatus.failed ? (s.errorIn(l) ?? l['connFailed']) : l['connClosed'],
                      style: TextStyle(color: p.text, fontSize: 13.5)),
                ),
              ]),
            ),
            FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
              onPressed: _reconnect,
              child: Text(l['reconnect']),
            ),
          ],
        ),
      ),
    );
  }
}

/// Second terminal shown next to the main one on wide screens.
class SplitPane extends StatefulWidget {
  const SplitPane({super.key, required this.session, required this.theme, required this.fontSize, required this.onClose});
  final TermSession session;
  final TerminalTheme theme;
  final double fontSize;
  final VoidCallback onClose;
  @override
  State<SplitPane> createState() => _SplitPaneState();
}

class _SplitPaneState extends State<SplitPane> {
  final controller = TerminalController();
  final focus = FocusNode();

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final st = Store.i.settings;
    final l = S.of(context);
    final light = widget.theme.background.computeLuminance() > 0.5;
    final fg = light ? const Color(0xFF24292F) : const Color(0xFFE6EBF7);
    final p = context.pal;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => Column(children: [
        Container(
          height: 34,
          color: light ? const Color(0xFFF0F2F6) : Color.lerp(widget.theme.background, Colors.white, 0.06),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: switch (s.status) {
                  SessStatus.connected => p.green,
                  SessStatus.connecting => p.amber,
                  _ => p.red,
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(hostTitle(s.host),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13)),
            ),
            if (s.status == SessStatus.failed || s.status == SessStatus.closed)
              TextButton(
                onPressed: () {
                  s.passwordPrompt ??= passwordPrompt;
                  s.reconnect(hostKeyPrompt);
                },
                child: Text(l['reconnect']),
              ),
            IconButton(
              key: const ValueKey('split-close'),
              tooltip: l['close'],
              iconSize: 18,
              color: fg,
              icon: const Icon(Icons.close),
              onPressed: widget.onClose,
            ),
          ]),
        ),
        Expanded(
          child: Listener(
           onPointerUp: (e) => copyOnMouseUp(e, controller, s.terminal),
           child: terminalCopyActions(controller, s.terminal, TerminalView(
            s.terminal,
            controller: controller,
            focusNode: focus,
            theme: widget.theme,
            onSecondaryTapUp: copyOnSelectActive
                ? (d, _) async {
                    if (HardwareKeyboard.instance.isShiftPressed) return;
                    final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
                    if (t != null && t.isNotEmpty) s.terminal.paste(t);
                  }
                : null,
            shortcuts: terminalShortcuts(),
                        // Windows: read keys straight from the keyboard; the IME text
                        // channel can drop typing there.
                        hardwareKeyboardOnly: isDesktop,
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
            cursorType: cursorTypeFor(st.cursor),
            textStyle: TerminalStyle(
              fontSize: widget.fontSize,
              fontFamily: terminalFont(s.host.termFont ?? st.font),
              fontFamilyFallback: const ['monospace', 'Vazirmatn', 'Noto Color Emoji'],
            ),
           )),
          ),
        ),
      ]),
    );
  }
}
