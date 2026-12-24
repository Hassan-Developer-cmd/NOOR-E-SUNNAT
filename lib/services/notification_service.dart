import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

class InAppNotificationItem {
  final String id;
  final String title;
  final String titleUr;
  final String body;
  final String bodyUr;
  final String type;
  final String? target;
  final String? userId;
  final String? eventId;
  final String? questionId;
  final DateTime? sentAt;
  final List<String> deletedByUsers;
  final List<String> readByUsers;
  final bool isRead;

  const InAppNotificationItem({
    required this.id,
    required this.title,
    this.titleUr = '',
    required this.body,
    this.bodyUr = '',
    this.type = 'broadcast',
    this.target,
    this.userId,
    this.eventId,
    this.questionId,
    this.sentAt,
    this.deletedByUsers = const [],
    this.readByUsers = const [],
    this.isRead = false,
  });

  String getTitle(bool isUrdu) => isUrdu && titleUr.isNotEmpty ? titleUr : title;
  String getBody(bool isUrdu) => isUrdu && bodyUr.isNotEmpty ? bodyUr : body;

  factory InAppNotificationItem.fromMap(String id, Map<String, dynamic> map) {
    DateTime? timestamp;
    final rawSent = map['sent_at'] ??
        map['created_at'] ??
        map['timestamp'] ??
        map['time'] ??
        map['sentAt'] ??
        map['createdAt'];

    if (rawSent is Timestamp) {
      timestamp = rawSent.toDate();
    } else if (rawSent is String && rawSent.isNotEmpty) {
      timestamp = DateTime.tryParse(rawSent);
    } else if (rawSent is int && rawSent > 0) {
      timestamp = DateTime.fromMillisecondsSinceEpoch(rawSent);
    }

    final resolvedTitle = (map['title'] ?? map['title_en'] ?? map['titleEn'] ?? '') as String;
    final resolvedTitleUr = (map['title_ur'] ?? map['titleUr'] ?? map['title_urdu'] ?? '') as String;
    final resolvedBody = (map['body'] ?? map['body_en'] ?? map['bodyEn'] ?? map['message'] ?? '') as String;
    final resolvedBodyUr = (map['body_ur'] ?? map['bodyUr'] ?? map['body_urdu'] ?? map['message_ur'] ?? '') as String;

    List<String> parseStringList(dynamic val) {
      if (val is List) {
        return val.map((e) => e.toString()).toList();
      }
      return [];
    }

    return InAppNotificationItem(
      id: id,
      title: resolvedTitle,
      titleUr: resolvedTitleUr,
      body: resolvedBody,
      bodyUr: resolvedBodyUr,
      type: (map['type'] ?? 'broadcast') as String,
      target: map['target'] as String?,
      userId: (map['user_id'] ?? map['userId'] ?? map['target_user']) as String?,
      eventId: map['event_id'] as String?,
      questionId: map['question_id'] as String?,
      sentAt: timestamp,
      deletedByUsers: parseStringList(map['deleted_by_users']),
      readByUsers: parseStringList(map['read_by_users']),
      isRead: map['is_read'] as bool? ?? false,
    );
  }
}

class NotificationService {
  static final _firestore = FirebaseFirestore.instance;

  static final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  static bool _isInitialized = false;
  static Future<void>? _initializingFuture;
  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
      _liveNotificationsSub;
  static StreamSubscription<User?>? _authSubscription;
  static StreamSubscription<RemoteMessage>? _fcmOnMessageSub;
  static StreamSubscription<RemoteMessage>? _fcmOnMessageOpenedSub;
  static String? _activeAuthUid;
  static String? _subscribedUserTopic;

  static final Set<String> _seenNotificationIds = {};
  static final Set<String> _readNotificationIds = {};
  static final Set<String> _clearedNotificationIds = {};
  static final Set<String> _deliveredHeadsUpIds = {};
  static final Map<String, int> _recentlyDispatchedHeadsUp = {};

  static const int _maxPersistedDeliveredIds = 200;
  static const int _contentDedupWindowMs = 120000; // 2 minutes
  static const int _liveListenerFreshnessMinutes = 15;
  static const String _subscribedUserTopicPrefKey = 'fcm_subscribed_user_topic';
  static const Set<String> _placeholderTitles = {
    'notification',
    'noor e sunnat',
    'noor e sunnat notification',
  };

  /// Reactive notifiers for live UI updates
  static final ValueNotifier<int> unreadCountNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<int> lastReadTimestampNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<Set<String>> readNotificationIdsNotifier = ValueNotifier<Set<String>>({});
  static final ValueNotifier<Set<String>> clearedNotificationIdsNotifier = ValueNotifier<Set<String>>({});

  static int _lastReadMs = 0;
  static List<Map<String, dynamic>> _latestNotificationData = [];

  static String get _currentUserId {
    try {
      return FirebaseAuth.instance.currentUser?.uid ?? 'guest';
    } catch (_) {
      return 'guest';
    }
  }

