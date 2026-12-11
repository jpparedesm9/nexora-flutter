// Every text of the demo, in Spanish and in English. Those of the meeting itself come with nexora_flutter.
import 'parts.dart';

class Texts {
  /// Spanish for a phone in Spanish; English otherwise.
  const Texts.of(this.languageCode);

  final String languageCode;

  String _pick(String es, String en) => languageCode == 'es' ? es : en;

  String get join => _pick('Entrar', 'Join');
  String get missingConfig => _pick('Falta el servidor o el token', 'Server or token missing');

  // The measurement screen.
  String get measurement => _pick('Medición del micrófono', 'Microphone measurement');
  String get start => _pick('Empezar', 'Start');
  String get beforeStart => _pick(
        'Son cuatro partes de 20 segundos. La pantalla te dice qué hacer en cada una.',
        'Four parts of 20 seconds each. The screen tells you what to do in each one.',
      );
  String part(MeasurePart part) => switch (part) {
        MeasurePart.silence => _pick('No hables', 'Stay quiet'),
        MeasurePart.normal => _pick('Habla normal', 'Speak normally'),
        MeasurePart.soft => _pick('Habla bajito', 'Speak softly'),
        MeasurePart.muted => _pick('Micrófono silenciado: sigue hablando', 'Microphone muted: keep speaking'),
      };
  String get measured => _pick('Listo, terminó. Ya puedes avisar.', 'Done. You can report back.');
  String get level => _pick('Nivel (mínimo · mediana · máximo)', 'Level (min · median · max)');
  String get bytes => _pick('Bytes enviados por segundo', 'Bytes sent per second');
  String get statsTime => _pick('Lectura de estadísticas (ms)', 'Statistics read (ms)');
}
