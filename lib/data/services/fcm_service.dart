import 'dart:convert';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

import '../../core/config/app_config.dart';
import '../../core/utils/logger.dart';
import 'supabase_service.dart';

const String _kPushChannelId = 'kalpkrut_beats_push';
const String _kPushChannelName = 'Kalpkrut Beats';

/// Top-level background handler (must be a top-level or static function).
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  if (message.notification == null && message.data.isNotEmpty) {
    try {
      final FlutterLocalNotificationsPlugin local =
          FlutterLocalNotificationsPlugin();
      const AndroidInitializationSettings androidInit =
          AndroidInitializationSettings('@drawable/ic_stat_notification');
      await local.initialize(const InitializationSettings(android: androidInit));
      final String title =
          message.data['title']?.toString() ?? 'Kalpkrut Beats';
      final String body =
          message.data['body']?.toString() ??
          message.data['message']?.toString() ??
          '';
      if (title.isNotEmpty || body.isNotEmpty) {
        await local.show(
          message.messageId.hashCode,
          title,
          body,
          const NotificationDetails(
            android: AndroidNotificationDetails(
              _kPushChannelId,
              _kPushChannelName,
              importance: Importance.high,
              priority: Priority.high,
              icon: '@drawable/ic_stat_notification',
            ),
          ),
          payload: jsonEncode(message.data),
        );
      }
    } catch (_) {}
  }
}

/// Registers device FCM tokens with the music-api and handles push taps.
class FcmService {
  FcmService._();
  static final FcmService instance = FcmService._();

  bool _ready = false;
  String? _token;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  /// Optional callback when user taps a push (target_type / target_id / image).
  void Function(Map<String, dynamic> data)? _onNotificationOpen;
  Map<String, dynamic>? _pendingOpen;

  set onNotificationOpen(void Function(Map<String, dynamic> data)? cb) {
    _onNotificationOpen = cb;
    final Map<String, dynamic>? pending = _pendingOpen;
    if (cb != null && pending != null) {
      _pendingOpen = null;
      // Defer until navigator/shell is up.
      Future<void>.delayed(const Duration(milliseconds: 800), () {
        cb(pending);
      });
    }
  }

  void Function(Map<String, dynamic> data)? get onNotificationOpen =>
      _onNotificationOpen;

  void _emitOpen(Map<String, dynamic> data) {
    final void Function(Map<String, dynamic> data)? cb = _onNotificationOpen;
    if (cb == null) {
      _pendingOpen = data;
      return;
    }
    cb(data);
  }

  Future<void> initialize() async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

      await _initLocalNotifications();
      await _ensureAndroidChannel();

      if (Platform.isAndroid) {
        await Permission.notification.request();
      }

