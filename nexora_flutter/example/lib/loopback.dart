// Measures the microphone with no meeting: two connections inside the phone, one sending to the other. It serves to
// set what counts as speech and to see that muting stops the sending. Nothing leaves the phone.
//
// Once started it leads the four parts of parts.dart, muting by itself for the last one. Each second it shows the level
// of ten readings, the bytes sent and how long each reading of the statistics took, and writes them, with the name of
// the part, to Documents/loopback.jsonl. A new start empties that file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexora_flutter/nexora_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'parts.dart';
import 'texts.dart';

class LoopbackScreen extends StatefulWidget {
  const LoopbackScreen({required this.languageCode, super.key});

  final String languageCode;

  @override
  State<LoopbackScreen> createState() => _LoopbackScreenState();
}

class _LoopbackScreenState extends State<LoopbackScreen> {
  RTCPeerConnection? _from;
  RTCPeerConnection? _to;
  RTCRtpSender? _sender;

  /// The microphone; null while muted.
  MediaStream? _microphone;
  File? _log;
  Timer? _timer;
  final _levels = <double>[];
  final _readTimes = <int>[];
  int _bytesBefore = 0;
  DateTime? _summarizedAt;
  bool _reading = false;
  bool _switching = false;
  _Second? _last;
  String? _failure;

