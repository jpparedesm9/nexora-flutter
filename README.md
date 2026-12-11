# Nexora para Dart y Flutter

Dos paquetes para llevar reuniones de Nexora a una app:

| Paquete | Para qué |
|---|---|
| [`nexora_flutter`](nexora_flutter) | Reuniones en una app de Flutter: audio, cámara, mano levantada y una pantalla de reunión lista. |
| [`nexora_client`](nexora_client) | El cliente en Dart puro, sin Flutter, que usa el anterior. |

*Two packages to bring Nexora meetings into an app: `nexora_flutter` for Flutter apps, and `nexora_client`, the plain-Dart core.*

Es un espejo: el desarrollo ocurre en otro repositorio y este se genera de allí. Los cambios se proponen como incidencia.

## Probarlos aquí

Necesita Flutter 3.50 o posterior. Es un espacio de trabajo de Dart: un solo `pub get` resuelve los tres paquetes.

```bash
flutter pub get
(cd nexora_client && dart analyze && dart test)
(cd nexora_flutter && flutter analyze && flutter test)
```

## Licencia

MIT, de Kiwikoders.
