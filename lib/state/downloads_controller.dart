import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/errors/app_exception.dart';
import '../core/storage/download_store.dart';
import '../core/storage/settings_store.dart';
import '../core/utils/logger.dart';
import '../data/music_repository.dart';
import '../domain/models/audio_quality.dart';
import '../domain/models/track.dart';

enum DownloadStatus { idle, queued, downloading, done, failed }

class DownloadTask {
  final Track track;
  final double progress;
  final DownloadStatus status;
  final String? error;

  const DownloadTask({
    required this.track,
    this.progress = 0,
    this.status = DownloadStatus.idle,
    this.error,
  });

  DownloadTask copyWith({double? progress, DownloadStatus? status, String? error}) =>
      DownloadTask(
        track: track,
        progress: progress ?? this.progress,
        status: status ?? this.status,
        error: error,
      );
}

/// Manages provider-authorized offline downloads.
///
/// Only tracks whose owning provider advertises `downloading: true` can be
/// queued. Files land in a device folder named **Kalpkrut Beats** (Music when
/// possible); nothing is uploaded.
/// Supports progress, retry, cancellation and storage management (spec §12).
class DownloadsController extends ChangeNotifier {
  static const String folderName = 'Kalpkrut Beats';

  DownloadsController({
    required MusicRepository repository,
    required SettingsStore settings,
    required DownloadStore store,
    http.Client? client,
  })  : _repository = repository,
        _settings = settings,
        _store = store,
        _client = client ?? http.Client();

  final MusicRepository _repository;
  final SettingsStore _settings;
  final DownloadStore _store;
  final http.Client _client;

  final Map<String, DownloadTask> _tasks = <String, DownloadTask>{};
  Directory? _dir;

  Map<String, DownloadTask> get tasks => Map<String, DownloadTask>.unmodifiable(_tasks);
  List<DownloadRecord> get downloads => _store.all();
  int get totalBytes => _store.totalBytes();
  bool get hasDownloads => downloads.isNotEmpty;

  bool isDownloaded(String trackId) => _store.contains(trackId);
  DownloadRecord? record(String trackId) => _store.get(trackId);
  String? localPath(String trackId) => _store.get(trackId)?.filePath;
  DownloadTask? task(String trackId) => _tasks[trackId];

