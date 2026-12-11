// The client on a real phone: flutter_webrtc for connections, microphone and camera, dart:io for the socket.
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:nexora_client/io.dart' show ioProbe, openIoSocket;
import 'package:nexora_client/nexora_client.dart';

import 'audio_session.dart';
import 'network_watcher.dart';
import 'phone_client.dart';
import 'stats_level_meter.dart';
import 'visibility.dart';

/// What counts as speech, in the levels a phone's microphone gives.
///
/// Measured on an iPhone 17 Pro Max on speaker: the median level was 0.25 speaking normally and 0.054 speaking
/// softly; a quiet moment reads 0.0002. The bar is half the soft median. In a room that was not quiet there were peaks
/// above it with nobody meaning to speak.
const phoneSpeakingThresholds = SpeakingThresholds(on: 0.027, off: 0.0135);

/// A client of the meeting [token] belongs to, on the Nexora server at [server].
NexoraClient createNexoraClient({required String server, required String token}) => PhoneClient(
      createNexoraClientWithPorts(
        server: server,
        token: token,
        ports: const NexoraPorts(
          openSocket: openIoSocket,
          probe: ioProbe,
          createPeerConnection: createPeerConnection,
          openMicrophone: _openMicrophone,
          createMeter: StatsLevelMeter.new,
          openCamera: _openCamera,
          videoCodecs: _videoCodecs,
          speaking: phoneSpeakingThresholds,
        ),
      ),
      watchNetwork: (onChange) {
        final connectivity = Connectivity();
        return NetworkWatcher(
          current: connectivity.checkConnectivity(),
          changes: connectivity.onConnectivityChanged,
          onChange: onChange,
        ).dispose;
      },
      watchVisibility: watchAppVisibility,
      applyAudio: applyAudioSession,
    );

/// Why `getUserMedia` failed. The plugin only gives a text; what is not plainly a missing device is taken as refused.
MicrophoneFailure failureOf(Object error) =>
    '$error'.contains('NotFound') ? MicrophoneFailure.missing : MicrophoneFailure.denied;

Future<MicrophoneHandle> _openMicrophone() async {
  final MediaStream stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({'audio': true, 'video': false});
  } catch (error) {
    throw MicrophoneException(failureOf(error));
  }
  final tracks = stream.getAudioTracks();
  if (tracks.isEmpty) {
    await stream.dispose();
    throw const MicrophoneException(MicrophoneFailure.missing);
  }
  return _Microphone(stream, tracks.first);
}

class _Microphone implements MicrophoneHandle {
  _Microphone(this._stream, this.track);

  final MediaStream _stream;

  @override
  final MediaStreamTrack track;

  @override
  Future<void> release() async {
    await track.stop();
    await _stream.dispose();
  }
}

/// Why `getUserMedia` failed for the camera: the rule of [failureOf].
CameraFailure cameraFailureOf(Object error) =>
    '$error'.contains('NotFound') ? CameraFailure.missing : CameraFailure.denied;

/// One profile for every phone: 720p at 30, which the room's layers are cut from.
Future<CameraHandle> _openCamera(CameraFacing facing) async {
  final MediaStream stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      'audio': false,
      'video': {
        'facingMode': facing == CameraFacing.front ? 'user' : 'environment',
        'width': 1280,
        'height': 720,
        'frameRate': 30,
      },
    });
  } catch (error) {
    throw CameraException(cameraFailureOf(error));
  }
  final tracks = stream.getVideoTracks();
  if (tracks.isEmpty) {
    await stream.dispose();
    throw const CameraException(CameraFailure.missing);
  }
  return _Camera(stream, tracks.first, facing);
}

class _Camera implements CameraHandle {
  _Camera(this.stream, this.track, this.facing);

  @override
  final MediaStream stream;

  @override
  final MediaStreamTrack track;

  @override
  CameraFacing facing;

  /// The same track looks through the other camera: nothing is published again. It fails on a phone with one.
  @override
  Future<void> flip() async {
    await Helper.switchCamera(track);
    facing = facing == CameraFacing.front ? CameraFacing.back : CameraFacing.front;
  }

  @override
  Future<void> release() async {
    await track.stop();
    await stream.dispose();
  }
}

Future<({List<RTCRtpCodecCapability> sends, List<RTCRtpCodecCapability> receives})> _videoCodecs() async {
  final sends = await getRtpSenderCapabilities('video');
  final receives = await getRtpReceiverCapabilities('video');
  return (sends: sends.codecs ?? const [], receives: receives.codecs ?? const []);
}