  static String get _currentUserEmail {
    try {
      return FirebaseAuth.instance.currentUser?.email ?? '';
    } catch (_) {
      return '';
    }
  }

  static String _lastReadPrefKey(String uid) => 'last_read_notification_timestamp_ms_$uid';
  static String _readIdsPrefKey(String uid) => 'read_notification_ids_set_$uid';
  static String _clearedIdsPrefKey(String uid) => 'cleared_notification_ids_set_$uid';
  static String _deliveredIdsPrefKey(String uid) => 'delivered_heads_up_ids_set_$uid';

  /// Validates that notification content is genuinely non-empty and not just a generic placeholder.
  static bool isValidNotificationContent(String title, String body) {
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (cleanTitle.isEmpty && cleanBody.isEmpty) return false;
    if (cleanBody.isEmpty && _placeholderTitles.contains(cleanTitle.toLowerCase())) {
      return false;
    }
    return true;
  }

  /// Computes one canonical deduplication key shared across FCM background,
  /// foreground, tap-open, and Firestore notification listeners.
  static String resolveDedupKey(
    Map<String, dynamic> data, {
    String? messageId,
    String? title,
    String? body,
  }) {
    final rawId = (data['id'] ?? '').toString().trim();
    if (rawId.isNotEmpty) return rawId;
    final rawQuestionId = (data['questionId'] ?? data['question_id'] ?? '').toString().trim();
    if (rawQuestionId.isNotEmpty) return 'q_$rawQuestionId';
    final rawEventId = (data['eventId'] ?? data['event_id'] ?? '').toString().trim();
    if (rawEventId.isNotEmpty) return 'e_$rawEventId';
    final rawMsgId = messageId?.trim() ?? '';
    if (rawMsgId.isNotEmpty) return rawMsgId;
    final cleanTitle = (title ?? data['title'] ?? '').toString().trim();
    final cleanBody = (body ?? data['body'] ?? '').toString().trim();
    return '$cleanTitle|$cleanBody';
  }

