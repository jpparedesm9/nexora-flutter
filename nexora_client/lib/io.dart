/// The WebSocket and the health check of dart:io, for [OpenSocket] and [Probe].
library;

import 'dart:async';
import 'dart:io';

import 'src/ports.dart';

export 'src/ports.dart' show OpenSocket, Probe, RoomSocket, SocketEvents;

const _probeWithin = Duration(seconds: 10);

RoomSocket openIoSocket(Uri url, List<String> protocols, SocketEvents events) => _IoSocket(url, protocols, events);

/// Completes if a server answers at [url], whatever it says; throws if nothing does.
Future<void> ioProbe(Uri url) async {
  final client = HttpClient()..connectionTimeout = _probeWithin;
  try {
    final request = await client.getUrl(url);
    final response = await request.close().timeout(_probeWithin);
    await response.drain<void>();
  } finally {
    client.close(force: true);
  }
}

class _IoSocket implements RoomSocket {
  _IoSocket(Uri url, List<String> protocols, this._events) {
    unawaited(_connect(url, protocols));
  }

  final SocketEvents _events;
  WebSocket? _socket;
  bool _closed = false;

  Future<void> _connect(Uri url, List<String> protocols) async {
    final WebSocket socket;
    try {
      socket = await WebSocket.connect(url.toString(), protocols: protocols);
    } catch (_) {
      // The error may quote the token: its text goes no further.
      _events.onClose(null);
      return;
    }
    if (_closed) {
      unawaited(socket.close(WebSocketStatus.normalClosure));
      return;
    }
    _socket = socket;
    socket.listen(
      (data) {
        if (data is String) _events.onMessage(data);
      },
      onError: (Object _) {}, // `onDone` follows
      onDone: () => _events.onClose(socket.closeCode),
    );
    _events.onOpen();
  }

  @override
  bool get isOpen => !_closed && _socket?.readyState == WebSocket.open;

  @override
  void send(String data) {
    if (isOpen) _socket!.add(data);
  }

  @override
  void close() {
    _closed = true;
    unawaited(_socket?.close(WebSocketStatus.normalClosure));
  }
}
