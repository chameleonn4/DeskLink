import 'package:flutter/services.dart';

/// 将 Flutter 物理键码精确映射为共享协议标准 DOM KeyboardEvent.code
/// 支持在 iPadOS / iOS / macOS 上将 Command 键智能映射为 Windows ControlLeft
String? physicalKeyToDomCode(
  PhysicalKeyboardKey key, {
  required bool mapCommandToControl,
}) {
  if (mapCommandToControl) {
    if (key == PhysicalKeyboardKey.metaLeft) return 'ControlLeft';
    if (key == PhysicalKeyboardKey.metaRight) return 'ControlRight';
  }
  return _keyMap[key];
}

final Map<PhysicalKeyboardKey, String> _keyMap = {
  // Letters
  PhysicalKeyboardKey.keyA: 'KeyA',
  PhysicalKeyboardKey.keyB: 'KeyB',
  PhysicalKeyboardKey.keyC: 'KeyC',
  PhysicalKeyboardKey.keyD: 'KeyD',
  PhysicalKeyboardKey.keyE: 'KeyE',
  PhysicalKeyboardKey.keyF: 'KeyF',
  PhysicalKeyboardKey.keyG: 'KeyG',
  PhysicalKeyboardKey.keyH: 'KeyH',
  PhysicalKeyboardKey.keyI: 'KeyI',
  PhysicalKeyboardKey.keyJ: 'KeyJ',
  PhysicalKeyboardKey.keyK: 'KeyK',
  PhysicalKeyboardKey.keyL: 'KeyL',
  PhysicalKeyboardKey.keyM: 'KeyM',
  PhysicalKeyboardKey.keyN: 'KeyN',
  PhysicalKeyboardKey.keyO: 'KeyO',
  PhysicalKeyboardKey.keyP: 'KeyP',
  PhysicalKeyboardKey.keyQ: 'KeyQ',
  PhysicalKeyboardKey.keyR: 'KeyR',
  PhysicalKeyboardKey.keyS: 'KeyS',
  PhysicalKeyboardKey.keyT: 'KeyT',
  PhysicalKeyboardKey.keyU: 'KeyU',
  PhysicalKeyboardKey.keyV: 'KeyV',
  PhysicalKeyboardKey.keyW: 'KeyW',
  PhysicalKeyboardKey.keyX: 'KeyX',
  PhysicalKeyboardKey.keyY: 'KeyY',
  PhysicalKeyboardKey.keyZ: 'KeyZ',

  // Digits
  PhysicalKeyboardKey.digit0: 'Digit0',
  PhysicalKeyboardKey.digit1: 'Digit1',
  PhysicalKeyboardKey.digit2: 'Digit2',
  PhysicalKeyboardKey.digit3: 'Digit3',
  PhysicalKeyboardKey.digit4: 'Digit4',
  PhysicalKeyboardKey.digit5: 'Digit5',
  PhysicalKeyboardKey.digit6: 'Digit6',
  PhysicalKeyboardKey.digit7: 'Digit7',
  PhysicalKeyboardKey.digit8: 'Digit8',
  PhysicalKeyboardKey.digit9: 'Digit9',

  // Function keys
  PhysicalKeyboardKey.f1: 'F1',
  PhysicalKeyboardKey.f2: 'F2',
  PhysicalKeyboardKey.f3: 'F3',
  PhysicalKeyboardKey.f4: 'F4',
  PhysicalKeyboardKey.f5: 'F5',
  PhysicalKeyboardKey.f6: 'F6',
  PhysicalKeyboardKey.f7: 'F7',
  PhysicalKeyboardKey.f8: 'F8',
  PhysicalKeyboardKey.f9: 'F9',
  PhysicalKeyboardKey.f10: 'F10',
  PhysicalKeyboardKey.f11: 'F11',
  PhysicalKeyboardKey.f12: 'F12',

  // Editing & Whitespace
  PhysicalKeyboardKey.backspace: 'Backspace',
  PhysicalKeyboardKey.tab: 'Tab',
  PhysicalKeyboardKey.enter: 'Enter',
  PhysicalKeyboardKey.numpadEnter: 'NumpadEnter',
  PhysicalKeyboardKey.escape: 'Escape',
  PhysicalKeyboardKey.space: 'Space',
  PhysicalKeyboardKey.capsLock: 'CapsLock',

  // Modifiers
  PhysicalKeyboardKey.shiftLeft: 'ShiftLeft',
  PhysicalKeyboardKey.shiftRight: 'ShiftRight',
  PhysicalKeyboardKey.controlLeft: 'ControlLeft',
  PhysicalKeyboardKey.controlRight: 'ControlRight',
  PhysicalKeyboardKey.altLeft: 'AltLeft',
  PhysicalKeyboardKey.altRight: 'AltRight',
  PhysicalKeyboardKey.metaLeft: 'MetaLeft',
  PhysicalKeyboardKey.metaRight: 'MetaRight',

  // Navigation
  PhysicalKeyboardKey.insert: 'Insert',
  PhysicalKeyboardKey.delete: 'Delete',
  PhysicalKeyboardKey.home: 'Home',
  PhysicalKeyboardKey.end: 'End',
  PhysicalKeyboardKey.pageUp: 'PageUp',
  PhysicalKeyboardKey.pageDown: 'PageDown',
  PhysicalKeyboardKey.arrowLeft: 'ArrowLeft',
  PhysicalKeyboardKey.arrowUp: 'ArrowUp',
  PhysicalKeyboardKey.arrowRight: 'ArrowRight',
  PhysicalKeyboardKey.arrowDown: 'ArrowDown',
  PhysicalKeyboardKey.printScreen: 'PrintScreen',

  // Punctuation
  PhysicalKeyboardKey.minus: 'Minus',
  PhysicalKeyboardKey.equal: 'Equal',
  PhysicalKeyboardKey.bracketLeft: 'BracketLeft',
  PhysicalKeyboardKey.bracketRight: 'BracketRight',
  PhysicalKeyboardKey.backslash: 'Backslash',
  PhysicalKeyboardKey.semicolon: 'Semicolon',
  PhysicalKeyboardKey.quote: 'Quote',
  PhysicalKeyboardKey.backquote: 'Backquote',
  PhysicalKeyboardKey.comma: 'Comma',
  PhysicalKeyboardKey.period: 'Period',
  PhysicalKeyboardKey.slash: 'Slash',

  // Numpad
  PhysicalKeyboardKey.numpad0: 'Numpad0',
  PhysicalKeyboardKey.numpad1: 'Numpad1',
  PhysicalKeyboardKey.numpad2: 'Numpad2',
  PhysicalKeyboardKey.numpad3: 'Numpad3',
  PhysicalKeyboardKey.numpad4: 'Numpad4',
  PhysicalKeyboardKey.numpad5: 'Numpad5',
  PhysicalKeyboardKey.numpad6: 'Numpad6',
  PhysicalKeyboardKey.numpad7: 'Numpad7',
  PhysicalKeyboardKey.numpad8: 'Numpad8',
  PhysicalKeyboardKey.numpad9: 'Numpad9',
  PhysicalKeyboardKey.numpadMultiply: 'NumpadMultiply',
  PhysicalKeyboardKey.numpadAdd: 'NumpadAdd',
  PhysicalKeyboardKey.numpadSubtract: 'NumpadSubtract',
  PhysicalKeyboardKey.numpadDecimal: 'NumpadDecimal',
  PhysicalKeyboardKey.numpadDivide: 'NumpadDivide',
};
