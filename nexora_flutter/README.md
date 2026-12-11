# nexora_flutter

Reuniones de [Nexora](https://github.com/jpparedesm9/nexora-flutter) en una app de Flutter: hablar, oír, **ver** las cámaras y
la pantalla compartida de los demás, **mostrar tu cámara**, girarla y levantar la mano. Trae una pantalla de reunión lista
(`NexoraMeetingScreen`), en español y en inglés, y el recuadro de video suelto (`NexoraVideo`) para dibujar la tuya.

*Nexora meetings in a Flutter app: talk, listen, watch the others' cameras and shared screen, show your own camera, flip it
and raise your hand. It ships a ready-made meeting screen in Spanish and English, and a bare video tile to draw your own.*

Probado en iOS y en Android. Necesita Flutter 3.50 o posterior. El video y el audio van por
[`flutter_webrtc`](https://pub.dev/packages/flutter_webrtc).

## Qué necesitas

Un servicio Nexora. **Tu servidor** crea la reunión y un participante por cada persona, y entrega a la app un *token*; la app
nunca ve la clave de tu servidor.

## Uso

```yaml
dependencies:
  nexora_flutter: ^0.1.0
```

```dart
import 'package:nexora_flutter/nexora_flutter.dart';

final client = createNexoraClient(server: 'https://nexora.example', token: token);

NexoraMeetingScreen(client, onLeft: () => Navigator.pop(context));
```

La pantalla entra sola, con el micrófono y la cámara apagados, y sale de la reunión al cerrarse. Sin ella, todo se maneja
desde el cliente:

```dart
await client.join();
await client.setEnabled(MediaKind.audio, false); // silenciarse
await client.setEnabled(MediaKind.camera, true); // encender la cámara
await client.flipCamera(); // cámara trasera y de vuelta
client.raiseHand(true);
client.leave();
```

## Permisos

**iOS** (mínimo 15.0), en `ios/Runner/Info.plist`: `NSMicrophoneUsageDescription`, `NSCameraUsageDescription` y, para seguir
con la pantalla bloqueada, `UIBackgroundModes` con `audio`.

**Android** (`minSdk` 24), en `AndroidManifest.xml`: `INTERNET`, `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS` y `CAMERA`.

Ver video no pide ningún permiso; el de cámara solo hace falta para enviar la propia.

## Lo que hace solo

- Reconecta al cambiar de red (wifi a datos y al revés) y vuelve a pedir el video.
- Pide solo el video que se ve, y ninguno con la app fuera de la vista.
- Apaga la cámara al salir de la vista (pantalla bloqueada u otra app) y la enciende al volver.
- Envía la cámara en tres calidades (720p a 30 cuadros como máximo); cada quien recibe la que le cabe.

## Límites

- **Android 15 o posterior:** con la app fuera de la vista más de unos 30 segundos, Android le quita la red y la reunión se
  cae; hay que volver a entrar. Seguir en otra app exige un servicio en primer plano que este paquete no trae.
- No comparte la pantalla del teléfono: solo muestra la de los demás.
- Sin selector de altavoz, auricular o Bluetooth; una llamada telefónica entrante corta el audio.
- No escribe registros.
- Sin verificar: un iPhone físico con la cámara encendida, y el paso de wifi a datos con la cámara encendida.

## Licencia

MIT, de Kiwikoders.
