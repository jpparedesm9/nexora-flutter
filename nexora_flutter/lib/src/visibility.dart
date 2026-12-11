// Whether the app is in sight. Out of it, no video is worth receiving.
import 'package:flutter/widgets.dart';

/// Whether [state] means the app is seen; null when it says nothing new. `inactive` is a dialog or the control centre
/// over an app that is still seen, and `detached` an app on its way out.
bool? visibleIn(AppLifecycleState state) => switch (state) {
      AppLifecycleState.resumed => true,
      AppLifecycleState.hidden || AppLifecycleState.paused => false,
      AppLifecycleState.inactive || AppLifecycleState.detached => null,
    };

/// Tells [onChange] how things are now, and each time the app goes out of sight or comes back. Returns how to stop.
void Function() watchAppVisibility(void Function(bool visible) onChange) {
  final listener = AppLifecycleListener(
    onStateChange: (state) {
      final visible = visibleIn(state);
      if (visible != null) onChange(visible);
    },
  );
  final now = WidgetsBinding.instance.lifecycleState;
  onChange(now == null ? true : visibleIn(now) ?? true);
  return listener.dispose;
}
