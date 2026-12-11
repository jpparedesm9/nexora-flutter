// The four parts of a measurement. The screen leads them by itself, so that the readings can be told apart.
enum MeasurePart {
  silence,
  normal,
  soft,
  muted;

  /// Whether the microphone is open during this part.
  bool get microphone => this != MeasurePart.muted;
}

const partLength = Duration(seconds: 20);

/// The part running [elapsed] after the start, and the seconds it has left; null once all four are over.
({MeasurePart part, int secondsLeft})? partAt(Duration elapsed) {
  final index = elapsed.inMilliseconds ~/ partLength.inMilliseconds;
  if (index >= MeasurePart.values.length) return null;
  final left = partLength * (index + 1) - elapsed;
  return (part: MeasurePart.values[index], secondsLeft: (left.inMilliseconds / 1000).ceil());
}