  Future<void> _ensureStoragePermission() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      // Android 13+: audio media; older: legacy storage write.
      final PermissionStatus audio = await Permission.audio.request();
      if (audio.isGranted) return;
      final PermissionStatus storage = await Permission.storage.request();
      if (!storage.isGranted && !storage.isLimited) {
        Logger.warn('Download storage permission not granted');
      }
    } catch (e) {
      Logger.warn('Download permission request failed', error: e);
    }
  }

  Future<Directory> _resolveDownloadDir() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        // Prefer public Music/Kalpkrut Beats so Files app can see downloads.
        final Directory? ext = await getExternalStorageDirectory();
        if (ext != null) {
          Directory cursor = ext;
          // Climb out of Android/data/... toward shared storage root.
          for (int i = 0; i < 8; i++) {
            final String name = cursor.path.split(Platform.pathSeparator).last;
            if (name.toLowerCase() == '0' ||
                name.toLowerCase() == 'emulated' ||
                name.toLowerCase().startsWith('sdcard')) {
              break;
            }
            final Directory parent = cursor.parent;
            if (parent.path == cursor.path) break;
            cursor = parent;
            if (cursor.path.endsWith('${Platform.pathSeparator}0') ||
                cursor.path == '/storage/emulated/0' ||
                cursor.path == '/sdcard') {
              break;
            }
          }
          final Directory music = Directory('${cursor.path}/Music/$folderName');
          if (!await music.exists()) await music.create(recursive: true);
          // Probe write access.
          final File probe = File('${music.path}/.kb_write');
          await probe.writeAsString('ok', flush: true);
          await probe.delete();
          return music;
        }
      } catch (e) {
        Logger.warn('Public Music folder unavailable, using app storage', error: e);
      }
    }
    final Directory base = await getApplicationDocumentsDirectory();
    final Directory dir = Directory('${base.path}/$folderName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<void> _ensureDir() async {
    if (_dir != null) return;
    await _ensureStoragePermission();
    _dir = await _resolveDownloadDir();
  }

  /// Whether [track]'s provider permits downloading or offline caching.
  /// Streamable-only catalogue tracks are not treated as downloadable.
  bool canDownload(Track track) => track.isDownloadable;

  Future<void> download(Track track) async {
    if (!canDownload(track)) {
      throw const UnsupportedOperationException(
        message: 'This source does not allow offline downloads.',
      );
    }
    if (_tasks[track.id]?.status == DownloadStatus.downloading) return;
    if (_store.contains(track.id)) return;

    // Wi-Fi-only guard (spec §25 downloads).
    if (_settings.wifiOnlyDownload && !kIsWeb) {
      try {
        final List<ConnectivityResult> results =
            await Connectivity().checkConnectivity();
        final bool onWifi = results.contains(ConnectivityResult.wifi) ||
            results.contains(ConnectivityResult.ethernet);
        if (!onWifi && !results.contains(ConnectivityResult.none)) {
          throw const UnsupportedOperationException(
            message: 'Downloads are set to Wi-Fi only. Change this in Settings.',
          );
        }
      } catch (_) {
        // If connectivity can't be determined, allow the attempt.
      }
    }

    _update(track, status: DownloadStatus.downloading, progress: 0);
    try {
      final dynamic source =
          await _repository.resolveStream(track, quality: _settings.downloadQuality);
      final String url = source.url as String;
      if (url.isEmpty || url.startsWith('content://')) {
        // Local/opaque sources are already offline.
        throw const UnsupportedOperationException(
          message: 'This track is already stored on your device.',
        );
      }

      await _ensureDir();
      final http.Request request = http.Request('GET', Uri.parse(url));
      final http.StreamedResponse response = await _client.send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ProviderException(track.providerId);
      }
      final int total = response.contentLength ?? 0;
      final (String ext, String mime) =
          _formatFor(url, response.headers['content-type']);
      final String safeName = track.id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      // Download to a private temp file first; it is exported into the public
      // Music/Kalpkrut Beats folder (MediaStore) once complete.
      final Directory tmpDir = await getTemporaryDirectory();
      final File file = File('${tmpDir.path}/kb_$safeName$ext.part');

      final IOSink sink = file.openWrite();
      int received = 0;
      await for (final List<int> chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          _update(track, status: DownloadStatus.downloading, progress: received / total);
        }
      }
      await sink.flush();
      await sink.close();

      final String finalPath =
          await _publishFile(file, track, safeName, ext, mime);

      final DownloadRecord record = DownloadRecord(
        track: track.toCompact(),
        filePath: finalPath,
        sizeBytes: received,
        qualityTier: _settings.downloadQuality.label,
        downloadedAt: DateTime.now(),
      );
      await _store.put(record);
      _update(track, status: DownloadStatus.done, progress: 1);
      notifyListeners();
    } catch (e) {
      Logger.warn('Download failed', error: e);
      final AppException ex = toAppException(e);
      _update(track, status: DownloadStatus.failed, error: ex.message);
      rethrow;
    }
  }

  Future<void> remove(String trackId) async {
    final DownloadRecord? record = _store.get(trackId);
    if (record != null && !kIsWeb) {
      try {
        final File f = File(record.filePath);
        if (await f.exists()) await f.delete();
      } catch (e) {
        Logger.warn('Failed to delete download file', error: e);
      }
    }
    await _store.remove(trackId);
    _tasks.remove(trackId);
    notifyListeners();
  }

  Future<void> removeAll() async {
    for (final DownloadRecord r in _store.all()) {
      try {
        final File f = File(r.filePath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _store.clear();
    _tasks.clear();
    notifyListeners();
  }

  void _update(Track track, {DownloadStatus? status, double? progress, String? error}) {
    final DownloadTask current =
        _tasks[track.id] ?? DownloadTask(track: track);
    _tasks[track.id] = current.copyWith(
      status: status,
      progress: progress,
      error: error,
    );
    notifyListeners();
  }

  static const MethodChannel _mediaChannel =
      MethodChannel('com.kalpkrut.beats/media');

  /// Moves a finished download into the public Music/Kalpkrut Beats folder so
  /// it appears in the Files app and other players. Falls back to the app
  /// folder if MediaStore export is unavailable.
  Future<String> _publishFile(
    File temp,
    Track track,
    String safeName,
    String ext,
    String mime,
  ) async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final String niceName = _niceFileName(track, ext);
        final String? saved = await _mediaChannel.invokeMethod<String>(
          'saveAudioToMusic',
          <String, dynamic>{
            'sourcePath': temp.path,
            'displayName': niceName,
            'mimeType': mime,
            'title': track.title,
            'artist': track.artistNames,
          },
        );
        if (saved != null && saved.isNotEmpty) {
          try {
            await temp.delete();
          } catch (_) {}
          return saved;
        }
      } catch (e) {
        Logger.warn('MediaStore export failed, keeping app copy', error: e);
      }
    }
    // Fallback: keep in the app download folder.
    final File dest = File('${_dir!.path}/$safeName$ext');
    try {
      await temp.rename(dest.path);
    } catch (_) {
      await temp.copy(dest.path);
      try {
        await temp.delete();
      } catch (_) {}
    }
    return dest.path;
  }

  String _niceFileName(Track track, String ext) {
    String clean(String s) => s
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final String title = clean(track.title);
    final String artist = clean(track.artistNames);
    String base = artist.isEmpty || artist.toLowerCase().contains('unknown')
        ? title
        : '$title - $artist';
    if (base.isEmpty) base = 'Kalpkrut Beats track';
    if (base.length > 90) base = base.substring(0, 90).trim();
    return '$base$ext';
  }

  /// Picks file extension + MIME type from the response, then the URL.
  (String, String) _formatFor(String url, String? contentType) {
    final String ct = (contentType ?? '').toLowerCase();
    if (ct.contains('mpeg') || ct.contains('mp3')) return ('.mp3', 'audio/mpeg');
    if (ct.contains('mp4') || ct.contains('m4a')) return ('.m4a', 'audio/mp4');
    if (ct.contains('aac')) return ('.aac', 'audio/aac');
    if (ct.contains('ogg')) return ('.ogg', 'audio/ogg');
    if (ct.contains('flac')) return ('.flac', 'audio/flac');
    if (ct.contains('webm')) return ('.webm', 'audio/webm');
    final String ext = _extensionFor(url).toLowerCase();
    switch (ext) {
      case '.m4a':
      case '.mp4':
        return ('.m4a', 'audio/mp4');
      case '.aac':
        return ('.aac', 'audio/aac');
      case '.ogg':
        return ('.ogg', 'audio/ogg');
      case '.flac':
        return ('.flac', 'audio/flac');
      default:
        return ('.mp3', 'audio/mpeg');
    }
  }

  String _extensionFor(String url) {
    final String path = Uri.tryParse(url)?.path ?? '';
    final int dot = path.lastIndexOf('.');
    if (dot >= 0 && dot < path.length - 1) {
      final String ext = path.substring(dot);
      if (ext.length <= 5) return ext;
    }
    return '.mp3';
  }

  String humanSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}
