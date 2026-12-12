import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../../core/storage/library_store.dart';
import '../../core/storage/queue_store.dart';
import '../../core/storage/settings_store.dart';
import '../../core/utils/logger.dart';
import '../../data/music_repository.dart';
import '../models/search_result.dart';
import '../models/track.dart';
import 'audio_handler.dart';
import 'playback_queue.dart';

/// Progress-only ticks — widgets that only need a scrubber listen here so
/// Home / metadata UI is not rebuilt every position update.
class PlaybackProgress {
  final Duration position;
  final Duration duration;
  final Duration buffered;

  const PlaybackProgress({
    required this.position,
    required this.duration,
    required this.buffered,
  });

  static const PlaybackProgress zero = PlaybackProgress(
    position: Duration.zero,
    duration: Duration.zero,
    buffered: Duration.zero,
  );
}

/// The UI-facing playback facade.
///
/// Wraps [EchoAudioHandler], resolves streams through [MusicRepository],
/// records privacy-first listening history, autoplays radio when a queue
/// finishes, and persists the queue for restore-on-launch. Exposes a
/// [ChangeNotifier] surface so widgets can rebuild without touching the handler.
class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required EchoAudioHandler handler,
    required MusicRepository repository,
    required LibraryStore library,
    required QueueStore queueStore,
    required SettingsStore settings,
  })  : _handler = handler,
        _repository = repository,
        _library = library,
        _queueStore = queueStore,
        _settings = settings {
    _init();
  }

  final EchoAudioHandler _handler;
  final MusicRepository _repository;
  final LibraryStore _library;
  final QueueStore _queueStore;
  final SettingsStore _settings;

  StreamSubscription<PlaybackSnapshot>? _snapSub;
  StreamSubscription<void>? _queueSub;
  PlaybackSnapshot _snapshot = const PlaybackSnapshot(
    track: null,
    queueIndex: -1,
    playing: false,
    processingState: ja.ProcessingState.idle,
    position: Duration.zero,
    duration: Duration.zero,
    buffered: Duration.zero,
    repeatMode: RepeatMode.off,
    shuffleMode: false,
    hasNext: false,
    hasPrevious: false,
    volume: 1,
  );

  /// Position/duration/buffered — does not trigger [notifyListeners].
  final ValueNotifier<PlaybackProgress> progress =
      ValueNotifier<PlaybackProgress>(PlaybackProgress.zero);

  PlaybackSnapshot get snapshot => _snapshot;
  Track? get currentTrack => _snapshot.track;
  bool get isPlaying => _snapshot.playing;
  bool get hasTrack => _snapshot.track != null;
  PlaybackQueue get queue => _handler.queueModel;
  Stream<void> get queueChanges => _handler.queueChanges;
  String? lastErrorMessage;

  bool _isMiniPlayerDismissed = true;
  bool get isMiniPlayerDismissed => _isMiniPlayerDismissed;

  Future<void> dismissMiniPlayer() async {
    _isMiniPlayerDismissed = true;
    await stop();
    // Drop persisted queue so the next cold start stays chrome-free.
    try {
      await _queueStore.clear();
    } catch (_) {}
    notifyListeners();
  }

  /// Fresh app launch: clear bottom player + persisted queue (build-50 behaviour).
  Future<void> resetForFreshLaunch() async {
    _isMiniPlayerDismissed = true;
    try {
      await stop();
    } catch (_) {}
    try {
      await _queueStore.clear();
    } catch (_) {}
    notifyListeners();
  }

  /// Explicit wipe of persisted queue (user-initiated only).
  Future<void> clearSavedQueue() => _queueStore.clear();

  void showMiniPlayer() {
    _isMiniPlayerDismissed = false;
    notifyListeners();
  }

  void _revealMiniForUserPlay() {
    _isMiniPlayerDismissed = false;
  }

  void _init() {
    _snapSub = _handler.snapshots.listen((PlaybackSnapshot s) {
      final PlaybackSnapshot previous = _snapshot;
      // Any real playback (in-app, notification, headset) shows the mini-player.
      if (s.track?.id != previous.track?.id && s.track != null) {
        _isMiniPlayerDismissed = false;
      }
      _snapshot = s;

      final PlaybackProgress nextProgress = PlaybackProgress(
        position: s.position,
        duration: s.duration,
        buffered: s.buffered,
      );
      final PlaybackProgress cur = progress.value;
      if (cur.position != nextProgress.position ||
          cur.duration != nextProgress.duration ||
          cur.buffered != nextProgress.buffered) {
        progress.value = nextProgress;
      }

      // Metadata / transport changes rebuild listeners; position ticks do not.
      if (!_samePlaybackMetadata(previous, s) ||
          (s.track?.id != previous.track?.id && s.track != null)) {
        notifyListeners();
      }
    });
    _queueSub = _handler.queueChanges.listen((_) => notifyListeners());

    // Wire handler callbacks.
    _handler.persist = (List<Track> tracks, int index, Duration position) async {
      await _queueStore.save(queue: tracks, index: index, position: position);
    };
    _handler.onTrackStarted = _recordStart;
    _handler.onTrackEnded = _handleEnded;
  }

  static bool _samePlaybackMetadata(PlaybackSnapshot a, PlaybackSnapshot b) {
    return a.track?.id == b.track?.id &&
        a.queueIndex == b.queueIndex &&
        a.playing == b.playing &&
        a.processingState == b.processingState &&
        a.repeatMode == b.repeatMode &&
        a.shuffleMode == b.shuffleMode &&
        a.hasNext == b.hasNext &&
        a.hasPrevious == b.hasPrevious &&
        a.volume == b.volume;
  }

  void _recordStart(Track track) {
    if (track.id == 'empty') return;
    if (_settings.saveHistory) {
      _library.recordPlay(track).catchError((Object e) {
        Logger.warn('history write failed', error: e);
      });
    }
  }

  bool _isExtendingRadio = false;

  Future<void> _handleEnded(Track track, bool completed) async {
    if (track.id == 'empty' || track.providerId == 'radio') return;
    if (_stopAtTrackEnd && completed) {
      await pause();
      cancelSleepTimer();
      return;
    }
    if (completed) {
      final double completion = _completionRatio();
      if (_settings.saveHistory) {
        await _library.updateCompletion(track.id, completion).catchError((Object e) {
          Logger.warn('history completion write failed', error: e);
        });
      }
      // Jio-style auto-suggest when queue has nothing next (related → append).
      if (_settings.autoplayRadio &&
          !_handler.queueModel.hasNext &&
          !_handler.queueModel.isEmpty &&
          !_isExtendingRadio) {
        await _maybeExtendWithRadio(track);
      }
    }
  }

  double _completionRatio() {
    final Duration total = _snapshot.duration;
    if (total.inMilliseconds <= 0) return 0;
    return (_snapshot.position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
  }

  Future<void> _maybeExtendWithRadio(Track seed) async {
    if (_isExtendingRadio) return;
    _isExtendingRadio = true;
    try {
      List<Track> related = await _repository.radio(seed, limit: 20);
      if (related.isEmpty) {
        // Second chance: search same artist for continuous play.
        final String artist =
            seed.artists.isNotEmpty ? seed.artists.first.name : '';
        if (artist.isNotEmpty) {
          try {
            final SearchResult hit =
                await _repository.search(artist, limit: 20);
            related = hit.tracks;
          } catch (_) {}
        }
      }
      if (related.isEmpty) return;
      final Set<String> existingIds =
          _handler.queueModel.tracks.map((Track t) => t.id).toSet();
      existingIds.add(seed.id);
      final List<Track> fresh = related
          .where((Track t) => !existingIds.contains(t.id))
          .take(12)
          .toList();
      if (fresh.isNotEmpty) {
        await _handler.appendToQueue(fresh);
      }
    } catch (e) {
      Logger.warn('autoplay radio failed', error: e);
    } finally {
      _isExtendingRadio = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Playback intents
  // ---------------------------------------------------------------------------
  Future<void> playTrack(Track track, {List<Track>? queue}) async {
    _revealMiniForUserPlay();
    final List<Track> list = queue != null ? List<Track>.from(queue) : <Track>[track];
    final String targetClean = track.providerTrackId.isNotEmpty
        ? track.providerTrackId.toLowerCase().trim()
        : (track.id.contains(':') ? track.id.split(':').last : track.id).toLowerCase().trim();
    int index = list.indexWhere((Track t) => t.id == track.id);
    if (index < 0 && targetClean.isNotEmpty) {
      index = list.indexWhere((Track t) {
        final String tClean = t.providerTrackId.isNotEmpty
            ? t.providerTrackId.toLowerCase().trim()
            : (t.id.contains(':') ? t.id.split(':').last : t.id).toLowerCase().trim();
        return tClean == targetClean;
      });
    }
    if (index < 0) {
      list.insert(0, track);
      index = 0;
    }
    await _handler.setQueue(list, startIndex: index);
  }

  Future<void> playAll(List<Track> tracks, {int startIndex = 0}) async {
    _revealMiniForUserPlay();
    if (tracks.isEmpty) return;
    await _handler.setQueue(tracks, startIndex: startIndex);
  }

  Future<void> playNext(Track track) {
    _revealMiniForUserPlay();
    return _handler.playNext(track);
  }

  Future<void> addToQueue(Track track) => _handler.appendToQueue(<Track>[track]);

  Future<void> addAllToQueue(List<Track> tracks) => _handler.appendToQueue(tracks);

  Future<void> play() {
    _revealMiniForUserPlay();
    return _handler.play();
  }

  Future<void> pause() => _handler.pause();

  bool _toggleBusy = false;

  Future<void> togglePlayPause() async {
    if (_snapshot.track == null || _toggleBusy) return;
    _toggleBusy = true;
    try {
      // Prefer live snapshot; treat buffering+loading as "playing" so first
      // tap pauses instead of issuing a second play (double-tap glitch).
      final bool treatAsPlaying =
          _snapshot.playing || _snapshot.isBuffering;
      if (treatAsPlaying) {
        await _handler.pause();
      } else {
        _revealMiniForUserPlay();
        await _handler.play();
      }
    } finally {
      _toggleBusy = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Sleep Timer (Spotify & JioSaavn Standard Feature)
  // ---------------------------------------------------------------------------
  Timer? _sleepTimer;
  DateTime? _sleepTimerEndTime;
  bool _stopAtTrackEnd = false;

  bool get hasActiveSleepTimer => _sleepTimer != null || _stopAtTrackEnd;
  DateTime? get sleepTimerEndTime => _sleepTimerEndTime;
  bool get stopAtTrackEnd => _stopAtTrackEnd;

  Duration? get sleepTimerRemaining {
    if (_sleepTimerEndTime == null) return null;
    final Duration diff = _sleepTimerEndTime!.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  void setSleepTimer(Duration? duration, {bool endOfTrack = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerEndTime = null;
    _stopAtTrackEnd = endOfTrack;

    if (endOfTrack) {
      notifyListeners();
      return;
    }

    if (duration != null && duration > Duration.zero) {
      _sleepTimerEndTime = DateTime.now().add(duration);
      _sleepTimer = Timer(duration, () {
        pause();
        cancelSleepTimer();
      });
    }
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerEndTime = null;
    _stopAtTrackEnd = false;
    notifyListeners();
  }

  Future<void> next() => _handler.skipToNext();
  Future<void> previous() => _handler.skipToPrevious();
  Future<void> seek(Duration position) => _handler.seek(position);
  Future<void> jumpTo(int index) => _handler.jumpTo(index);
  Future<void> removeFromQueue(int index) => _handler.removeFromQueue(index);
  Future<void> reorderQueue(int oldIndex, int newIndex) =>
      _handler.reorderQueue(oldIndex, newIndex);

  void toggleShuffle() => _handler.setShuffle(!_handler.queueModel.shuffle);
  RepeatMode cycleRepeat() => _handler.cycleRepeat();

  Future<void> stop() => _handler.stop();

  /// Re-resolve the current stream (used after a quality change).
  Future<void> reloadForQuality() => _handler.reloadCurrent(autoplay: _snapshot.playing);

  // ---------------------------------------------------------------------------
  // Restore
  // ---------------------------------------------------------------------------
  /// Restore the last queue + position without autoplaying (spec §37).
  /// Mini-player stays hidden until the user starts playback again.
  Future<bool> restore() async {
    final ({List<Track> queue, int index, Duration position})? saved =
        _queueStore.restore();
    if (saved == null || saved.queue.isEmpty) return false;
    try {
      _isMiniPlayerDismissed = true;
      await _handler.setQueueRestored(saved.queue, saved.index, saved.position);
      _isMiniPlayerDismissed = true;
      notifyListeners();
      return true;
    } catch (e) {
      Logger.warn('restore failed', error: e);
      return false;
    }
  }

  @override
  void dispose() {
    _snapSub?.cancel();
    _queueSub?.cancel();
    progress.dispose();
    super.dispose();
  }
}