      final FirebaseMessaging messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      await messaging.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );

      FirebaseMessaging.onMessage.listen(_onForeground);
      FirebaseMessaging.onMessageOpenedApp.listen(_onOpened);
      final RemoteMessage? initial = await messaging.getInitialMessage();
      if (initial != null) {
        _onOpened(initial);
      }

      // ignore: deprecated_member_use
      _token = await messaging.getToken();
      try {
        await messaging.subscribeToTopic('all');
        await messaging.subscribeToTopic('news');
      } catch (topicErr) {
        Logger.warn('Topic subscription failed: $topicErr');
      }
      // ignore: deprecated_member_use
      messaging.onTokenRefresh.listen((String t) {
        _token = t;
        _registerToken(t);
      });
      if (_token != null && _token!.isNotEmpty) {
        await _registerToken(_token!);
      }
      _ready = true;
      Logger.info('FCM ready (token registered=${_token != null})');
    } catch (e) {
      Logger.warn(
        'FCM init skipped (check google-services.json / Firebase)',
        error: e,
      );
      _ready = false;
    }
  }

  bool get isReady => _ready;
  String? get token => _token;

  Future<void> _initLocalNotifications() async {
    const AndroidInitializationSettings androidInit =
        AndroidInitializationSettings('@drawable/ic_stat_notification');
    const DarwinInitializationSettings iosInit = DarwinInitializationSettings();
    const InitializationSettings init = InitializationSettings(
      android: androidInit,
      iOS: iosInit,
    );
    await _local.initialize(
      init,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final String? payload = response.payload;
        if (payload == null || payload.isEmpty) return;
        try {
          final dynamic decoded = jsonDecode(payload);
          if (decoded is Map) {
            _emitOpen(Map<String, dynamic>.from(decoded));
          }
        } catch (_) {}
      },
    );
  }

  Future<void> _ensureAndroidChannel() async {
    if (!Platform.isAndroid) return;
    const AndroidNotificationChannel channel = AndroidNotificationChannel(
      _kPushChannelId,
      _kPushChannelName,
      description: 'Song alerts, admin broadcasts, and app updates',
      importance: Importance.high,
    );
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  Future<void> _onForeground(RemoteMessage message) async {
    final RemoteNotification? n = message.notification;
    final String title =
        n?.title ?? message.data['title']?.toString() ?? 'Kalpkrut Beats';
    final String body =
        n?.body ??
        message.data['body']?.toString() ??
        message.data['message']?.toString() ??
        '';
    Logger.info('FCM foreground: $title - $body');
    if (title.isEmpty && body.isEmpty) return;
    final String imageUrl =
        message.notification?.android?.imageUrl ??
        message.data['image_url']?.toString() ??
        message.data['image']?.toString() ??
        '';
    BigPictureStyleInformation? bigPicture;
    ByteArrayAndroidBitmap? coverBitmap;
    if (imageUrl.startsWith('http')) {
      try {
        final http.Response img = await http
            .get(Uri.parse(imageUrl))
            .timeout(const Duration(seconds: 8));
        if (img.statusCode == 200 && img.bodyBytes.isNotEmpty) {
          coverBitmap = ByteArrayAndroidBitmap(img.bodyBytes);
          bigPicture = BigPictureStyleInformation(
            coverBitmap,
            largeIcon: coverBitmap,
            contentTitle: title,
            summaryText: body,
          );
        }
      } catch (_) {}
    }
    final AndroidNotificationDetails android = AndroidNotificationDetails(
      _kPushChannelId,
      _kPushChannelName,
      channelDescription: 'Song alerts, admin broadcasts, and app updates',
      importance: Importance.high,
      priority: Priority.high,
      icon: '@drawable/ic_stat_notification',
      color: const Color(0xFF6C5CE7),
      styleInformation: bigPicture,
      largeIcon: coverBitmap,
    );
    await _local.show(
      message.messageId.hashCode,
      title,
      body,
      NotificationDetails(android: android),
      payload: jsonEncode(message.data),
    );
  }

  void _onOpened(RemoteMessage message) {
    final Map<String, dynamic> data = Map<String, dynamic>.from(message.data);
    // Merge notification title into data for deep-link title fallback.
    final RemoteNotification? n = message.notification;
    if (n?.title != null && '${data['title'] ?? ''}'.trim().isEmpty) {
      data['title'] = n!.title;
    }
    _emitOpen(data);
  }

  Future<void> _registerToken(String token) async {
    final String base = AppConfig.customApiUrl.replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return;
    final String? userId = SupabaseService().currentUser?.id;
    try {
      await http
          .post(
            Uri.parse('$base/api/fcm/token'),
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, dynamic>{
              'token': token,
              'user_id': userId ?? '',
              'platform': Platform.isIOS ? 'ios' : 'android',
            }),
          )
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      Logger.warn('FCM token register failed', error: e);
    }
  }

  /// Re-bind token after login so admin can target this user.
  Future<void> syncUser() async {
    if (_token == null || _token!.isEmpty) return;
    await _registerToken(_token!);
  }
}
