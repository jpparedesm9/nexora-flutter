// The ready-made meeting screen: whoever shares or speaks is big, up to three others are small (two, and oneself, while
// one's own camera is on), and a row of buttons: microphone, camera, flip, hand and leave. It joins when it appears,
// with microphone and camera off, and leaves when it goes.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nexora_client/nexora_client.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'nexora_video.dart';
import 'texts.dart';

class NexoraMeetingScreen extends StatefulWidget {
  const NexoraMeetingScreen(this.client, {super.key, this.onLeft, this.keepAwake, this.now = DateTime.now});

  final NexoraClient client;

  /// Called once when the person leaves or is taken out. When they could not get in, the screen first says why, and
  /// calls this when they press its button. Not called when the app itself closes the screen.
  final VoidCallback? onLeft;

  /// Keeps the phone's screen on, or lets it sleep again.
  final Future<void> Function(bool on)? keepAwake;

  final DateTime Function() now;

  @override
  State<NexoraMeetingScreen> createState() => _NexoraMeetingScreenState();
}

Future<void> _wakelock(bool on) => WakelockPlus.toggle(enable: on);

/// Why the person could not get in, or stay; null when they left or were taken out.
ErrorCode? _whyNot(MeetingState state) =>
    state.phase == Phase.left && state.leftReason == LeftReason.error ? state.errorCode : null;

class _NexoraMeetingScreenState extends State<NexoraMeetingScreen> {
  late final StreamSubscription<MeetingState> _changes;
  Follow _follow = Follow.none;
  Timer? _lookAgain;
  bool _awake = false;
  bool _gone = false;

  /// The buttons were tapped away from a shared screen held sideways.
  bool _barAway = false;

  @override
  void initState() {
    super.initState();
    _changes = widget.client.changes.listen((_) => _onChange());
    unawaited(widget.client.join(audio: false));
    _keepAwake(true);
    _followVoice();
  }

  @override
  void dispose() {
    // First, so that leaving here is not told back to the app that is closing the screen.
    unawaited(_changes.cancel());
    _lookAgain?.cancel();
    widget.client.leave();
    _keepAwake(false);
    super.dispose();
  }

  void _onChange() {
    setState(_followVoice);
    final state = widget.client.state;
    if (state.phase != Phase.left) return;
    _keepAwake(false);
    if (_whyNot(state) == null) _tellGone();
  }

  void _tellGone() {
    if (_gone) return;
    _gone = true;
    widget.onLeft?.call();
  }

  void _keepAwake(bool on) {
    if (_awake == on) return;
    _awake = on;
    // A phone that cannot: the meeting goes on all the same.
    unawaited((widget.keepAwake ?? _wakelock)(on).catchError((Object _) {}));
  }

  /// Who is followed now, and when to look again if nothing else happens.
  void _followVoice() {
    final state = widget.client.state;
    final selfId = state.self?.participantId;
    final now = widget.now();
    _follow = followSpeaker(
      _follow,
      state.speakers,
      [
        for (final person in state.participants)
          if (person.participantId != selfId) person.participantId,
      ],
      now,
    );
    _lookAgain?.cancel();
    final at = _follow.checkAt;
    _lookAgain = at == null ? null : Timer(at.difference(now), () => setState(_followVoice));
  }

