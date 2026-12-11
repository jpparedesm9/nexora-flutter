// Test doubles of what the room and the phone provide. tool/conformance_driver.dart uses them too, so nothing here
// imports package:test.
import 'dart:async';
import 'dart:convert';

import 'package:nexora_client/src/ports.dart';
import 'package:nexora_client/src/state.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

/// Holds the next call of one operation until the test lets it go.
class Gate {
  final _reached = Completer<void>();
  final _done = Completer<void>();

  Future<void> get reached => _reached.future;
  void release() => _done.complete();
  void fail() => _done.completeError(StateError('failed on purpose'));
}

class FakeTrack implements MediaStreamTrack {
  FakeTrack(this.id, [this.kind = 'audio']);

  @override
  final String id;

  @override
  final String kind;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeMicrophone implements MicrophoneHandle {
  FakeMicrophone([int n = 1]) : track = FakeTrack('mic-$n');

  @override
  final FakeTrack track;
  int releases = 0;

  bool get released => releases > 0;

  @override
  Future<void> release() async => releases++;
}

/// The phone's camera: one track for as long as it is open, whichever way it faces.
class FakeCamera implements CameraHandle {
  FakeCamera([int n = 1, this.facing = CameraFacing.front])
      : track = FakeTrack('cam-$n', 'video'),
        stream = FakeStream('cam-stream-$n');

  @override
  final FakeTrack track;

  @override
  final FakeStream stream;

  @override
  CameraFacing facing;
  int releases = 0;
  int flips = 0;

  /// A phone with one camera.
  bool failFlip = false;

  bool get released => releases > 0;

  @override
  Future<void> release() async => releases++;

  @override
  Future<void> flip() async {
    if (failFlip) throw StateError('only one camera');
    flips++;
    facing = facing == CameraFacing.front ? CameraFacing.back : CameraFacing.front;
  }
}

class FakeSender implements RTCRtpSender {
  FakeSender(this._track, [List<RTCRtpEncoding>? encodings]) : encodings = encodings ?? [RTCRtpEncoding()];

  MediaStreamTrack? _track;

  /// One per layer it sends.
  List<RTCRtpEncoding> encodings;

  @override
  MediaStreamTrack? get track => _track;

  @override
  Future<void> replaceTrack(MediaStreamTrack? track) async => _track = track;

  /// Whether its encodings are on. A phone goes on sending silence from a sender with no track until they are off.
  bool get sending => encodings.every((encoding) => encoding.active);

  @override
  RTCRtpParameters get parameters => RTCRtpParameters(encodings: encodings);