  /// Persists a delivered notification ID safely from any isolate (e.g. FCM background handler)
  /// so reopening the app never re-pops a duplicate local banner via Firestore.
  static Future<void> recordBackgroundDelivery({
    required String dedupKey,
    String? uid,
  }) async {
    final cleanKey = dedupKey.trim();
    if (cleanKey.isEmpty || cleanKey == '|') return;
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final effectiveUid = (uid != null && uid.isNotEmpty)
          ? uid
          : (prefs.getString('auth_session_uid') ?? _currentUserId);
      final key = _deliveredIdsPrefKey(effectiveUid);
      final existing = List<String>.from(prefs.getStringList(key) ?? const []);
      if (!existing.contains(cleanKey)) {
        existing.add(cleanKey);
        while (existing.length > _maxPersistedDeliveredIds) {
          existing.removeAt(0);
        }
        await prefs.setStringList(key, existing);
      }
      if (effectiveUid == _currentUserId) {
        _deliveredHeadsUpIds.add(cleanKey);
        _seenNotificationIds.add(cleanKey);
      }
    } catch (_) {}
  }

  /// Immediately unsubscribes from the active user's private topic on logout/account deletion
  /// so future personal notifications never reach the next user on this device.
  static Future<void> handleUserSignedOut() async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final topic = _subscribedUserTopic ?? prefs.getString(_subscribedUserTopicPrefKey);
      if (topic != null && topic.isNotEmpty) {
        try {
          await FirebaseMessaging.instance.unsubscribeFromTopic(topic);
        } catch (_) {}
        await prefs.remove(_subscribedUserTopicPrefKey);
      }
      _subscribedUserTopic = null;
    } catch (_) {}
  }

  /// Records a delivered notification ID in memory and persists a bounded set per user.
  static void _markHeadsUpDelivered(String? docId, String title, String body) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cleanDoc = docId?.trim() ?? '';
    final contentKey = '${title.trim()}|${body.trim()}';

    if (cleanDoc.isNotEmpty) {
      _recentlyDispatchedHeadsUp[cleanDoc] = now;
      _seenNotificationIds.add(cleanDoc);
      final added = _deliveredHeadsUpIds.add(cleanDoc);
      if (added) {
        while (_deliveredHeadsUpIds.length > _maxPersistedDeliveredIds) {
          _deliveredHeadsUpIds.remove(_deliveredHeadsUpIds.first);
        }
        unawaited(_persistDeliveredIds());
      }
    }
    if (contentKey != '|') {
      _recentlyDispatchedHeadsUp[contentKey] = now;
    }
  }

  static Future<void> _persistDeliveredIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _deliveredIdsPrefKey(_currentUserId),
        _deliveredHeadsUpIds.toList(),
      );
    } catch (_) {}
  }

  static Future<void> _syncUserTopicSubscription(User? user) async {
    if (kIsWeb) return;
    final messaging = FirebaseMessaging.instance;
    final String? desiredTopic =
        (user != null && user.uid.isNotEmpty && user.uid != 'guest')
            ? 'user_${user.uid}'
            : null;

    try {
      final prefs = await SharedPreferences.getInstance();
      final previousTopic = _subscribedUserTopic ?? prefs.getString(_subscribedUserTopicPrefKey);

      if (previousTopic != null && previousTopic.isNotEmpty && previousTopic != desiredTopic) {
        try {
          await messaging.unsubscribeFromTopic(previousTopic);
        } catch (_) {}
        _subscribedUserTopic = null;
        await prefs.remove(_subscribedUserTopicPrefKey);
      }

      if (desiredTopic != null && desiredTopic != _subscribedUserTopic) {
        await messaging.subscribeToTopic(desiredTopic);
        _subscribedUserTopic = desiredTopic;
        await prefs.setString(_subscribedUserTopicPrefKey, desiredTopic);
      }
    } catch (e) {
      if (kDebugMode) print('FCM user topic sync error: $e');
    }
  }

  /// Determines whether a notification data map is addressed to the specified or active user.
  static bool isRelevantToUser(
    Map<String, dynamic> data, {
    String? targetUid,
    String? targetEmail,
  }) {
    final uid = (targetUid ?? _currentUserId).trim().toLowerCase();
    final email = (targetEmail ?? _currentUserEmail).trim().toLowerCase();

    // Check if user has deleted this notification on Firestore level
    final deletedByList = data['deleted_by_users'];
    if (deletedByList is List && deletedByList.map((e) => e.toString().toLowerCase()).contains(uid)) {
      return false;
    }

    if (data['is_deleted_by_user'] == true) {
      final docUid = (data['user_id'] ?? data['userId'] ?? data['target'] ?? '').toString().trim().toLowerCase();
      if (docUid == uid || (email.isNotEmpty && docUid == email)) {
        return false;
      }
    }

    final target = (data['target'] as String? ?? '').trim().toLowerCase();
    final docUserId = (data['user_id'] as String? ?? data['userId'] as String? ?? '').trim().toLowerCase();

    // 1. Broadcast targets -> relevant to all users
    if (target.isEmpty ||
        target == 'all' ||
        target == 'all_users' ||
        target == 'broadcast' ||
        target == 'active_today') {
      return true;
    }

    // 2. Explicit user ID matches
    if (uid.isNotEmpty && uid != 'guest') {
      if (target == uid || docUserId == uid) return true;
    }

    // 3. Explicit email matches
    if (email.isNotEmpty) {
      if (target == email || docUserId == email) return true;
    }

    // 4. If target is 'guest' and user is guest
    if (uid == 'guest' && (target == 'guest' || docUserId == 'guest')) {
      return true;
    }

    return false;
  }

  /// Initializes local notifications, FCM listeners, and reads cached state (idempotent & race-safe).
  static Future<void> initialize() async {
    if (_isInitialized) return;
    if (_initializingFuture != null) {
      return _initializingFuture!;
    }
    _initializingFuture = _performInitialize();
    try {
      await _initializingFuture!;
    } finally {
      _initializingFuture = null;
    }
  }

  static Future<void> _performInitialize() async {
    try {
      _activeAuthUid = _currentUserId;
      await _loadUserState();

      if (!kIsWeb) {
        // 1. Configure Local Notification Settings
        const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
        const darwinInit = DarwinInitializationSettings(
          requestAlertPermission: true,
          requestBadgePermission: true,
          requestSoundPermission: true,
        );

        const initSettings = InitializationSettings(
          android: androidInit,
          iOS: darwinInit,
          macOS: darwinInit,
        );

        await _localNotifications.initialize(
          settings: initSettings,
          onDidReceiveNotificationResponse: (NotificationResponse response) {
            if (kDebugMode) {
              print('Notification clicked with payload: ${response.payload}');
            }
          },
        );

        // 2. Create High Importance Channel on Android & Request Android 13+ Permission
        final androidImplementation = _localNotifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        if (androidImplementation != null) {
          const channel = AndroidNotificationChannel(
            'high_importance_channel',
            'High Importance Notifications',
            description: 'High priority broadcast notifications, event alerts & answers',
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
          );
          await androidImplementation.createNotificationChannel(channel);
          await androidImplementation.requestNotificationsPermission();
        }

        // 3. Request FCM Permissions (Android 13+ & iOS)
        final messaging = FirebaseMessaging.instance;
        final NotificationSettings settings = await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
          provisional: false,
        );
        if (kDebugMode) {
          print('FCM Authorization Status: ${settings.authorizationStatus}');
        }

        // 4. Auto Subscribe to Global Broadcast Topic & Active User Topic
        try {
          await messaging.subscribeToTopic('all_users');
          if (kDebugMode) print('Subscribed to all_users FCM topic');
          await _syncUserTopicSubscription(FirebaseAuth.instance.currentUser);
        } catch (e) {
          if (kDebugMode) print('FCM topic subscription error: $e');
        }

        // 5. Set Foreground Notification Presentation Options (used natively on iOS/macOS)
        await messaging.setForegroundNotificationPresentationOptions(
          alert: true,
          badge: true,
          sound: true,
        );

        // 6. Foreground FCM Message Listener with Strict Deduplication & Empty Guard
        await _fcmOnMessageSub?.cancel();
        _fcmOnMessageSub = FirebaseMessaging.onMessage.listen((RemoteMessage message) {
          final notification = message.notification;
          final title = (notification?.title ??
                  message.data['title'] ??
                  message.data['title_en'] ??
                  message.data['title_ur'] ??
                  '')
              .toString()
              .trim();
          final body = (notification?.body ??
                  message.data['body'] ??
                  message.data['body_en'] ??
                  message.data['body_ur'] ??
                  message.data['message'] ??
                  '')
              .toString()
              .trim();

          if (!isValidNotificationContent(title, body)) {
            if (kDebugMode) {
              print('NotificationService: Ignored empty/invalid foreground FCM message.');
            }
            return;
          }

          final dedupId = resolveDedupKey(
            message.data,
            messageId: message.messageId,
            title: title,
            body: body,
          );

          // On iOS/macOS, native foreground presentation already displays messages that include
          // a notification block. Record as delivered so Firestore listener never duplicates it.
          final isApplePlatform = defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.macOS;
          if (isApplePlatform && notification != null) {
            _markHeadsUpDelivered(dedupId, title, body);
            return;
          }

          showHeadsUpNotification(
            id: dedupId.isNotEmpty ? (dedupId.hashCode & 0x7FFFFFFF) : null,
            title: title,
            body: body,
            payload: dedupId.isNotEmpty ? dedupId : null,
          );
        });

        // 7. Record notifications already shown by OS when app opens from background/terminated
        await _fcmOnMessageOpenedSub?.cancel();
        _fcmOnMessageOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
          final dedupId = resolveDedupKey(message.data, messageId: message.messageId);
          _markHeadsUpDelivered(
            dedupId,
            message.notification?.title ?? '',
            message.notification?.body ?? '',
          );
        });

        try {
          final initialMessage = await messaging.getInitialMessage();
          if (initialMessage != null) {
            final dedupId = resolveDedupKey(
              initialMessage.data,
              messageId: initialMessage.messageId,
            );
            _markHeadsUpDelivered(
              dedupId,
              initialMessage.notification?.title ?? '',
              initialMessage.notification?.body ?? '',
            );
          }
        } catch (_) {}
      }

      // Listen to Auth State changes only when the signed-in UID actually changes.
      // Ignoring same-UID token refreshes prevents wiping dedup state mid-session.
      _authSubscription?.cancel();
      _authSubscription = FirebaseAuth.instance.authStateChanges().listen((user) async {
        final newUid = user?.uid ?? 'guest';
        await _syncUserTopicSubscription(user);
        if (newUid == _activeAuthUid) return;

        _activeAuthUid = newUid;
        await _loadUserState();
        _seenNotificationIds.clear();
        _recentlyDispatchedHeadsUp.clear();
        startListeningToLiveNotifications();
      });

      _isInitialized = true;
      startListeningToLiveNotifications();
    } catch (e) {
      if (kDebugMode) print('NotificationService.initialize error: $e');
    }
  }

  /// Loads cached read & cleared state for current user ID from SharedPreferences.
  static Future<void> _loadUserState() async {
    try {
      final uid = _currentUserId;
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}

      _lastReadMs = prefs.getInt(_lastReadPrefKey(uid)) ?? 0;
      lastReadTimestampNotifier.value = _lastReadMs;

      final savedReadIds = prefs.getStringList(_readIdsPrefKey(uid)) ?? [];
      _readNotificationIds.clear();
      _readNotificationIds.addAll(savedReadIds);
      readNotificationIdsNotifier.value = Set.from(_readNotificationIds);

      final savedClearedIds = prefs.getStringList(_clearedIdsPrefKey(uid)) ?? [];
      _clearedNotificationIds.clear();
      _clearedNotificationIds.addAll(savedClearedIds);
      clearedNotificationIdsNotifier.value = Set.from(_clearedNotificationIds);

      final savedDeliveredIds = prefs.getStringList(_deliveredIdsPrefKey(uid)) ?? [];
      _deliveredHeadsUpIds.clear();
      _deliveredHeadsUpIds.addAll(savedDeliveredIds);

      _recalculateUnread();
    } catch (e) {
      if (kDebugMode) print('NotificationService._loadUserState error: $e');
    }
  }

  /// Recalculates unread count strictly for the active user.
  static void _recalculateUnread() {
    int count = 0;
    final uid = _currentUserId;
    final email = _currentUserEmail;

    for (var data in _latestNotificationData) {
      // Must be relevant to this user
      if (!isRelevantToUser(data, targetUid: uid, targetEmail: email)) {
        continue;
      }

      final docId = data['id'] as String?;
      if (docId != null) {
        if (_readNotificationIds.contains(docId) || _clearedNotificationIds.contains(docId)) {
          continue;
        }
      }

      // Check remote read_by_users (case-insensitive)
      final readByList = data['read_by_users'];
      if (readByList is List &&
          readByList.map((e) => e.toString().toLowerCase()).contains(uid.toLowerCase())) {
        continue;
      }

      int? timeMs;
      final raw = data['sent_at'] ??
          data['created_at'] ??
          data['timestamp'] ??
          data['time'] ??
          data['sentAt'] ??
          data['createdAt'];

      if (raw is Timestamp) {
        timeMs = raw.millisecondsSinceEpoch;
      } else if (raw is String && raw.isNotEmpty) {
        timeMs = DateTime.tryParse(raw)?.millisecondsSinceEpoch;
      } else if (raw is int && raw > 0) {
        timeMs = raw;
      }

      if (timeMs != null) {
        if (timeMs > _lastReadMs) count++;
      }
    }
    unreadCountNotifier.value = count;
  }

  /// Checks if a specific notification item is unread for the current user.
  static bool isItemUnread(InAppNotificationItem item) {
    final uid = _currentUserId.toLowerCase();
    if (_readNotificationIds.contains(item.id)) return false;
    if (_clearedNotificationIds.contains(item.id)) return false;
    if (item.readByUsers.map((e) => e.toLowerCase()).contains(uid)) return false;
    if (item.deletedByUsers.map((e) => e.toLowerCase()).contains(uid)) return false;
    if (item.sentAt == null) return false;
    return item.sentAt!.millisecondsSinceEpoch > _lastReadMs;
  }

  /// Starts listening to Firestore notifications and displays heads-up alerts only for relevant users.
  static void startListeningToLiveNotifications() {
    _liveNotificationsSub?.cancel();

    bool isFirstSnapshot = true;

    try {
      _liveNotificationsSub = _firestore
          .collection('notifications')
          .snapshots()
          .listen((snapshot) async {
        final uid = _currentUserId;
        final email = _currentUserEmail;

        _latestNotificationData = snapshot.docs.map((d) {
          final data = Map<String, dynamic>.from(d.data());
          data['id'] = d.id;
          return data;
        }).toList();

        _recalculateUnread();

        if (isFirstSnapshot) {
          // Record existing notification IDs on first load so we do not spam past notifications
          for (var doc in snapshot.docs) {
            _seenNotificationIds.add(doc.id);
          }
          isFirstSnapshot = false;
          return;
        }

        for (var change in snapshot.docChanges) {
          if (change.type == DocumentChangeType.added ||
              change.type == DocumentChangeType.modified) {
            final doc = change.doc;
            final docId = doc.id.trim();

            if (_seenNotificationIds.contains(docId) ||
                _deliveredHeadsUpIds.contains(docId) ||
                _recentlyDispatchedHeadsUp.containsKey(docId)) {
              _seenNotificationIds.add(docId);
              continue;
            }

            // Skip local pending writes originating from this device
            if (doc.metadata.hasPendingWrites) {
              continue;
            }

            final data = doc.data();
            if (data != null) {
              // Strictly verify recipient relevance before showing heads-up notification!
              if (!isRelevantToUser(data, targetUid: uid, targetEmail: email)) {
                _seenNotificationIds.add(docId);
                continue;
              }

              // If user already cleared this, do not show
              if (_clearedNotificationIds.contains(docId)) {
                _seenNotificationIds.add(docId);
                continue;
              }

              // In-app-only confirmation records should not pop a heads-up banner
              final type = (data['type'] as String? ?? '').trim().toLowerCase();
              if (data['skip_fcm'] == true || type == 'question_received') {
                _seenNotificationIds.add(docId);
                continue;
              }

              // Do NOT pop a second local banner for notifications already being delivered via FCM!
              // Wait for status to resolve to 'saved_only'/'failed' before using Firestore fallback.
              final status = (data['status'] as String? ?? '').trim().toLowerCase();
              final fcmDispatched = data['fcm_dispatched'] == true ||
                  data['dispatch_source'] == 'client_fcm_v1' ||
                  data['dispatch_source'] == 'cloud_function';
              if (fcmDispatched) {
                if (status == 'sending') {
                  // Still waiting on FCM dispatch result; don't mark seen yet.
                  continue;
                }
                if (status != 'saved_only' && status != 'failed') {
                  // Delivered via FCM (or OS notification tray when app was closed).
                  _seenNotificationIds.add(docId);
                  continue;
                }
              } else if (change.type == DocumentChangeType.modified) {
                // Non-FCM legacy docs shouldn't pop on unrelated field modifications (e.g. read_by_users).
                continue;
              }

              // Avoid popping stale historical notifications after coming back online
              final rawSent = data['sent_at'] ?? data['created_at'] ?? data['timestamp'];
              DateTime? sentAt;
              if (rawSent is Timestamp) {
                sentAt = rawSent.toDate();
              } else if (rawSent is String && rawSent.isNotEmpty) {
                sentAt = DateTime.tryParse(rawSent);
              } else if (rawSent is int && rawSent > 0) {
                sentAt = DateTime.fromMillisecondsSinceEpoch(rawSent);
              }
              if (sentAt != null &&
                  DateTime.now().difference(sentAt).inMinutes > _liveListenerFreshnessMinutes) {
                _seenNotificationIds.add(docId);
                continue;
              }

              final title = (data['title'] ??
                      data['title_en'] ??
                      data['title_ur'] ??
                      '')
                  .toString()
                  .trim();
              final body = (data['body'] ??
                      data['body_en'] ??
                      data['body_ur'] ??
                      data['message'] ??
                      '')
                  .toString()
                  .trim();

              if (!isValidNotificationContent(title, body)) {
                _seenNotificationIds.add(docId);
                continue;
              }

              _seenNotificationIds.add(docId);

              // Refresh persisted background delivery IDs before showing fallback banner
              try {
                final prefs = await SharedPreferences.getInstance();
                await prefs.reload();
                final bgDelivered = prefs.getStringList(_deliveredIdsPrefKey(uid)) ?? const [];
                _deliveredHeadsUpIds.addAll(bgDelivered);
              } catch (_) {}

              if (!isDuplicateNotification(docId, title, body)) {
                showHeadsUpNotification(
                  id: docId.hashCode & 0x7FFFFFFF,
                  title: title,
                  body: body,
                  payload: docId,
                );
              }
            }
          }
        }
      }, onError: (e) {
        if (kDebugMode) print('NotificationService live listener error: $e');
      });
    } catch (e) {
      if (kDebugMode) print('NotificationService startListeningToLiveNotifications error: $e');
    }
  }

  /// Checks whether a notification is duplicate based on persistent delivered docId or recent content.
  static bool isDuplicateNotification(String? docId, String title, String body) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _recentlyDispatchedHeadsUp.removeWhere((_, time) => now - time > _contentDedupWindowMs);

    final cleanDoc = docId?.trim();
    if (cleanDoc != null && cleanDoc.isNotEmpty) {
      if (_deliveredHeadsUpIds.contains(cleanDoc) ||
          _recentlyDispatchedHeadsUp.containsKey(cleanDoc)) {
        return true;
      }
    }
    final contentKey = '${title.trim()}|${body.trim()}';
    if (contentKey != '|' && _recentlyDispatchedHeadsUp.containsKey(contentKey)) {
      return true;
    }
    return false;
  }

  /// Clears recently dispatched deduplication cache (useful for testing & auth resets).
  static void clearDeduplicationCache() {
    _recentlyDispatchedHeadsUp.clear();
    _seenNotificationIds.clear();
    _deliveredHeadsUpIds.clear();
  }

  /// Displays an immediate high-priority heads-up notification (like WhatsApp).
  /// Strictly deduplicated across FCM & Firestore sources and rejects empty/placeholder payloads.
  static Future<void> showHeadsUpNotification({
    int? id,
    required String title,
    required String body,
    String? payload,
  }) async {
    if (kIsWeb) return;

    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (!isValidNotificationContent(cleanTitle, cleanBody)) {
      if (kDebugMode) {
        print('NotificationService: Ignored empty/placeholder notification.');
      }
      return;
    }

    final cleanPayload = payload?.trim();
    final contentKey = '$cleanTitle|$cleanBody';

    if (isDuplicateNotification(cleanPayload, cleanTitle, cleanBody)) {
      if (kDebugMode) {
        print(
          'NotificationService: Suppressed duplicate notification ($cleanPayload / $contentKey)',
        );
      }
      return;
    }

    _markHeadsUpDelivered(cleanPayload, cleanTitle, cleanBody);

    final int canonicalId = (cleanPayload != null && cleanPayload.isNotEmpty)
        ? (cleanPayload.hashCode & 0x7FFFFFFF)
        : (id != null ? id.abs() : (contentKey.hashCode & 0x7FFFFFFF));

    try {
      final androidDetails = AndroidNotificationDetails(
        'high_importance_channel',
        'High Importance Notifications',
        channelDescription:
            'High priority broadcast notifications, event alerts & answers',
        importance: Importance.max,
        priority: Priority.high,
        ticker: 'NOOR E SUNNAT',
        icon: '@mipmap/ic_launcher',
        tag: (cleanPayload != null && cleanPayload.isNotEmpty) ? cleanPayload : null,
        enableVibration: true,
        playSound: true,
        styleInformation: BigTextStyleInformation(
          cleanBody,
          contentTitle: cleanTitle,
          summaryText: 'NOOR E SUNNAT',
        ),
      );

      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        presentBanner: true,
        presentList: true,
      );

      final notificationDetails = NotificationDetails(
        android: androidDetails,
        iOS: iosDetails,
      );

      await _localNotifications.show(
        id: canonicalId,
        title: cleanTitle,
        body: cleanBody,
        notificationDetails: notificationDetails,
        payload: cleanPayload,
      );
    } catch (e) {
      if (kDebugMode) print('NotificationService.showHeadsUpNotification error: $e');
    }
  }

  /// Triggers an immediate native status-bar heads-up notification when Welcome Email is dispatched.
  static Future<void> showWelcomeNotification() async {
    await showHeadsUpNotification(
      id: 777001,
      title: 'خوش آمدید! / Welcome!',
      body: 'Assalamu Alaikum! Welcome to Islamic App. A confirmation email has been sent to your Gmail inbox.',
      payload: 'welcome_email_dispatched',
    );
  }

  /// Live stream of notifications strictly filtered for the active user.
  static Stream<List<InAppNotificationItem>> get notificationsStream {
    try {
      return _firestore.collection('notifications').snapshots().map((snap) {
        final uid = _currentUserId;
        final email = _currentUserEmail;

        final list = snap.docs
            .where((doc) {
              final data = doc.data();
              if (_clearedNotificationIds.contains(doc.id)) return false;
              return isRelevantToUser(data, targetUid: uid, targetEmail: email);
            })
            .map((doc) => InAppNotificationItem.fromMap(doc.id, doc.data()))
            .where((item) => isValidNotificationContent(item.title, item.body) ||
                isValidNotificationContent(item.titleUr, item.bodyUr))
            .toList();

        list.sort((a, b) {
          final aTime = a.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          final bTime = b.sentAt ?? DateTime.fromMillisecondsSinceEpoch(0);
          return bTime.compareTo(aTime); // newest first
        });

        return list;
      }).handleError((e) {
        if (kDebugMode) print('NotificationService stream error: $e');
        return <InAppNotificationItem>[];
      });
    } catch (_) {
      return Stream.value(<InAppNotificationItem>[]);
    }
  }

  /// Real-time count of unread notifications stream for the current user.
  static Stream<int> get unreadCountStream {
    late final StreamController<int> controller;
    void listener() {
      if (!controller.isClosed) {
        controller.add(unreadCountNotifier.value);
      }
    }

    controller = StreamController<int>.broadcast(
      onListen: () async {
        if (!_isInitialized) {
          await _loadUserState();
        }
        _recalculateUnread();
        if (!controller.isClosed) {
          controller.add(unreadCountNotifier.value);
        }
        unreadCountNotifier.addListener(listener);
      },
      onCancel: () {
        unreadCountNotifier.removeListener(listener);
        controller.close();
      },
    );
    return controller.stream;
  }

  /// Marks an individual notification as read for the active user.
  static Future<void> markAsRead(String id) async {
    try {
      final uid = _currentUserId;
      _readNotificationIds.add(id);
      readNotificationIdsNotifier.value = Set.from(_readNotificationIds);
      _recalculateUnread();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_readIdsPrefKey(uid), _readNotificationIds.toList());

      // Never mutate shared Firestore read arrays using the shared 'guest' sentinel.
      if (uid.isEmpty || uid == 'guest') return;

      try {
        final docRef = _firestore.collection('notifications').doc(id);
        final doc = await docRef.get();
        if (doc.exists) {
          final data = doc.data() ?? {};
          final target = (data['target'] as String? ?? '').trim().toLowerCase();
          final docUid = (data['user_id'] as String? ?? '').trim().toLowerCase();

          // If personal notification for this user, mark is_read: true
          if (target == uid.toLowerCase() || docUid == uid.toLowerCase()) {
            await docRef.update({
              'is_read': true,
              'read_at': FieldValue.serverTimestamp(),
            });
          } else {
            // For broadcast notifications, add user ID to read_by_users array
            await docRef.update({
              'read_by_users': FieldValue.arrayUnion([uid]),
            });
          }
        }
      } catch (_) {}
    } catch (e) {
      if (kDebugMode) print('NotificationService.markAsRead error: $e');
    }
  }

  /// Marks all current notifications as read for the active user.
  static Future<void> markAllAsRead() async {
    try {
      final uid = _currentUserId;
      final email = _currentUserEmail;
      int maxTimestamp = DateTime.now().millisecondsSinceEpoch;

      for (var data in _latestNotificationData) {
        if (!isRelevantToUser(data, targetUid: uid, targetEmail: email)) continue;

        final id = data['id'] as String?;
        if (id != null) {
          _readNotificationIds.add(id);
        }

        final raw = data['sent_at'] ??
            data['created_at'] ??
            data['timestamp'] ??
            data['time'] ??
            data['sentAt'] ??
            data['createdAt'];
        if (raw is Timestamp && raw.millisecondsSinceEpoch > maxTimestamp) {
          maxTimestamp = raw.millisecondsSinceEpoch;
        } else if (raw is int && raw > maxTimestamp) {
          maxTimestamp = raw;
        }
      }

      // Do NOT add a future offset (+60s) so newly arriving notifications stay unread.
      _lastReadMs = maxTimestamp;
      lastReadTimestampNotifier.value = _lastReadMs;
      readNotificationIdsNotifier.value = Set.from(_readNotificationIds);
      unreadCountNotifier.value = 0; // Force immediate 0 count in badge

      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_lastReadPrefKey(uid), _lastReadMs);
      await prefs.setStringList(_readIdsPrefKey(uid), _readNotificationIds.toList());
    } catch (e) {
      if (kDebugMode) print('NotificationService.markAllAsRead error: $e');
    }
  }

  /// Clears all notifications relevant to the active user locally and remotely (chunked).
  static Future<void> clearAllNotificationsLocally({List<String>? currentIds}) async {
    try {
      final uid = _currentUserId;
      final email = _currentUserEmail;
      final Set<String> targetIds = {};

      if (currentIds != null && currentIds.isNotEmpty) {
        targetIds.addAll(currentIds);
      }

      for (var data in _latestNotificationData) {
        if (!isRelevantToUser(data, targetUid: uid, targetEmail: email)) continue;
        final id = data['id'] as String?;
        if (id != null) {
          targetIds.add(id);
        }
      }

      _clearedNotificationIds.addAll(targetIds);
      _readNotificationIds.addAll(targetIds);

      clearedNotificationIdsNotifier.value = Set.from(_clearedNotificationIds);
      readNotificationIdsNotifier.value = Set.from(_readNotificationIds);
      unreadCountNotifier.value = 0;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_clearedIdsPrefKey(uid), _clearedNotificationIds.toList());
      await prefs.setStringList(_readIdsPrefKey(uid), _readNotificationIds.toList());

      // Remote Firestore sync for all cleared notifications (chunked <= 400 per WriteBatch)
      if (uid.isNotEmpty && uid != 'guest' && targetIds.isNotEmpty) {
        final idList = targetIds.toList();
        const chunkSize = 400;
        for (int i = 0; i < idList.length; i += chunkSize) {
          final end = (i + chunkSize < idList.length) ? i + chunkSize : idList.length;
          final batch = _firestore.batch();
          for (int j = i; j < end; j++) {
            final docRef = _firestore.collection('notifications').doc(idList[j]);
            batch.set(docRef, {
              'deleted_by_users': FieldValue.arrayUnion([uid]),
            }, SetOptions(merge: true));
          }
          await batch.commit().catchError((e) {
            if (kDebugMode) print('NotificationService batch clear remote error: $e');
          });
        }
      }
    } catch (e) {
      if (kDebugMode) print('NotificationService.clearAllNotificationsLocally error: $e');
    }
  }

  /// Deletes/clears a notification for the active user without destroying broadcast records for others.
  static Future<void> deleteNotification(String id) async {
    try {
      final uid = _currentUserId;

      // 1. Immediately update local state
      _clearedNotificationIds.add(id);
      _readNotificationIds.add(id);
      clearedNotificationIdsNotifier.value = Set.from(_clearedNotificationIds);
      readNotificationIdsNotifier.value = Set.from(_readNotificationIds);
      _recalculateUnread();

      // 2. Persist local state in SharedPreferences per-user
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_clearedIdsPrefKey(uid), _clearedNotificationIds.toList());
      await prefs.setStringList(_readIdsPrefKey(uid), _readNotificationIds.toList());

      // 3. Update remote Firestore document cleanly (skip shared 'guest' sentinel)
      if (uid.isEmpty || uid == 'guest') {
        _seenNotificationIds.remove(id);
        return;
      }
      try {
        final docRef = _firestore.collection('notifications').doc(id);
        final doc = await docRef.get();
        if (doc.exists) {
          final data = doc.data() ?? {};
          final target = (data['target'] as String? ?? '').trim().toLowerCase();
          final docUid = (data['user_id'] as String? ?? '').trim().toLowerCase();

          // If this is a personal notification exclusively for this user, delete or mark deleted
          if ((target.isNotEmpty && target == uid.toLowerCase()) ||
              (docUid.isNotEmpty && docUid == uid.toLowerCase())) {
            await docRef.update({
              'is_deleted_by_user': true,
              'deleted_at': FieldValue.serverTimestamp(),
            });
          } else {
            // If it is a broadcast notification, append user to deleted_by_users list so other users still see it!
            await docRef.update({
              'deleted_by_users': FieldValue.arrayUnion([uid]),
            });
          }
        }
      } catch (e) {
        if (kDebugMode) print('NotificationService remote sync on delete: $e');
      }

      _seenNotificationIds.remove(id);
    } catch (e) {
      if (kDebugMode) print('NotificationService.deleteNotification error: $e');
    }
  }

  /// Disposes stream subscriptions.
  static void dispose() {
    _liveNotificationsSub?.cancel();
    _authSubscription?.cancel();
    _fcmOnMessageSub?.cancel();
    _fcmOnMessageOpenedSub?.cancel();
  }
}
