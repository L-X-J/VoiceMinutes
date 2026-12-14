import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Flutter Web may report an empty composing range while a browser IME
/// candidate is active. Keep only the composition state for the open route.
class CompositionGuard {
  CompositionGuard() {
    for (final entry in _listeners.entries) {
      web.window.addEventListener(entry.key, entry.value, true.toJS);
    }
  }

  bool _composing = false;
  bool get active {
    if (_composing) return true;
    // The engine consumes keydown synchronously in window's capture phase.
    // When exposed, consult *that* event for browsers that end composition
    // just before the confirming keydown. Do not subscribe to keystrokes.
    final event = web.window.event;
    if (event == null || !event.isA<web.KeyboardEvent>()) return false;
    final key = event as web.KeyboardEvent;
    return key.isComposing || key.keyCode == 229;
  }

  late final _listeners = <String, JSFunction>{
    'compositionstart': ((web.Event _) {
      _composing = true;
    }).toJS,
    'compositionend': _reset.toJS,
    'blur': _reset.toJS,
  };

  void _reset(web.Event _) {
    _composing = false;
  }

  void dispose() {
    for (final entry in _listeners.entries) {
      web.window.removeEventListener(entry.key, entry.value, true.toJS);
    }
  }
}