  @override
  Future<bool> setParameters(RTCRtpParameters parameters) async {
    encodings = parameters.encodings!;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeReceiver implements RTCRtpReceiver {
  FakeReceiver(this.track);

  @override
  final FakeTrack track;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeStream implements MediaStream {
  FakeStream(this.id);

  @override
  final String id;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeTransceiver implements RTCRtpTransceiver {
  FakeTransceiver(this.sender, this.kind, {FakeTrack? received, this.init, this._note})
      : receiver = FakeReceiver(received ?? FakeTrack('unused'));

  @override
  final FakeSender sender;
  final RTCRtpMediaType? kind;

  /// What it was added with.
  final RTCRtpTransceiverInit? init;
  final void Function(String op)? _note;

  /// The codecs it was told to prefer, in order; null: never told.
  List<RTCRtpCodecCapability>? codecPreferences;

  @override
  Future<void> setCodecPreferences(List<RTCRtpCodecCapability> codecs) async {
    _note?.call('setCodecPreferences');
    codecPreferences = codecs;
  }

  @override
  final FakeReceiver receiver;

  /// Empty until the local description is applied, as on a phone.
  @override
  String mid = '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Just enough of a peer connection: it writes what is asked of it down in [ops] (a transceiver that is added, with
/// its kind: `addTransceiver:video`), offers one audio section per
/// transceiver and answers one per `a=mid` of the offer. An offer it is given gets a receiving transceiver per section,
/// whose track `rtc-<mid>` is told with `onTrack` on the stream `stream-<mid>`.
class FakePeerConnection implements RTCPeerConnection {
  FakePeerConnection(this.configuration, {this.autoConnect = false, this.lateTracks = false, Map<String, Gate>? gates})
      : _gates = gates ?? {};

  final Map<String, dynamic> configuration;

  /// `onTrack` waits for [fireTracks], as when a phone tells after the fact.
  final bool lateTracks;
  final _untold = <RTCTrackEvent>[];

  @override
  Function(RTCTrackEvent event)? onTrack;

  void fireTracks() {
    final events = [..._untold];
    _untold.clear();
    for (final event in events) {
      onTrack?.call(event);
    }
  }

  /// Reports `connected` once both descriptions are in.
  final bool autoConnect;
  final Map<String, Gate> _gates;

  final ops = <String>[];
  final offerConstraints = <Map<String, dynamic>?>[];

  /// Operations that throw.
  final failOn = <String>{};
  final transceivers_ = <FakeTransceiver>[];
  int iceRestarts = 0;
  int closeCalls = 0;
  int _descriptions = 0;
  RTCSessionDescription? local;
  RTCSessionDescription? remote;
  RTCPeerConnectionState? _state;

  @override
  Function(RTCPeerConnectionState state)? onConnectionState;

  @override
  RTCPeerConnectionState? get connectionState => _state;

  /// The connection tells how it is doing.
  void emit(RTCPeerConnectionState state) {
    _state = state;
    onConnectionState?.call(state);
  }

  /// [as] is what is written down, when it says more than the name of the operation.
  Future<void> _op(String name, {String? as}) async {
    ops.add(as ?? name);
    final gate = _gates.remove(name);
    if (gate != null) {
      gate._reached.complete();
      await gate._done.future;
    }
    if (failOn.contains(name)) throw StateError('$name failed on purpose');
  }

  /// One section per mid, of video where [video] says so (the room checks that a camera has a video section).
  String _sdp(Iterable<String> mids, {String? ufrag, bool Function(String mid)? video}) => [
        'v=0',
        for (final mid in mids) ...[
          if (video?.call(mid) ?? false) 'm=video 9 UDP/TLS/RTP/SAVPF 96' else 'm=audio 9 UDP/TLS/RTP/SAVPF 111',
          'a=mid:$mid',
          if (ufrag != null) 'a=ice-ufrag:$ufrag',
          if (video?.call(mid) ?? false) 'a=rtpmap:96 VP8/90000' else ...[
            'a=rtpmap:111 opus/48000/2',
            'a=fmtp:111 minptime=10;useinbandfec=1',
          ],
        ],
        '',
      ].join('\r\n');

  @override
  Future<RTCSessionDescription> createOffer([Map<String, dynamic>? constraints]) async {
    offerConstraints.add(constraints);
    await _op('createOffer');
    // flutter_webrtc restarts ICE only when asked in this form.
    final mandatory = constraints?['mandatory'];
    if (mandatory is Map && mandatory['IceRestart'] == true) iceRestarts++;
    return RTCSessionDescription(
        _sdp(
          [for (var i = 0; i < transceivers_.length; i++) '$i'],
          ufrag: 'u$iceRestarts',
          video: (mid) => transceivers_[int.parse(mid)].kind == RTCRtpMediaType.RTCRtpMediaTypeVideo,
        ),
        'offer');
  }

  List<String> _mids(String? sdp) => [
        for (final line in (sdp ?? '').split('\r\n'))
          if (line.startsWith('a=mid:')) line.substring('a=mid:'.length),
      ];

  @override
  Future<RTCSessionDescription> createAnswer([Map<String, dynamic>? constraints]) async {
    await _op('createAnswer');
    return RTCSessionDescription(_sdp(_mids(remote?.sdp)), 'answer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    await _op('setLocalDescription');
    local = description;
    for (var i = 0; i < transceivers_.length; i++) {
      if (transceivers_[i].mid.isEmpty) transceivers_[i].mid = '$i';
    }
    _described();
  }

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    await _op('setRemoteDescription');
    remote = description;
    if (description.type == 'offer') {
      for (final mid in _mids(description.sdp)) {
        var transceiver = transceivers_.where((t) => t.mid == mid).firstOrNull;
        if (transceiver == null) {
          transceiver = FakeTransceiver(FakeSender(null), null, received: FakeTrack('rtc-$mid', 'video'))..mid = mid;
          transceivers_.add(transceiver);
        }
        final event = RTCTrackEvent(track: transceiver.receiver.track, streams: [FakeStream('stream-$mid')]);
        if (lateTracks) {
          _untold.add(event);
        } else {
          onTrack?.call(event);
        }
      }
    }
    _described();
  }

  void _described() {
    if (++_descriptions == 2 && autoConnect) {
      scheduleMicrotask(() {
        if (closeCalls == 0) emit(RTCPeerConnectionState.RTCPeerConnectionStateConnected);
      });
    }
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async => local;

  @override
  Future<RTCRtpTransceiver> addTransceiver(
      {MediaStreamTrack? track, RTCRtpMediaType? kind, RTCRtpTransceiverInit? init}) async {
    final video = kind == RTCRtpMediaType.RTCRtpMediaTypeVideo;
    await _op('addTransceiver', as: 'addTransceiver:${video ? 'video' : 'audio'}');
    final transceiver = FakeTransceiver(FakeSender(track, init?.sendEncodings), kind, init: init, note: ops.add);
    transceivers_.add(transceiver);
    return transceiver;
  }

  @override
  Future<List<RTCRtpTransceiver>> getTransceivers() async => [...transceivers_];

  /// What its statistics say, read anew each time; without it, nothing.
  List<StatsReport> Function()? readStats;
  int statsCalls = 0;

  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) async {
    statsCalls++;
    return readStats?.call() ?? const [];
  }

  @override
  Future<void> close() async => closeCalls++;

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records every connection it creates.
class FakePeers {
  FakePeers({this.autoConnect = false});

  final bool autoConnect;
  final all = <FakePeerConnection>[];
  final _gates = <String, Gate>{};

  /// While true, creating a connection throws.
  bool failCreate = false;

  /// Connections created from now on tell their tracks only when asked.
  bool lateTracks = false;

  /// While set, a connection being created waits for it.
  Completer<void>? creating;

  FakePeerConnection get last => all.last;

  /// Holds the next call of [op] on any connection.
  Gate hold(String op) => _gates[op] = Gate();

  Future<RTCPeerConnection> create(Map<String, dynamic> configuration) async {
    if (failCreate) throw StateError('no connection');
    await creating?.future;
    final peer = FakePeerConnection(configuration, autoConnect: autoConnect, lateTracks: lateTracks, gates: _gates);
    all.add(peer);
    return peer;
  }
}

/// An offer of the room with one section per mid. [tracks] (mid to trackId) says what each carries; without it the
/// sections are those of [mids], carrying `trk-<mid>`.
Map<String, dynamic> offerMessage(String offerId,
    {List<String> mids = const ['0'], Map<String, String>? tracks, bool newSession = false}) {
  final carried = tracks ?? {for (final mid in mids) mid: 'trk-$mid'};
  return {
    't': 'offer',
    'offerId': offerId,
    'sdp': [
      'v=0',
      for (final mid in carried.keys) ...['m=audio 9 UDP/TLS/RTP/SAVPF 111', 'a=mid:$mid', 'a=sendonly'],
      '',
    ].join('\r\n'),
    'tracks': [
      for (final MapEntry(key: mid, value: trackId) in carried.entries) {'trackId': trackId, 'mid': mid},
    ],
    'newSession': newSession,
  };
}

/// A socket the test drives by hand. `close()` only starts closing: `drop()` delivers the close event.
class FakeSocket implements RoomSocket {
  FakeSocket(this.url, this.protocols, this.events);

  final Uri url;
  final List<String> protocols;
  final SocketEvents events;
  final sent = <String>[];
  int closeCalls = 0;
  bool _open = false;

  /// Whether the room answers the heartbeat, for tests that last longer than a silent socket is kept.
  bool answersPings = false;

  bool get closed => closeCalls > 0;
  int get pings => sent.where((data) => data == 'ping').length;

  /// What the client sent, without the heartbeat.
  List<Map<String, dynamic>> get messages => [
        for (final data in sent)
          if (data != 'ping') jsonDecode(data) as Map<String, dynamic>,
      ];

  @override
  bool get isOpen => _open;

  @override
  void send(String data) {
    sent.add(data);
    if (data == 'ping' && answersPings) scheduleMicrotask(() => receive('pong'));
  }

  @override
  void close() {
    closeCalls++;
    _open = false;
  }

  void open() {
    _open = true;
    events.onOpen();
  }

  /// What the room sends: strings as they are, anything else as JSON.
  void receive(Object data) => events.onMessage(data is String ? data : jsonEncode(data));

  void drop([int code = 1006]) {
    _open = false;
    events.onClose(code);
  }
}

/// Records every socket it opens.
class FakeSockets {
  final all = <FakeSocket>[];

  RoomSocket opener(Uri url, List<String> protocols, SocketEvents events) {
    final socket = FakeSocket(url, protocols, events);
    all.add(socket);
    return socket;
  }

  FakeSocket get last => all.last;
}

/// Everything the client asks of the device it runs on.
class FakePhone {
  FakePhone({bool autoConnect = false, this._now = DateTime.now, this.noCamera = false})
      : peers = FakePeers(autoConnect: autoConnect);

  final DateTime Function() _now;
  final FakePeers peers;
  final sockets = FakeSockets();

  /// Every microphone ever opened.
  final microphones = <FakeMicrophone>[];
  int get openMicrophones => microphones.where((mic) => !mic.released).length;

  /// While set, opening the microphone waits for it, as when the phone asks for permission.
  Completer<void>? microphoneGate;

  /// While set, opening the microphone fails this way.
  MicrophoneFailure? refuseMicrophone;

  /// Every camera ever opened, and which way each was asked to look.
  final cameras = <FakeCamera>[];
  final facings = <CameraFacing>[];
  int get openCameras => cameras.where((camera) => !camera.released).length;

  /// A device that cannot open a camera at all.
  final bool noCamera;

  /// While set, opening the camera waits for it, as when the phone asks for permission.
  Completer<void>? cameraGate;

  /// While set, opening the camera fails this way.
  CameraFailure? refuseCamera;

  /// What the meter reads.
  double level = 0;
  int openMeters = 0;

  NexoraPorts get ports => NexoraPorts(
        openSocket: sockets.opener,
        probe: (_) async {},
        createPeerConnection: peers.create,
        openMicrophone: _openMicrophone,
        openCamera: noCamera ? null : _openCamera,
        videoCodecs: () async {
          final all = [RTCRtpCodecCapability(mimeType: 'video/VP8', clockRate: 90000)];
          return (sends: all, receives: all);
        },
        createMeter: (_) {
          openMeters++;
          return _FakeMeter(this);
        },
        now: _now,
      );

  Future<MicrophoneHandle> _openMicrophone() async {
    await microphoneGate?.future;
    final refusal = refuseMicrophone;
    if (refusal != null) throw MicrophoneException(refusal);
    final mic = FakeMicrophone(microphones.length + 1);
    microphones.add(mic);
    return mic;
  }
}

extension on FakePhone {
  Future<CameraHandle> _openCamera(CameraFacing facing) async {
    facings.add(facing);
    await cameraGate?.future;
    final refusal = refuseCamera;
    if (refusal != null) throw CameraException(refusal);
    final camera = FakeCamera(cameras.length + 1, facing);
    cameras.add(camera);
    return camera;
  }
}

class _FakeMeter implements LevelMeter {
  _FakeMeter(this._phone);

  final FakePhone _phone;

  @override
  double level() => _phone.level;

  @override
  void close() => _phone.openMeters--;
}

/// A well-formed participant id.
String ptc(int n) => 'ptc_${'$n'.padLeft(26, '0')}';

Map<String, dynamic> participantJson(int n, {String role = 'participant', String? name}) => {
      'participantId': ptc(n),
      'name': name ?? 'Person $n',
      'role': role,
    };

Map<String, dynamic> trackJson(String trackId, int owner, {String kind = 'audio', bool muted = false}) => {
      'trackId': trackId,
      'participantId': ptc(owner),
      'kind': kind,
      'muted': muted,
    };

Map<String, dynamic> welcomeMessage({
  int self = 1,
  List<Map<String, dynamic>> others = const [],
  List<Map<String, dynamic>> tracks = const [],
  List<String> hands = const [],
  List<Object?> iceServers = const [],
  bool resumed = false,
  Map<String, Object?> meeting = const {},
  List<Map<String, Object?>>? grants,
  String? recording,
}) =>
    {
      't': 'welcome',
      'self': participantJson(self),
      'meeting': {
        'title': 'Class',
        'pageSize': 4,
        'permissions': {'canUnmute': true, 'canVideo': false, 'canShareScreen': true, 'canChat': false},
        'screenCodec': 'vp9',
        ...meeting,
      },
      'participants': others,
      'tracks': tracks,
      'hands': hands,
      'iceServers': iceServers,
      'resumed': resumed,
      'grants': ?grants,
      'recording': ?recording,
    };
