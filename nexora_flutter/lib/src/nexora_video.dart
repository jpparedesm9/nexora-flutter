// A box of video. Being on screen is what asks the room for it: the boxes of a client are told to it together, each
// with its size, and a box that goes away is no longer asked for.
//
// Until the video draws its first frame, while its owner has it off, and once it is gone, the box shows who it is:
// never a black rectangle, and never the last frame of something that ended.
//
// The box of one's own camera asks the room for nothing: it shows the phone's camera while it is on, as in a mirror
// when it is the front one.
import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:nexora_client/nexora_client.dart';

/// The camera, or the shared screen, of one person in the meeting of [client]. It takes the size it is given.
///
/// With one's own id it shows one's own camera, mirrored while it is the front one.
class NexoraVideo extends StatefulWidget {
  const NexoraVideo(
    this.client, {
    super.key,
    required this.participantId,
    this.kind = MediaKind.camera,
    this.priority = 0,
    this.placeholder,
  });

  final NexoraClient client;
  final String participantId;

  /// [MediaKind.camera] or [MediaKind.screen]. A camera fills the box, cropped; a screen is shown whole.
  final MediaKind kind;

  /// Lower comes first when the meeting allows fewer cameras than are on screen.
  final int priority;

  /// Shown while there is no video. By default the person's picture, or their initials.
  final Widget? placeholder;

  @override
  State<NexoraVideo> createState() => _NexoraVideoState();
}

/// Draws a video. The default uses the phone's renderer; tests put their own with [NexoraVideoSurface].
/// [mirror]: flipped left to right, as one's own front camera is shown.
typedef VideoSurfaceBuilder = Widget Function(
  BuildContext context,
  RemoteVideo video, {
  required bool cover,
  required bool mirror,
  required VoidCallback onFirstFrame,
});

class NexoraVideoSurface extends InheritedWidget {
  const NexoraVideoSurface({super.key, required this.builder, required super.child});

  final VideoSurfaceBuilder builder;

  static VideoSurfaceBuilder _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NexoraVideoSurface>()?.builder ?? _phoneSurface;

  @override
  bool updateShouldNotify(NexoraVideoSurface oldWidget) => builder != oldWidget.builder;
}

/// The boxes of one client that are on screen, told to it in one go however many there are.
class _Board {
  _Board(this._client);

  static final _boards = Expando<_Board>();
  static _Board of(NexoraClient client) => _boards[client] ??= _Board(client);

  final NexoraClient _client;
  final _boxes = <Object, ViewTile>{};
  List<ViewTile> _told = const [];
  bool _due = false;

  /// What [box] shows now; null: nothing. The client hears of it once the frame being built is done.
  void put(Object box, ViewTile? tile) {
    if (tile == null) {
      if (_boxes.remove(box) == null) return;
    } else {
      if (_boxes[box] == tile) return;
      _boxes[box] = tile;
    }
    if (_due) return;
    _due = true;
    scheduleMicrotask(() {
      _due = false;
      final tiles = _boxes.values.toList();
      if (!listEquals(tiles, _told)) _client.show(_told = tiles);
    });
  }
}

class _NexoraVideoState extends State<NexoraVideo> {
  late _Board _board;
  late StreamSubscription<MeetingState> _changes;
  RemoteVideo? _video;

  /// The video that has drawn a frame.
  RemoteVideo? _drawn;
  Participant? _person;
  bool _off = true;

