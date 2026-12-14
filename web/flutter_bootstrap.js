{{flutter_js}}
{{flutter_build_config}}
window.addEventListener('flutter-first-frame', () => {
  document.getElementById('launch')?.remove();
}, {once: true});
_flutter.loader.load({config: {fontFallbackBaseUrl: '/fonts/'}});
