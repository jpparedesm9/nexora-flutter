# nexora_client

Cliente de una reunión de [Nexora](https://github.com/jpparedesm9/nexora-flutter) en Dart puro, sin Flutter: señalización con
reconexión, conexión de envío y de recepción, y el estado de la reunión. Todo lo que toca el teléfono (micrófono, cámara,
red, pantalla) entra por puertos (`ports.dart`), así que se prueba sin dispositivo.

*A Nexora meeting client in plain Dart, without Flutter: signaling with reconnection, sending and receiving connections, and
the meeting state. Everything that touches the phone comes in through ports, so it is tested without a device.*

**Para una app de Flutter usa [`nexora_flutter`](https://pub.dev/packages/nexora_flutter)**, que trae los puertos hechos con
`flutter_webrtc` y una pantalla de reunión lista. Este paquete es para quien quiere llevar el cliente a otra plataforma de
Dart o escribir sus propios puertos.

## Qué necesitas

Un servicio Nexora, que crea las reuniones y entrega un *token de participante* a cada persona. El cliente nunca ve la clave de
tu servidor: solo el token.

```dart
final client = createNexoraClientWithPorts(server: 'https://nexora.example', token: token, ports: myPorts);
```

## Qué no hace

- No abre cámara ni micrófono por sí mismo: lo pide a los puertos.
- No escribe registros y no guarda nada en disco.
- No comparte la pantalla del dispositivo: solo muestra la de los demás.

## Licencia

MIT, de Kiwikoders.
