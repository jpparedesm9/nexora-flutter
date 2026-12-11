/// Nexora meetings in a Flutter app. [createNexoraClient] gives a client ready for the phone, and
/// [NexoraMeetingScreen] a meeting screen ready to use: an app needs only this package.
library;

export 'package:nexora_client/nexora_client.dart';

export 'src/audio_session.dart' show audioModeFor;
export 'src/network_watcher.dart';
export 'src/meeting_screen.dart';
export 'src/nexora_video.dart';
export 'src/phone.dart';
export 'src/stats_level_meter.dart';
