// Which videos and layers to ask for, for what is on screen, within the meeting's media policy. A port of
// the web client's view.ts. Pure: no sockets, no peer connections. The room checks the same ceiling on its side.
import 'dart:math';

import 'state.dart';

/// A box on screen where a participant's camera or shared screen goes.
final class ViewTile {
  const ViewTile({
    required this.participantId,
    required this.kind,
    required this.width,
    required this.height,
    this.priority = 0,
  });

  final String participantId;

  /// [MediaKind.camera] or [MediaKind.screen].
  final MediaKind kind;

  /// In logical pixels.
  final double width;
  final double height;

  /// Lower comes first when the policy allows fewer cameras than are on screen.
  final int priority;

  @override
  bool operator ==(Object other) =>
      other is ViewTile &&
      other.participantId == participantId &&
      other.kind == kind &&
      other.width == width &&
      other.height == height &&
      other.priority == priority;

  @override
  int get hashCode => Object.hash(participantId, kind, width, height, priority);

  @override
  String toString() => 'ViewTile($participantId, ${kind.name}, ${width}x$height, $priority)';
}

/// One video asked of the room. [rid] is the layer of a camera; a screen has none.
final class VideoWant {
  const VideoWant(this.trackId, [this.rid]);

  final String trackId;
  final Rid? rid;

  Map<String, Object?> toJson() => {'trackId': trackId, 'rid': ?rid?.name};

  @override
  bool operator ==(Object other) => other is VideoWant && other.trackId == trackId && other.rid == rid;

  @override
  int get hashCode => Object.hash(trackId, rid);

  @override
  String toString() => 'VideoWant($trackId, ${rid?.name ?? 'screen'})';
}

typedef _Live = ({ViewTile tile, String trackId, int order});

/// The requests for the tiles on screen. Hidden views want nothing. Own tiles, tiles without a track and tiles whose
/// track is muted are skipped, and a track listed twice counts once (its larger tile). One screen (the largest) is
/// counted first; then the cameras the policy allows (never more than [pageSize]), by priority and then largest first,
/// all at layer c; cameras that do not fit at c are left out. Then cameras are raised towards the layer their height
/// deserves, never beyond it and never over the budget.
List<VideoWant> planWants(
  List<ViewTile> tiles,
  List<Track> tracks, {
  required String selfId,
  required int pageSize,
  required bool hidden,
  MediaPolicy? policy,
}) {
  if (hidden) return const [];
  final rules = policy ?? legacyMediaPolicy;
  bool within(List<VideoWant> plan) =>
      plan.fold(0, (total, w) => total + (w.rid == null ? screenKbps : rules.layers[w.rid]!.kbps)) <=
      rules.videoBudgetKbps;

  final live = <_Live>[];
  for (final tile in tiles) {
    if (tile.participantId == selfId) continue;
    final kind = tile.kind == MediaKind.screen ? TrackKind.screen : TrackKind.camera;
    final found = tracks.where((t) => t.participantId == tile.participantId && t.kind == kind).firstOrNull;
    if (found == null || found.muted) continue;
    live.add((tile: tile, trackId: found.trackId, order: live.length));
  }
  double area(ViewTile tile) => tile.width * tile.height;
  // `List.sort` is not stable: equal areas keep the order the tiles arrived in.
  int byArea(_Live a, _Live b) {
    final bigger = area(b.tile).compareTo(area(a.tile));
    return bigger != 0 ? bigger : a.order.compareTo(b.order);
  }

  // Each track once, by its largest tile: the sort puts that one first.
  final seen = <String>{};
  final unique = [
    for (final entry in live..sort(byArea))
      if (seen.add(entry.trackId)) entry,
  ];

  final screen = unique.where((l) => l.tile.kind == MediaKind.screen).firstOrNull;
  final cameras = unique.where((l) => l.tile.kind == MediaKind.camera).toList()
    ..sort((a, b) {
      final first = a.tile.priority.compareTo(b.tile.priority);
      return first != 0 ? first : byArea(a, b);
    });

  final plan = <VideoWant>[if (screen != null) VideoWant(screen.trackId)];
  final slots = <({int index, ViewTile tile})>[];
  for (final camera in cameras.take(min(pageSize, rules.maxCameras))) {
    final next = VideoWant(camera.trackId, Rid.c);
    // Every camera costs the same at c: once one does not fit, none of the rest will.
    if (!within([...plan, next])) break;
    plan.add(next);
    slots.add((index: plan.length - 1, tile: camera.tile));
  }

  // Groups to raise together, largest first: every tile alone, or the tiles of one size.
  final bySize = [...slots]..sort((a, b) {
      final bigger = area(b.tile).compareTo(area(a.tile));
      return bigger != 0 ? bigger : a.index.compareTo(b.index);
    });
  final groups = <List<({int index, ViewTile tile})>>[];
  for (final slot in bySize) {
    final last = groups.lastOrNull;
    final same = last != null && last.first.tile.width == slot.tile.width && last.first.tile.height == slot.tile.height;
    if (rules.raise == MediaRaise.group && same) {
      last.add(slot);
    } else {
      groups.add([slot]);
    }
  }

  for (final group in groups) {
    final height = group.first.tile.height;
    // A group that cannot reach its layer takes the next one down; it keeps c if even b does not fit. Later groups
    // are still tried: a smaller one may fit where a larger one did not.
    final fallbacks = height >= rules.minHeightA
        ? const [Rid.a, Rid.b]
        : height >= rules.minHeightB
            ? const [Rid.b]
            : const <Rid>[];
    final indexes = {for (final slot in group) slot.index};
    for (final rid in fallbacks) {
      final raised = [
        for (final (i, want) in plan.indexed) indexes.contains(i) ? VideoWant(want.trackId, rid) : want,
      ];
      if (within(raised)) {
        plan.setAll(0, raised);
        break;
      }
    }
  }
  return plan;
}