  @override
  Widget build(BuildContext context) {
    final texts = Texts.of(View.of(context).platformDispatcher.locale.languageCode);
    final state = widget.client.state;
    return Theme(
      data: ThemeData(brightness: Brightness.dark),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: state.phase == Phase.left ? _outside(state, texts) : _inside(context, state, texts),
        ),
      ),
    );
  }

  Widget _outside(MeetingState state, Texts texts) {
    final why = _whyNot(state);
    if (why == null) return const SizedBox.expand();
    final reason = switch (why) {
      ErrorCode.tokenRejected => texts.badToken,
      ErrorCode.roomFull => texts.roomFull,
      ErrorCode.unreachable || ErrorCode.deviceDenied || ErrorCode.deviceMissing => texts.unreachable,
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(reason, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 16),
            FilledButton(onPressed: _tellGone, child: Text(texts.leave)),
          ],
        ),
      ),
    );
  }

  Widget _inside(BuildContext context, MeetingState state, Texts texts) {
    final connecting = state.phase == Phase.connecting;
    final stage = connecting ? const Stage() : stageOf(state, followed: _follow.current);
    final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final header = _header(state, texts);
    final big = _big(state, stage, texts);
    final bar = _bar(state, texts);

    // A shared screen on a phone held sideways gets all of it; the rest floats on top, and a tap puts the buttons
    // away. The title and the recording notice stay, on their own dark: what is under them may be white.
    if (landscape && stage.main?.kind == MediaKind.screen) {
      return Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _barAway = !_barAway),
            child: big,
          ),
          Align(
            alignment: Alignment.topCenter,
            child: DecoratedBox(
              key: const Key('nexora-overlay-header'),
              decoration: const BoxDecoration(color: Colors.black54),
              child: header,
            ),
          ),
          if (!_barAway) Align(alignment: Alignment.bottomCenter, child: bar),
        ],
      );
    }
    _barAway = false;
    return Column(
      children: [
        header,
        Expanded(child: big),
        if (stage.strip.isNotEmpty || stage.self) _strip(state, stage, texts, height: landscape ? 80 : 120),
        bar,
      ],
    );
  }

  Widget _header(MeetingState state, Texts texts) {
    final recording = switch (state.recording) {
      Recording.off => null,
      Recording.starting || Recording.on => texts.recording,
      Recording.interrupted => texts.recordingInterrupted,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              state.title ?? 'Nexora',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
          if (recording != null) ...[
            const Icon(Icons.fiber_manual_record, color: Colors.redAccent, size: 14),
            const SizedBox(width: 4),
            Text(recording, style: const TextStyle(color: Colors.white)),
          ],
        ],
      ),
    );
  }

  Widget _big(MeetingState state, Stage stage, Texts texts) {
    final main = stage.main;
    final Widget content;
    if (main == null) {
      content = Center(
        child: Text(
          state.phase == Phase.connecting ? texts.connecting : texts.waiting,
          style: const TextStyle(color: Colors.white70),
        ),
      );
    } else {
      final video = NexoraVideo(widget.client, participantId: main.participantId, kind: main.kind);
      final screen = main.kind == MediaKind.screen;
      final name = _nameOf(state, main.participantId);
      content = _Box(
        key: const Key('nexora-stage'),
        label: screen ? texts.sharing(name) : name,
        speaking: !screen && state.speakers.contains(main.participantId),
        muted: !screen && !_heard(state, main.participantId),
        hand: !screen && state.hands.contains(main.participantId) ? main.participantId : null,
        child: screen ? InteractiveViewer(maxScale: 4, child: video) : video,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (state.phase == Phase.reconnecting) Center(child: _Chip(child: Text(texts.reconnecting))),
      ],
    );
  }

  Widget _strip(MeetingState state, Stage stage, Texts texts, {required double height}) {
    final selfId = state.self?.participantId;
    final own = stage.self && selfId != null
        ? _Box(
            key: Key('nexora-strip-$selfId'),
            label: texts.you,
            speaking: state.speakers.contains(selfId),
            muted: !state.local.audio,
            hand: state.hands.contains(selfId) ? selfId : null,
            child: NexoraVideo(widget.client, key: ValueKey(selfId), participantId: selfId),
          )
        : null;
    return SizedBox(
      height: height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          for (final (index, id) in stage.strip.indexed)
            Expanded(
              child: _Box(
                key: Key('nexora-strip-$id'),
                label: _nameOf(state, id),
                speaking: state.speakers.contains(id),
                muted: !_heard(state, id),
                hand: state.hands.contains(id) ? id : null,
                more: index == stage.strip.length - 1 ? stage.more : 0,
                child: NexoraVideo(widget.client, key: ValueKey(id), participantId: id, priority: index + 1),
              ),
            ),
          // Alone in the row it keeps the shape of a small box instead of stretching across the phone.
          if (own != null) stage.strip.isEmpty ? AspectRatio(aspectRatio: 4 / 3, child: own) : Expanded(child: own),
        ],
      ),
    );
  }

  /// Why the microphone is off when the person did not turn it off; null: nothing to say.
  String? _micProblem(MeetingState state, Texts texts) {
    if (state.local.audio) return null;
    if (!mayUse(state, MediaKind.audio)) return texts.noPermission;
    if (state.errorCode == ErrorCode.deviceDenied) return texts.micDenied;
    if (state.errorCode == ErrorCode.deviceMissing) return texts.micMissing;
    return state.mediaErrors.containsKey(MediaKind.audio) ? texts.micFailed : null;
  }

  /// The same of the camera. Where a host gives the floor, it says how to get it.
  String? _cameraProblem(MeetingState state, Texts texts) {
    if (state.local.camera) return null;
    if (!mayUse(state, MediaKind.camera)) return state.grants != null ? texts.cameraNeedsFloor : texts.cameraNotAllowed;
    final error = state.mediaErrors[MediaKind.camera];
    if (error == null) return null;
    return switch (error.code) {
      MediaErrorCode.deviceDenied => texts.cameraDenied,
      MediaErrorCode.deviceMissing => texts.cameraMissing,
      _ => texts.cameraFailed,
    };
  }

  Widget _bar(MeetingState state, Texts texts) {
    final local = state.local;
    final raised = state.hands.contains(state.self?.participantId);
    final problems = [?_micProblem(state, texts), ?_cameraProblem(state, texts)];
    VoidCallback? toggle(MediaKind kind, bool on) =>
        on || mayUse(state, kind) ? () => unawaited(widget.client.setEnabled(kind, !on)) : null;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final problem in problems)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _Chip(child: Text(problem, textAlign: TextAlign.center)),
            ),
          // Icons only: five buttons have to fit the narrowest phone. Each says what it does when held.
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 8,
            children: [
              IconButton.filledTonal(
                key: const Key('nexora-mic'),
                tooltip: local.audio ? texts.mute : texts.unmute,
                onPressed: toggle(MediaKind.audio, local.audio),
                icon: Icon(local.audio ? Icons.mic : Icons.mic_off),
              ),
              IconButton.filledTonal(
                key: const Key('nexora-camera'),
                tooltip: local.camera ? texts.cameraOff : texts.cameraOn,
                onPressed: toggle(MediaKind.camera, local.camera),
                icon: Icon(local.camera ? Icons.videocam : Icons.videocam_off),
              ),
              if (local.camera)
                IconButton.filledTonal(
                  key: const Key('nexora-flip'),
                  tooltip: texts.flip,
                  onPressed: () => unawaited(widget.client.flipCamera()),
                  icon: const Icon(Icons.cameraswitch),
                ),
              IconButton.filledTonal(
                key: const Key('nexora-hand'),
                tooltip: raised ? texts.lowerHand : texts.raiseHand,
                isSelected: raised,
                onPressed: () => widget.client.raiseHand(!raised),
                icon: const Icon(Icons.back_hand_outlined),
                selectedIcon: const Icon(Icons.back_hand),
              ),
              IconButton.filled(
                key: const Key('nexora-leave'),
                tooltip: texts.leave,
                style: IconButton.styleFrom(backgroundColor: Colors.red.shade700, foregroundColor: Colors.white),
                onPressed: widget.client.leave,
                icon: const Icon(Icons.call_end),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _nameOf(MeetingState state, String participantId) =>
    state.participants.where((p) => p.participantId == participantId).firstOrNull?.name ?? '';

/// Whether their microphone is open.
bool _heard(MeetingState state, String participantId) =>
    state.tracks.any((t) => t.participantId == participantId && t.kind == TrackKind.audio && !t.muted);

/// One video with the name on it, a frame while they speak, a mark while their hand is up, and how many people are not
/// on screen.
class _Box extends StatelessWidget {
  const _Box({
    super.key,
    required this.label,
    required this.child,
    this.speaking = false,
    this.muted = false,
    this.hand,
    this.more = 0,
  });

  final String label;
  final Widget child;
  final bool speaking;
  final bool muted;

  /// Whose hand is up: this box's person, or null.
  final String? hand;
  final int more;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          Padding(padding: const EdgeInsets.all(1), child: child),
          // Nothing on top takes the fingers that zoom a shared screen.
          if (speaking)
            IgnorePointer(
              key: const Key('nexora-speaking'),
              child: DecoratedBox(
                decoration: BoxDecoration(border: Border.all(color: Colors.greenAccent, width: 3)),
              ),
            ),
          Positioned(
            left: 6,
            right: 6,
            bottom: 6,
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.bottomLeft,
                child: _Chip(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (muted) const Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(Icons.mic_off, size: 14, color: Colors.white),
                      ),
                      Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (hand != null)
            Positioned(
              top: 6,
              left: 6,
              child: IgnorePointer(
                child: _Chip(
                  key: Key('nexora-hand-$hand'),
                  child: const Icon(Icons.back_hand, size: 16, color: Colors.amberAccent),
                ),
              ),
            ),
          if (more > 0) Positioned(top: 6, right: 6, child: IgnorePointer(child: _Chip(child: Text('+$more')))),
        ],
      );
}

/// Words over a video: readable on anything.
class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: DefaultTextStyle.merge(style: const TextStyle(color: Colors.white, fontSize: 13), child: child),
        ),
      );
}
