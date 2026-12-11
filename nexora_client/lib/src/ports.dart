// What the client needs from the device it runs on. lib/io.dart and the nexora_flutter package provide it; the tests
// use fakes.
import 'package:webrtc_interface/webrtc_interface.dart';

import 'speaking.dart';
import 'state.dart';

/// Everything the client needs from the device.
class NexoraPorts {
  const NexoraPorts({
    required this.openSocket,
    required this.probe,
    required this.createPeerConnection,
    required this.openMicrophone,
    required this.createMeter,
    this.openCamera,
    this.videoCodecs,
    this.speaking = const SpeakingThresholds(),
    this.now = DateTime.now,
  });

  final OpenSocket openSocket;
  final Probe probe;
  final CreatePeerConnection createPeerConnection;
  final OpenMicrophone openMicrophone;
  final CreateMeter createMeter;

  /// Null on a device that cannot open a camera: asking for it then says there is none.
  final OpenCamera? openCamera;

  /// Null where the codecs cannot be listed: the camera is sent in the device's own order of them.
  final VideoCodecs? videoCodecs;

  /// In the scale of the levels [createMeter] gives.
  final SpeakingThresholds speaking;
  final DateTime Function() now;
}

/// A video that is arriving. [stream] is what a phone needs to draw [track]; null until the phone tells of it.
final class RemoteVideo {
  const RemoteVideo(this.track, this.stream);

  final MediaStreamTrack track;
  final MediaStream? stream;
}

/// Why the microphone could not be opened: the person (or the phone) said no, or there is none to use.
enum MicrophoneFailure { denied, missing }

class MicrophoneException implements Exception {
  const MicrophoneException(this.failure);

  final MicrophoneFailure failure;

  @override
  String toString() => 'MicrophoneException(${failure.name})';
}

/// Opens the microphone, asking for permission if needed. Throws a [MicrophoneException].
typedef OpenMicrophone = Future<MicrophoneHandle> Function();

/// How loud the open microphone is.
abstract interface class LevelMeter {
  double level();
  void close();
}

/// A meter of the microphone being sent; [senderStats] reads the statistics of the connection that sends it.
typedef CreateMeter = LevelMeter Function(Future<List<StatsReport>> Function() senderStats);

typedef CreatePeerConnection = Future<RTCPeerConnection> Function(Map<String, dynamic> configuration);

/// Something of the phone that is being sent while it is open. Releasing it lets the phone turn it off.
abstract interface class MediaSource {
  MediaStreamTrack get track;
  Future<void> release();
}

/// The microphone while it is open.
abstract interface class MicrophoneHandle implements MediaSource {}

/// The camera while it is open.
abstract interface class CameraHandle implements MediaSource {
  /// What a phone needs to draw [track]; null where nothing is drawn.
  MediaStream? get stream;

  CameraFacing get facing;

  /// Looks the other way, on the same track. Throws on a phone with one camera.
  Future<void> flip();
}

/// Why the camera could not be opened: the person (or the phone) said no, or there is none to use.
enum CameraFailure { denied, missing }

class CameraException implements Exception {
  const CameraException(this.failure);

  final CameraFailure failure;

  @override
  String toString() => 'CameraException(${failure.name})';
}

/// Opens the camera that looks [facing], asking for permission if needed. Throws a [CameraException].
typedef OpenCamera = Future<CameraHandle> Function(CameraFacing facing);

/// The video codecs the phone can send and can receive.
typedef VideoCodecs = Future<({List<RTCRtpCodecCapability> sends, List<RTCRtpCodecCapability> receives})> Function();

/// A WebSocket to the room, already opening. It reports through the [SocketEvents] it was opened with.
abstract interface class RoomSocket {
  bool get isOpen;
  void send(String data);

  /// May be called before it opens and more than once. A socket that was closed may still report.
  void close();
}

class SocketEvents {
  const SocketEvents({required this.onOpen, required this.onMessage, required this.onClose});

  final void Function() onOpen;
  final void Function(String data) onMessage;

  /// The close code, or null when the connection never was one.
  final void Function(int? code) onClose;
}

typedef OpenSocket = RoomSocket Function(Uri url, List<String> protocols, SocketEvents events);

/// Completes if a server answers at [url]; throws if nothing does.
typedef Probe = Future<void> Function(Uri url);
