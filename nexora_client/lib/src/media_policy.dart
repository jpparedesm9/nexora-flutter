// What a meeting's video may cost and how its cameras are sent (the protocol's media.ts). A meeting with a
// policy announces it in the welcome; one without gets [legacyMediaPolicy]. Every limit here is checked by the room.

/// A camera layer: high, middle, low.
enum Rid { a, b, c }

/// How cameras are raised above layer c: one by one while the budget lasts, or all tiles of one size together.
enum MediaRaise { each, group }

/// A shared screen, at its fixed rate.
const screenKbps = 500;

/// The version of media policy this client follows.
const mediaPolicyVersion = 1;

final class MediaLayer {
  const MediaLayer({required this.kbps, required this.scale});

  /// Nominal cap.
  final int kbps;

  /// How many times smaller than the capture.
  final num scale;
}

final class MediaPolicy {
  const MediaPolicy({
    required this.layers,
    required this.minHeightA,
    required this.minHeightB,
    required this.videoBudgetKbps,
    required this.maxCameras,
    required this.raise,
    this.maxFps,
  });

  final Map<Rid, MediaLayer> layers;

  /// Tile height from which a camera deserves layer a, and layer b; below that, c.
  final int minHeightA;
  final int minHeightB;

  /// Ceiling of nominal video (cameras and screen) one participant may receive.
  final int videoBudgetKbps;

  /// Cameras one participant may receive at once.
  final int maxCameras;
  final MediaRaise raise;

  /// Frame rate cap of a camera; null: the device's.
  final int? maxFps;
}

const legacyMediaPolicy = MediaPolicy(
  layers: {
    Rid.a: MediaLayer(kbps: 1200, scale: 1),
    Rid.b: MediaLayer(kbps: 400, scale: 2),
    Rid.c: MediaLayer(kbps: 150, scale: 4),
  },
  minHeightA: 540,
  minHeightB: 240,
  videoBudgetKbps: 2000,
  maxCameras: 9,
  raise: MediaRaise.each,
);

/// The `meeting.media` of a welcome; null if it cannot be read.
MediaPolicy? mediaPolicyFrom(Object? json) {
  if (json
      case {
        'camera': {
          'layers': {'a': final a, 'b': final b, 'c': final c},
          'minHeight': {'a': final int minA, 'b': final int minB},
        } && final Map<Object?, Object?> camera,
        'videoBudgetKbps': final int budget,
        'maxCameras': final int cameras,
      }) {
    final layerA = _layer(a), layerB = _layer(b), layerC = _layer(c);
    if (layerA == null || layerB == null || layerC == null) return null;
    final maxFps = camera['maxFps'];
    return MediaPolicy(
      layers: Map.unmodifiable({Rid.a: layerA, Rid.b: layerB, Rid.c: layerC}),
      minHeightA: minA,
      minHeightB: minB,
      videoBudgetKbps: budget,
      maxCameras: cameras,
      raise: json['raise'] == 'group' ? MediaRaise.group : MediaRaise.each,
      maxFps: maxFps is int ? maxFps : null,
    );
  }
  return null;
}

MediaLayer? _layer(Object? json) => switch (json) {
      {'kbps': final int kbps, 'scale': final num scale} => MediaLayer(kbps: kbps, scale: scale),
      _ => null,
    };
