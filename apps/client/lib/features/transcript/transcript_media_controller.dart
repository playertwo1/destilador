import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

/// Abstração mínima de reprodução de mídia local para a Tela 06.
///
/// Permite integração com `audioplayers` em tempo de execução e injeção
/// determinística em testes de widget sem depender de canais nativos.
abstract class TranscriptMediaPlayer {
  Stream<Duration> get onPositionChanged;

  Stream<bool> get onPlayingChanged;

  Future<void> playBytes(
    Uint8List bytes, {
    Duration? position,
    double playbackRate = 1.0,
  });

  Future<void> playFile(
    String filePath, {
    Duration? position,
    double playbackRate = 1.0,
  });

  Future<void> pause();

  Future<void> resume();

  Future<void> seek(Duration position);

  Future<void> setPlaybackRate(double rate);

  Future<void> dispose();
}

/// Implementação padrão baseada em `audioplayers`.
class AudioPlayersTranscriptPlayer implements TranscriptMediaPlayer {
  AudioPlayer? _player;
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playingController =
      StreamController<bool>.broadcast();
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<PlayerState>? _stateSub;
  bool _disposed = false;

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final created = AudioPlayer();
    _player = created;
    _posSub = created.onPositionChanged.listen((pos) {
      if (!_disposed) _positionController.add(pos);
    });
    _stateSub = created.onPlayerStateChanged.listen((state) {
      if (!_disposed) {
        _playingController.add(state == PlayerState.playing);
      }
    });
    return created;
  }

  @override
  Stream<Duration> get onPositionChanged => _positionController.stream;

  @override
  Stream<bool> get onPlayingChanged => _playingController.stream;

  @override
  Future<void> playBytes(
    Uint8List bytes, {
    Duration? position,
    double playbackRate = 1.0,
  }) async {
    final player = _ensurePlayer();
    await player.setPlaybackRate(playbackRate);
    await player.play(BytesSource(bytes), position: position);
  }

  @override
  Future<void> playFile(
    String filePath, {
    Duration? position,
    double playbackRate = 1.0,
  }) async {
    final player = _ensurePlayer();
    await player.setPlaybackRate(playbackRate);
    await player.play(DeviceFileSource(filePath), position: position);
  }

  @override
  Future<void> pause() async {
    await _player?.pause();
  }

  @override
  Future<void> resume() async {
    await _player?.resume();
  }

  @override
  Future<void> seek(Duration position) async {
    await _player?.seek(position);
  }

  @override
  Future<void> setPlaybackRate(double rate) async {
    await _player?.setPlaybackRate(rate);
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _posSub?.cancel();
    await _stateSub?.cancel();
    await _player?.dispose();
    await _positionController.close();
    await _playingController.close();
  }
}
