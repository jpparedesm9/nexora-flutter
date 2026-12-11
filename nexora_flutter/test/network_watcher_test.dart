import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora_flutter/nexora_flutter.dart';

void main() {
  late StreamController<List<ConnectivityResult>> changes;
  var calls = 0;

  setUp(() {
    changes = StreamController<List<ConnectivityResult>>(sync: true);
    calls = 0;
  });

  NetworkWatcher watch(Future<List<ConnectivityResult>> current) =>
      NetworkWatcher(current: current, changes: changes.stream, onChange: () => calls++);

  test('calls only when the network really changes', () async {
    watch(Future.value([ConnectivityResult.wifi]));
    await pumpEventQueue();
    changes.add([ConnectivityResult.wifi]); // the plugin repeats the current one
    expect(calls, 0);
    changes.add([ConnectivityResult.none]); // nothing to reconnect to
    expect(calls, 0);
    changes.add([ConnectivityResult.mobile]);
    changes.add([ConnectivityResult.mobile]);
    expect(calls, 1);
  });

  test('calls when the same network comes back after being gone', () async {
    watch(Future.value([ConnectivityResult.wifi]));
    await pumpEventQueue();
    changes.add([ConnectivityResult.none]);
    changes.add([ConnectivityResult.wifi]);
    expect(calls, 1);
  });

  test('takes the first event as the reference if it arrives before the answer', () async {
    final current = Completer<List<ConnectivityResult>>();
    watch(current.future);
    changes.add([ConnectivityResult.mobile]);
    current.complete([ConnectivityResult.wifi]);
    await pumpEventQueue();
    changes.add([ConnectivityResult.mobile]);
    expect(calls, 0);
  });

  test('says nothing once disposed', () async {
    final watcher = watch(Future.value([ConnectivityResult.wifi]));
    await pumpEventQueue();
    watcher.dispose();
    changes.add([ConnectivityResult.mobile]);
    expect(calls, 0);
  });

  test('goes on when the current network cannot be read', () async {
    watch(Future.error(StateError('no answer')));
    await pumpEventQueue();
    changes.add([ConnectivityResult.wifi]);
    changes.add([ConnectivityResult.mobile]);
    expect(calls, 1);
  });
}
