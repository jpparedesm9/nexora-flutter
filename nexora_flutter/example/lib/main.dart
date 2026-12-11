// The demo: one meeting, with the server and the token given at build time.
//
//   flutter run --release --dart-define-from-file=<file with NEXORA_BASE and NEXORA_TOKEN>
//
// NEXORA_LOOPBACK=true measures the microphone instead, with no meeting.
import 'package:material_ui/material_ui.dart';
import 'package:nexora_flutter/nexora_flutter.dart';

import 'loopback.dart';
import 'texts.dart';

const server = String.fromEnvironment('NEXORA_BASE');
const token = String.fromEnvironment('NEXORA_TOKEN');
const loopback = bool.fromEnvironment('NEXORA_LOOPBACK');

void main() {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final language = binding.platformDispatcher.locale.languageCode;
  runApp(MaterialApp(title: 'Nexora Demo', theme: ThemeData.dark(), home: _home(language)));
}

Widget _home(String language) {
  if (loopback) return LoopbackScreen(languageCode: language);
  if (server.isEmpty || token.isEmpty) {
    return Scaffold(body: Center(child: Text(Texts.of(language).missingConfig)));
  }
  return DemoHome(createNexoraClient(server: server, token: token), languageCode: language);
}

/// The meeting, and once out of it a button to get back in.
class DemoHome extends StatefulWidget {
  const DemoHome(this.client, {required this.languageCode, super.key});

  final NexoraClient client;
  final String languageCode;

  @override
  State<DemoHome> createState() => _DemoHomeState();
}

class _DemoHomeState extends State<DemoHome> {
  bool _inside = true;

  @override
  Widget build(BuildContext context) {
    if (_inside) return NexoraMeetingScreen(widget.client, onLeft: () => setState(() => _inside = false));
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () => setState(() => _inside = true),
          child: Text(Texts.of(widget.languageCode).join),
        ),
      ),
    );
  }
}
