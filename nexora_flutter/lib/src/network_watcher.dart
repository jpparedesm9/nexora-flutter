// Tells when the phone moved to another network, so the client reconnects without waiting for the old one to time out.
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

class NetworkWatcher {
  /// [current] is the network now and [changes] what comes after. [onChange] is called when the phone is on a network
  /// other than the one before; losing the network is not a change to act on, getting one back is.
  NetworkWatcher({
    required Future<List<ConnectivityResult>> current,
    required Stream<List<ConnectivityResult>> changes,
    required void Function() onChange,
  }) {
    _subscription = changes.listen(
      (results) {
        final now = results.toSet();
        final before = _last;
        _last = now;
        if (before == null || (before.length == now.length && before.containsAll(now))) return;
        if (now.every((result) => result == ConnectivityResult.none)) return;
        onChange();
      },
      onError: (Object _) {},
    );
    current.then<void>(
      (results) {
        _last ??= results.toSet(); // an event that came first is newer
      },
      onError: (Object _) {},
    );
  }

  late final StreamSubscription<List<ConnectivityResult>> _subscription;
  Set<ConnectivityResult>? _last;

  void dispose() => unawaited(_subscription.cancel());
}