  /// When the measurement was started; null until then.
  DateTime? _startedAt;
  ({MeasurePart part, int secondsLeft})? _part;
  bool _over = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_release());
    unawaited(_from?.close());
    unawaited(_to?.close());
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final folder = await getApplicationDocumentsDirectory();
      _log = File('${folder.path}/loopback.jsonl');
      final from = _from = await createPeerConnection({});
      final to = _to = await createPeerConnection({});
      // Candidates that come before both ends are described wait here.
      var described = false;
      final forTo = <RTCIceCandidate>[];
      final forFrom = <RTCIceCandidate>[];
      from.onIceCandidate = (candidate) => described ? unawaited(to.addCandidate(candidate)) : forTo.add(candidate);
      to.onIceCandidate = (candidate) => described ? unawaited(from.addCandidate(candidate)) : forFrom.add(candidate);
      // What arrives is not played: the same microphone would hear it.
      to.onTrack = (event) => event.track.enabled = false;

      final microphone = _microphone = await _openMicrophone();
      _sender = await from.addTrack(microphone.getAudioTracks().first, microphone);
      await _setAudioSession();
      final offer = await from.createOffer();
      await from.setLocalDescription(offer);
      // The other end gets the track under another id. The plugin looks for a track among the local ones first, so with
      // the same id, silencing what arrives would switch the microphone off.
      final id = microphone.getAudioTracks().first.id!;
      await to.setRemoteDescription(RTCSessionDescription(offer.sdp!.replaceAll(id, 'loopback-remote'), offer.type));
      final answer = await to.createAnswer();
      await to.setLocalDescription(answer);
      await from.setRemoteDescription(answer);
      described = true;
      for (final candidate in forTo) {
        await to.addCandidate(candidate);
      }
      for (final candidate in forFrom) {
        await from.addCandidate(candidate);
      }
      if (!mounted) return;
      _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
        _follow();
        unawaited(_read());
      });
      setState(() {});
    } catch (error) {
      if (mounted) setState(() => _failure = '$error');
    }
  }

  void _begin() {
    _log?.writeAsStringSync('');
    setState(() => _startedAt = DateTime.now());
  }

  /// Goes to the part the clock says, muting for the last one.
  void _follow() {
    final startedAt = _startedAt;
    if (startedAt == null || _over || !mounted) return;
    final now = partAt(DateTime.now().difference(startedAt));
    if (now == null) {
      _over = true;
      _timer?.cancel();
    } else if (now.part.microphone != (_microphone != null)) {
      unawaited(_toggle());
    }
    setState(() => _part = now);
  }

  Future<MediaStream> _openMicrophone() => navigator.mediaDevices.getUserMedia({'audio': true, 'video': false});

  Future<void> _release() async {
    final microphone = _microphone;
    if (microphone == null) return;
    _microphone = null;
    for (final track in microphone.getTracks()) {
      await track.stop();
    }
    await microphone.dispose();
  }

  /// The audio session a meeting uses, so that the levels measured are the ones it will see.
  Future<void> _setAudioSession() async {
    final on = _microphone != null;
    try {
      await Helper.setAppleAudioIOMode(audioModeFor(LocalMedia(audio: on)), preferSpeakerOutput: true);
      if (on) await Helper.setSpeakerphoneOnButPreferBluetooth();
    } catch (error) {
      if (mounted) setState(() => _failure = '$error');
    }
  }

  /// Muting as a meeting does it: the sender is left without a track, it stops sending and the microphone is released.
  Future<void> _toggle() async {
    final sender = _sender;
    if (_switching || sender == null) return;
    _switching = true;
    try {
      if (_microphone != null) {
        await sender.replaceTrack(null);
        await _setSending(sender, false);
        await _release();
      } else {
        final microphone = await _openMicrophone();
        await sender.replaceTrack(microphone.getAudioTracks().first);
        _microphone = microphone;
        await _setSending(sender, true);
      }
      await _setAudioSession();
    } catch (error) {
      _failure = '$error';
    } finally {
      _switching = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _setSending(RTCRtpSender sender, bool on) async {
    final parameters = sender.parameters;
    for (final encoding in parameters.encodings ?? <RTCRtpEncoding>[]) {
      encoding.active = on;
    }
    await sender.setParameters(parameters);
  }

  Future<void> _read() async {
    final from = _from;
    if (_reading || from == null) return;
    _reading = true;
    try {
      final watch = Stopwatch()..start();
      final reports = await from.getStats();
      _readTimes.add(watch.elapsedMilliseconds);
      var level = 0.0;
      var bytes = 0;
      for (final report in reports) {
        if (report.values['kind'] != 'audio') continue;
        if (report.type == 'media-source') level = (report.values['audioLevel'] as num?)?.toDouble() ?? 0;
        if (report.type == 'outbound-rtp') bytes += (report.values['bytesSent'] as num?)?.toInt() ?? 0;
      }
      _levels.add(level);
      if (_levels.length == 10 && mounted) _summarize(bytes);
    } catch (error) {
      if (mounted) setState(() => _failure = '$error');
    } finally {
      _reading = false;
    }
  }

  void _summarize(int bytes) {
    final now = DateTime.now().toUtc();
    final before = _summarizedAt;
    final seconds = before == null ? 1.0 : now.difference(before).inMilliseconds / 1000;
    final sorted = [..._levels]..sort();
    final second = _Second(
      min: sorted.first,
      median: sorted[sorted.length ~/ 2],
      max: sorted.last,
      bytesPerSecond: (max(0, bytes - _bytesBefore) / seconds).round(),
      readTimes: [..._readTimes],
    );
    _bytesBefore = bytes;
    _summarizedAt = now;
    _levels.clear();
    _readTimes.clear();
    final part = _part?.part;
    if (part != null && !_over) {
      _log?.writeAsStringSync(
        '${jsonEncode({
              'at': now.toIso8601String(),
              'part': part.name,
              'microphone': _microphone != null,
              'levelMin': second.min,
              'levelMedian': second.median,
              'levelMax': second.max,
              'bytesPerSecond': second.bytesPerSecond,
              'statsMs': second.readTimes,
              'failure': _failure,
            })}\n',
        mode: FileMode.append,
      );
    }
    setState(() => _last = second);
  }

  @override
  Widget build(BuildContext context) {
    final texts = Texts.of(widget.languageCode);
    final big = Theme.of(context).textTheme.headlineSmall;
    final huge = Theme.of(context).textTheme.displaySmall;
    final last = _last;
    final failure = _failure;
    final part = _part;
    return Scaffold(
      appBar: AppBar(title: Text(texts.measurement)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_over)
              Text(texts.measured, style: huge)
            else if (_startedAt == null) ...[
              Text(texts.beforeStart, style: big),
              const SizedBox(height: 16),
              FilledButton(onPressed: _sender == null ? null : _begin, child: Text(texts.start)),
            ] else if (part != null) ...[
              Text('${part.part.index + 1}/${MeasurePart.values.length} · ${texts.part(part.part)}', style: huge),
              Text('${part.secondsLeft} s', style: huge),
            ],
            const SizedBox(height: 32),
            if (failure != null) Text(failure),
            if (last != null) ...[
              Text(texts.level),
              Text([last.min, last.median, last.max].map((l) => l.toStringAsFixed(4)).join(' · '), style: big),
              const SizedBox(height: 16),
              Text(texts.bytes),
              Text('${last.bytesPerSecond}', style: big),
              const SizedBox(height: 16),
              Text(texts.statsTime),
              Text(last.readTimes.join(' · '), style: big),
            ],
          ],
        ),
      ),
    );
  }
}

/// What was measured during one second.
class _Second {
  const _Second({
    required this.min,
    required this.median,
    required this.max,
    required this.bytesPerSecond,
    required this.readTimes,
  });

  final double min;
  final double median;
  final double max;
  final int bytesPerSecond;
  final List<int> readTimes;
}
