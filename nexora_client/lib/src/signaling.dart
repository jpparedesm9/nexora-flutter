// The WebSocket to the room: heartbeat, reconnection and when to stop trying (the Nexora protocol;
// the web client's signaling.ts). The token travels only as a subprotocol, and no error of the socket leaves this
// file: its text may quote it.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'ports.dart';
import 'state.dart';

const _protocol = 'nexora.v1';
const _pingEvery = Duration(seconds: 20);
const _pongWithin = Duration(seconds: 10);

/// An attempt not welcomed by then (hung while connecting, say) is a lost socket.
const _welcomedWithin = Duration(seconds: 10);

/// Waits between attempts, in milliseconds; the last one repeats.
const _retryAfterMs = [500, 1000, 2000, 4000, 8000];

/// Up to this is added at random to the first wait: a deploy cuts a whole class at once, and it must not return at once.
const _firstJitterMs = 1000;

/// Without a welcome for this long, it is over (the room keeps a dropped participant this long).
const _giveUpAfter = Duration(seconds: 30);
const _maxFailuresNeverWelcomed = 3;

class Signaling {
  /// Only the host and port of [server] count. Throws a [FormatException] if there is none.
  Signaling({
    required String server,
    required this._token,
    required this._openSocket,
    required this._probe,
    required this._onMessage,
    required this._onDown,
    required this._onGone,
    double Function()? random,
  })  : _server = _parseServer(server),
        _random = random ?? Random().nextDouble;

  final Uri _server;
  final String _token;
  final OpenSocket _openSocket;
  final Probe _probe;
  final void Function(Map<String, dynamic> message) _onMessage;

  /// The socket was lost; another attempt follows.
  final void Function() _onDown;

  /// Final: nothing else is reported after it.
  final void Function(LeftReason reason, ErrorCode? code) _onGone;
  final double Function() _random;

  RoomSocket? _socket;
  int _attempt = 0; // events of any other attempt are ignored
  int _network = 0; // grows each time the network changes
  bool _started = false;
  bool _done = false; // stopped or gone
  bool _everWelcomed = false;
  int _failures = 0; // sockets lost since the last welcome
  Timer? _heartbeat;
  Timer? _pong;
  Timer? _welcome;
  Timer? _retry;
  Timer? _giveUp;

  void start() {
    if (_started || _done) return;
    _started = true;
    _armGiveUp();
    _connect();
  }

  /// False while there is no open socket: the message is not queued.
  bool send(Map<String, dynamic> message) {
    final socket = _socket;
    if (socket == null || !socket.isOpen) return false;
    socket.send(jsonEncode(message));
    return true;
  }

  /// The network changed: the socket, if any, goes through a path that is gone. Connects again without waiting.
  void reconnectNow() {
    if (!_started || _done) return;
    _network++;
    _retry?.cancel();
    _release();
    _failures = 0;
    _armGiveUp(); // keeps counting if it already was
    if (_everWelcomed) _onDown();
    if (!_done) _connect();
  }

  /// Closes for good, reporting nothing.
  void stop() => _end();

  void _release() {
    _heartbeat?.cancel();
    _pong?.cancel();
    _welcome?.cancel();
    _attempt++;
    final socket = _socket;
    _socket = null;
    socket?.close();
  }

  void _end() {
    _done = true;
    _retry?.cancel();
    _giveUp?.cancel();
    _giveUp = null;
    _release();
  }

  void _fail(ErrorCode code) {
    if (_done) return;
    _end();
    _onGone(LeftReason.error, code);
  }

  void _armGiveUp() => _giveUp ??= Timer(_giveUpAfter, () => _fail(ErrorCode.unreachable));

  /// A refused upgrade (401, 402, 403) says nothing about why: a server that answers refused the token.
  void _checkHealth() {
    final network = _network;
    void conclude(ErrorCode code) {
      // An answer about a network that is gone says nothing.
      if (network == _network) _fail(code);
    }

    Future.sync(() => _probe(_url('http', '/health'))).then(
      (_) => conclude(ErrorCode.tokenRejected),
      onError: (Object _) => conclude(ErrorCode.unreachable),
    );
  }

  void _lost() {
    _release();
    _failures++;
    if (!_everWelcomed && _failures >= _maxFailuresNeverWelcomed) return _checkHealth();
    var wait = _retryAfterMs[min(_failures, _retryAfterMs.length) - 1];
    if (_failures == 1) wait += (_random() * _firstJitterMs).floor();
    _retry = Timer(Duration(milliseconds: wait), _connect);
    _armGiveUp();
    _onDown(); // last: the listener may stop us
  }

  void _beat() {
    _socket?.send('ping');
    _pong = Timer(_pongWithin, _lost); // not waiting for the close event of a dead socket
  }

  void _connect() {
    final attempt = ++_attempt;
    var welcomed = false; // on this socket
    var refused = false; // an error instead of a welcome: closed with 1008, the room is full

    final events = SocketEvents(
      onOpen: () {
        if (attempt == _attempt) _heartbeat = Timer.periodic(_pingEvery, (_) => _beat());
      },
      onMessage: (data) {
        if (attempt != _attempt) return;
        if (data == 'pong') {
          _pong?.cancel();
          return;
        }
        final message = _parseMessage(data);
        if (message == null) return;
        switch (message['t']) {
          case 'welcome':
            welcomed = _everWelcomed = true;
            _failures = 0;
            _welcome?.cancel();
            _giveUp?.cancel();
            _giveUp = null;
          case 'error' when !welcomed:
            refused = true;
          case 'closed':
            _end(); // first: whatever the listener does, `onGone` follows and nothing retries
            try {
              _onMessage(message);
            } finally {
              _onGone(LeftReason.values.asNameMap()[message['reason']] ?? LeftReason.error, null);
            }
            return;
        }
        _onMessage(message);
      },
      onClose: (code) {
        if (attempt != _attempt) return;
        if (refused && code == 1008) {
          _fail(ErrorCode.roomFull);
        } else {
          _lost();
        }
      },
    );

    _welcome = Timer(_welcomedWithin, _lost);
    final RoomSocket socket;
    try {
      socket = _openSocket(_url('ws', '/v1/rooms/ws'), [_protocol, _token], events);
    } catch (_) {
      _lost();
      return;
    }
    if (attempt == _attempt) {
      _socket = socket;
    } else {
      socket.close(); // it was given up while opening
    }
  }

  /// `ws` or `http` on the server's host, with TLS unless it is this machine.
  Uri _url(String scheme, String path) => Uri(
        scheme: _server.host == 'localhost' ? scheme : '${scheme}s',
        host: _server.host,
        port: _server.hasPort ? _server.port : null,
        path: path,
      );
}

Uri _parseServer(String server) {
  final uri = Uri.tryParse(server);
  if (uri == null || uri.host.isEmpty) throw const FormatException('invalid server URL');
  return uri;
}

/// The room is ours: anything that is not one of its messages is dropped.
Map<String, dynamic>? _parseMessage(String data) {
  try {
    final value = jsonDecode(data);
    return value is Map<String, dynamic> && value['t'] is String ? value : null;
  } on FormatException {
    return null;
  }
}
