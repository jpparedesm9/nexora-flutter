// The socket and the health check of dart:io, against a server on this machine.
import 'dart:async';
import 'dart:io';

import 'package:nexora_client/io.dart';
import 'package:test/test.dart';

/// What a socket reported.
class Seen {
  final opened = Completer<void>();
  final closed = Completer<int?>();
  final messages = StreamController<String>();

  SocketEvents get events =>
      SocketEvents(onOpen: opened.complete, onMessage: messages.add, onClose: closed.complete);
}

void main() {
  late HttpServer server;
  late List<String> offered;
  late Completer<int?> serverSawClose;

  Uri at(String scheme, String path) => Uri.parse('$scheme://127.0.0.1:${server.port}$path');

  setUp(() async {
    offered = [];
    serverSawClose = Completer();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path != '/v1/rooms/ws') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request, protocolSelector: (List<String> protocols) {
        offered = protocols;
        return protocols.first;
      });
      socket.listen((data) => socket.add('echo $data'), onDone: () => serverSawClose.complete(socket.closeCode));
    });
  });

  tearDown(() => server.close(force: true));

  test('connects with the subprotocols, carries text both ways and closes', () async {
    final seen = Seen();
    final socket = openIoSocket(at('ws', '/v1/rooms/ws'), ['nexora.v1', 'the-token'], seen.events);
    expect(socket.isOpen, isFalse);
    socket.send('too early'); // dropped, not an error
    await seen.opened.future;
    expect(offered, ['nexora.v1', 'the-token']);
    expect(socket.isOpen, isTrue);
    socket.send('ping');
    expect(await seen.messages.stream.first, 'echo ping');
    socket.close();
    expect(socket.isOpen, isFalse);
    expect(await serverSawClose.future, WebSocketStatus.normalClosure);
  });

  test('reports a refused connection as closed, without a reason that could quote the token', () async {
    final seen = Seen();
    openIoSocket(at('ws', '/elsewhere'), ['nexora.v1', 'the-token'], seen.events);
    expect(await seen.closed.future, isNull);
    expect(seen.opened.isCompleted, isFalse);
  });

  test('closes a connection that arrives after it was given up', () async {
    final seen = Seen();
    openIoSocket(at('ws', '/v1/rooms/ws'), ['nexora.v1'], seen.events).close();
    expect(await serverSawClose.future, WebSocketStatus.normalClosure);
    expect(seen.opened.isCompleted, isFalse);
  });

  test('the health check completes when a server answers, whatever it says', () async {
    await ioProbe(at('http', '/health'));
  });

  test('the health check throws when nothing answers', () async {
    final url = at('http', '/health');
    await server.close(force: true);
    await expectLater(ioProbe(url), throwsA(isA<Exception>()));
  });
}
