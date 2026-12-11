// Where the meeting is heard: the loudspeaker, unless headphones or a Bluetooth headset are connected.
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:nexora_client/nexora_client.dart';

/// On iOS, the session records only while the microphone is on; otherwise the phone would show it as in use.
AppleAudioIOMode audioModeFor(LocalMedia local) =>
    local.audio ? AppleAudioIOMode.localAndRemote : AppleAudioIOMode.remoteOnly;

Future<void> applyAudioSession(LocalMedia local) async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    await Helper.setAppleAudioIOMode(audioModeFor(local), preferSpeakerOutput: true);
  }
  // Not `setSpeakerphoneOn(true)`: that takes the sound away from headphones.
  if (local.audio) await Helper.setSpeakerphoneOnButPreferBluetooth();
}
