import 'package:flutter_test/flutter_test.dart';
import 'package:nexora_demo/parts.dart';

void main() {
  test('leads the four parts in order, twenty seconds each', () {
    MeasurePart? at(int seconds) => partAt(Duration(seconds: seconds))?.part;
    expect(at(0), MeasurePart.silence);
    expect(at(19), MeasurePart.silence);
    expect(at(20), MeasurePart.normal);
    expect(at(40), MeasurePart.soft);
    expect(at(60), MeasurePart.muted);
    expect(at(79), MeasurePart.muted);
    expect(at(80), isNull);
  });

  test('counts the seconds left of the part', () {
    expect(partAt(Duration.zero)!.secondsLeft, 20);
    expect(partAt(const Duration(milliseconds: 19500))!.secondsLeft, 1);
    expect(partAt(const Duration(seconds: 25))!.secondsLeft, 15);
  });

  test('closes the microphone only in the last part', () {
    expect(MeasurePart.values.where((part) => !part.microphone), [MeasurePart.muted]);
  });
}
