// Native IMEs expose their composing range directly to EditableText.
class CompositionGuard {
  bool get active => false;
  void dispose() {}
}
