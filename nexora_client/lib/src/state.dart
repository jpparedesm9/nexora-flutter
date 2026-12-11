// What an app sees of a meeting. Nothing here knows about sockets or peer connections. The names and values are those
// of the web client (controller.ts), without what only sending video needs.
import 'media_policy.dart';

export 'media_policy.dart';

enum Phase { idle, connecting, joined, reconnecting, left }

enum LeftReason { left, ended, kicked, suspended, replaced, error }

/// Why someone is out of the meeting, or in it without a microphone.
enum ErrorCode { tokenRejected, unreachable, roomFull, deviceDenied, deviceMissing }

enum MediaKind { audio, camera, screen }

/// Which way a camera looks: at the person, or away from them.
enum CameraFacing { front, back }

/// [unknown]: a kind that a newer room has and this client does not.
enum TrackKind { audio, camera, screen, screenAudio, unknown }

enum Role { host, participant }

enum Recording { off, starting, on, interrupted }

/// Why the microphone or the camera could not be sent.
/// [deviceDenied] and [deviceMissing]: the phone would not open the camera, or has none.
enum MediaErrorCode {
  screenBusy,
  noAnswer,
  mediaUnavailable,
  negotiationFailed,
  connectionFailed,
  deviceDenied,
  deviceMissing,
}

final class Participant {
  const Participant({required this.participantId, required this.name, required this.role, this.picture});

  final String participantId;
  final String name;
  final Role role;
  final String? picture;

  @override
  bool operator ==(Object other) =>
      other is Participant &&
      other.participantId == participantId &&
      other.name == name &&
      other.role == role &&
      other.picture == picture;

  @override
  int get hashCode => Object.hash(participantId, name, role, picture);

  @override
  String toString() => 'Participant($participantId, $name, ${role.name})';
}

final class Track {
  const Track({required this.trackId, required this.participantId, required this.kind, required this.muted});

  final String trackId;
  final String participantId;
  final TrackKind kind;
  final bool muted;

  @override
  bool operator ==(Object other) =>
      other is Track &&
      other.trackId == trackId &&
      other.participantId == participantId &&
      other.kind == kind &&
      other.muted == muted;

  @override
  int get hashCode => Object.hash(trackId, participantId, kind, muted);

  @override
  String toString() => 'Track($trackId, $participantId, ${kind.name}${muted ? ', muted' : ''})';
}

/// What the meeting allows everybody.
final class Permissions {
  const Permissions({
    required this.canUnmute,
    required this.canVideo,
    required this.canShareScreen,
    required this.canChat,
  });

  final bool canUnmute;
  final bool canVideo;
  final bool canShareScreen;
  final bool canChat;

  @override
  bool operator ==(Object other) =>
      other is Permissions &&
      other.canUnmute == canUnmute &&
      other.canVideo == canVideo &&
      other.canShareScreen == canShareScreen &&
      other.canChat == canChat;

  @override
  int get hashCode => Object.hash(canUnmute, canVideo, canShareScreen, canChat);

  @override
  String toString() => 'Permissions($canUnmute, $canVideo, $canShareScreen, $canChat)';
}

final class ChatEntry {
  const ChatEntry({required this.participantId, required this.name, required this.text, required this.at});

  final String participantId;
  final String name;
  final String text;
  final String at;

  @override
  bool operator ==(Object other) =>
      other is ChatEntry &&
      other.participantId == participantId &&
      other.name == name &&
      other.text == text &&
      other.at == at;

  @override
  int get hashCode => Object.hash(participantId, name, text, at);
}

/// What this client is sending.
final class LocalMedia {
  const LocalMedia({
    this.audio = false,
    this.camera = false,
    this.screen = false,
    this.facing = CameraFacing.front,
  });

  final bool audio;

  /// Whether the person has the camera on. It stays true while the app is out of sight, when the camera itself is
  /// let go: it comes back with the app.
  final bool camera;
  final bool screen;

  /// Which way the camera looks, or will look when it is turned on.
  final CameraFacing facing;

  @override
  bool operator ==(Object other) =>
      other is LocalMedia &&
      other.audio == audio &&
      other.camera == camera &&
      other.screen == screen &&
      other.facing == facing;

  @override
  int get hashCode => Object.hash(audio, camera, screen, facing);