  /// One's own camera: nothing to ask the room for.
  bool _own = false;
  bool _mirror = false;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(NexoraVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.client, widget.client)) {
      _detach();
      _attach();
    } else {
      _read();
    }
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void _attach() {
    _board = _Board.of(widget.client);
    _changes = widget.client.changes.listen((_) => setState(_read));
    _read();
  }

  void _detach() {
    unawaited(_changes.cancel());
    _board.put(this, null);
  }

  void _read() {
    final state = widget.client.state;
    _video = widget.client.stream(widget.participantId, widget.kind);
    final self = state.self;
    _own = self != null && self.participantId == widget.participantId && widget.kind == MediaKind.camera;
    if (_own) {
      _off = !state.local.camera;
      _mirror = state.local.facing == CameraFacing.front;
      _person = self;
      return;
    }
    final kind = widget.kind == MediaKind.screen ? TrackKind.screen : TrackKind.camera;
    final track =
        state.tracks.where((t) => t.participantId == widget.participantId && t.kind == kind).firstOrNull;
    _off = track?.muted ?? true;
    _mirror = false;
    _person = state.participants.where((p) => p.participantId == widget.participantId).firstOrNull;
  }

  /// A surface may say so while it is being built.
  void _onFirstFrame(RemoteVideo video) => scheduleMicrotask(() {
        if (mounted && !identical(_drawn, video)) setState(() => _drawn = video);
      });

  @override
  Widget build(BuildContext context) {
    // A page covered by another one stays built but is neither drawn nor laid out. The framework stops its
    // animations, and that is how a box learns that nobody sees it.
    final seen = TickerMode.valuesOf(context).enabled;
    if (!seen) _board.put(this, null);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        _board.put(
          this,
          seen && !_own && size.isFinite && !size.isEmpty
              ? ViewTile(
                  participantId: widget.participantId,
                  kind: widget.kind,
                  width: size.width,
                  height: size.height,
                  priority: widget.priority,
                )
              : null,
        );
        final video = _off ? null : _video;
        // A surface that is taken down loses its frame: what comes back has to draw one again.
        if (video == null) _drawn = null;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (video != null)
              NexoraVideoSurface._of(context)(
                context,
                video,
                cover: widget.kind == MediaKind.camera,
                mirror: _mirror,
                onFirstFrame: () => _onFirstFrame(video),
              ),
            if (video == null || !identical(_drawn, video)) widget.placeholder ?? _Who(_person),
          ],
        );
      },
    );
  }
}

/// The person's picture, or their initials, as large as the box allows.
class _Who extends StatelessWidget {
  const _Who(this.person);

  final Participant? person;

  @override
  Widget build(BuildContext context) {
    final words = (person?.name ?? '').split(RegExp(r'\s+')).where((word) => word.isNotEmpty);
    final letters = words.take(2).map((word) => String.fromCharCode(word.runes.first)).join().toUpperCase();
    final initials = Text(
      letters.isEmpty ? '?' : letters,
      style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 28, fontWeight: FontWeight.w600),
    );
    final picture = person?.picture;
    return ColoredBox(
      color: const Color(0xFF2B2F36),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: picture == null
                ? initials
                : ClipOval(
                    child: Image.network(
                      picture,
                      width: 72,
                      height: 72,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => initials,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

Widget _phoneSurface(
  BuildContext context,
  RemoteVideo video, {
  required bool cover,
  required bool mirror,
  required VoidCallback onFirstFrame,
}) =>
    // One renderer per video: another video is another renderer.
    _PhoneSurface(key: ObjectKey(video), video: video, cover: cover, mirror: mirror, onFirstFrame: onFirstFrame);

class _PhoneSurface extends StatefulWidget {
  const _PhoneSurface({
    super.key,
    required this.video,
    required this.cover,
    required this.mirror,
    required this.onFirstFrame,
  });

  final RemoteVideo video;
  final bool cover;
  final bool mirror;
  final VoidCallback onFirstFrame;

  @override
  State<_PhoneSurface> createState() => _PhoneSurfaceState();
}

class _PhoneSurfaceState extends State<_PhoneSurface> {
  final _renderer = webrtc.RTCVideoRenderer();
  late final Future<void> _opened;

  @override
  void initState() {
    super.initState();
    _opened = _open();
  }

  Future<void> _open() async {
    try {
      await _renderer.initialize();
      final stream = widget.video.stream;
      if (!mounted || stream == null) return;
      _renderer.onFirstFrameRendered = () {
        if (mounted) widget.onFirstFrame();
      };
      await _renderer.setSrcObject(stream: stream, trackId: widget.video.track.id);
      if (mounted) setState(() {});
    } catch (_) {
      // the box goes on showing who it is
    }
  }

  @override
  void dispose() {
    _renderer.onFirstFrameRendered = null;
    // Only once it has finished opening: a renderer closed halfway keeps its texture.
    unawaited(_opened.then((_) => _renderer.dispose()).catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => webrtc.RTCVideoView(
        _renderer,
        mirror: widget.mirror,
        objectFit: widget.cover
            ? webrtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
            : webrtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
      );
}