  @override
  String toString() => 'LocalMedia(audio: $audio, camera: $camera, screen: $screen, facing: ${facing.name})';
}

/// A failure to send a kind that the person should hear of; [id] grows with each one.
final class MediaError {
  const MediaError({required this.id, required this.kind, required this.code});

  final int id;
  final MediaKind kind;
  final MediaErrorCode code;

  @override
  bool operator ==(Object other) => other is MediaError && other.id == id && other.kind == kind && other.code == code;

  @override
  int get hashCode => Object.hash(id, kind, code);

  @override
  String toString() => 'MediaError($id, ${kind.name}, ${code.name})';
}

/// The meeting as it is now. Immutable: a change makes a new one.
final class MeetingState {
  const MeetingState({
    this.phase = Phase.idle,
    this.leftReason,
    this.errorCode,
    this.self,
    this.title,
    // The protocol's defaults, until the welcome says what this meeting allows.
    this.permissions = const Permissions(canUnmute: true, canVideo: true, canShareScreen: false, canChat: true),
    this.grants,
    this.recording = Recording.off,
    this.pageSize = 9,
    this.media,
    this.participants = const [],
    this.tracks = const [],
    this.hands = const [],
    this.speakers = const [],
    this.chat = const [],
    this.suspensionClosesAt,
    this.local = const LocalMedia(),
    this.mediaErrors = const {},
  });

  static const initial = MeetingState();

  final Phase phase;
  final LeftReason? leftReason;
  final ErrorCode? errorCode;
  final Participant? self;
  final String? title;
  final Permissions permissions;

  /// Who a host let publish what, beyond [permissions], by participant id. Null in a room without grants.
  final Map<String, List<MediaKind>>? grants;
  final Recording recording;

  /// The most cameras the room wants on one screen.
  final int pageSize;

  /// What video may cost in this meeting. Null: the room announced no policy, and the legacy one applies.
  final MediaPolicy? media;

  /// Join order, includes self.
  final List<Participant> participants;
  final List<Track> tracks;

  /// Participant ids with a raised hand.
  final List<String> hands;

  /// Participant ids speaking now.
  final List<String> speakers;

  /// The last 200, since this client joined.
  final List<ChatEntry> chat;
  final String? suspensionClosesAt;
  final LocalMedia local;

  /// The last failure to send each kind, while it stands: it goes when that kind is on again.
  final Map<MediaKind, MediaError> mediaErrors;

  /// The latest of [mediaErrors], or null.
  MediaError? get mediaError {
    MediaError? latest;
    for (final error in mediaErrors.values) {
      if (latest == null || error.id > latest.id) latest = error;
    }
    return latest;
  }

  /// The nullable fields take a function, so that `() => null` clears one.
  MeetingState copyWith({
    Phase? phase,
    LeftReason? Function()? leftReason,
    ErrorCode? Function()? errorCode,
    Participant? Function()? self,
    String? Function()? title,
    Permissions? permissions,
    Map<String, List<MediaKind>>? Function()? grants,
    Recording? recording,
    int? pageSize,
    MediaPolicy? Function()? media,
    List<Participant>? participants,
    List<Track>? tracks,
    List<String>? hands,
    List<String>? speakers,
    List<ChatEntry>? chat,
    String? Function()? suspensionClosesAt,
    LocalMedia? local,
    Map<MediaKind, MediaError>? mediaErrors,
  }) =>
      MeetingState(
        phase: phase ?? this.phase,
        leftReason: leftReason == null ? this.leftReason : leftReason(),
        errorCode: errorCode == null ? this.errorCode : errorCode(),
        self: self == null ? this.self : self(),
        title: title == null ? this.title : title(),
        permissions: permissions ?? this.permissions,
        grants: grants == null ? this.grants : grants(),
        recording: recording ?? this.recording,
        pageSize: pageSize ?? this.pageSize,
        media: media == null ? this.media : media(),
        participants: participants ?? this.participants,
        tracks: tracks ?? this.tracks,
        hands: hands ?? this.hands,
        speakers: speakers ?? this.speakers,
        chat: chat ?? this.chat,
        suspensionClosesAt: suspensionClosesAt == null ? this.suspensionClosesAt : suspensionClosesAt(),
        local: local ?? this.local,
        mediaErrors: mediaErrors ?? this.mediaErrors,
      );
}
