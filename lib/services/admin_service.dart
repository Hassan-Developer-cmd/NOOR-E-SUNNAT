import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'fcm_v1_service.dart';
import '../core/models/event_model.dart';
import '../core/models/masail_model.dart';
import '../core/models/aqaid_model.dart';
import '../core/models/daily_content_model.dart';
import '../core/models/question_model.dart';
import '../core/models/app_user.dart';
import '../core/utils/firestore_seeder.dart';
import 'auth_service.dart';

class AdminService {
  static final _firestore = FirebaseFirestore.instance;
  static final Map<String, int> _recentOutgoingNotifications = {};
  static const int _outgoingDedupWindowMs = 15000;

  static void clearOutgoingNotificationCache() {
    _recentOutgoingNotifications.clear();
  }

  static bool shouldAllowOutgoingNotification({
    required String target,
    required String type,
    required String title,
    required String body,
    String? eventId,
  }) {
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (cleanTitle.isEmpty || cleanBody.isEmpty) return false;

    final now = DateTime.now().millisecondsSinceEpoch;
    _recentOutgoingNotifications.removeWhere((_, ts) => now - ts > _outgoingDedupWindowMs);

    final key = '${target.trim()}|${type.trim()}|$cleanTitle|$cleanBody|${eventId?.trim() ?? ''}';
    if (_recentOutgoingNotifications.containsKey(key)) {
      return false;
    }
    _recentOutgoingNotifications[key] = now;
    return true;
  }

  /// Guard: returns true only if the current user has is_admin == true.
  static Future<bool> isAdmin() async {
    final uid = AuthService.currentUser?.uid;
    if (uid == null) return false;
    try {
      final user = await AuthService.getAppUser(uid);
      return user?.isAdmin ?? false;
    } catch (e) {
      if (kDebugMode) print('AdminService.isAdmin error: $e');
      return false;
    }
  }

  // ── Database Seeder ──────────────────────────────────────────

  /// Seeds all default entries into Firestore using FirestoreSeeder.
  static Future<bool> seedDefaultContent({bool force = true}) async {
    return await FirestoreSeeder.seedDefaultDataToFirestore(force: force);
  }

  // ── Events CRUD ─────────────────────────────────────────────

  static Stream<List<EventModel>> get eventsStream {
    return _firestore
        .collection('events')
        .snapshots()
        .map((snap) {
          final list = snap.docs
              .map((doc) => EventModel.fromMap(doc.id, doc.data()))
              .toList();

          list.sort((a, b) {
            final bool aHasOrder = a.order > 0;
            final bool bHasOrder = b.order > 0;

            if (aHasOrder && bHasOrder) {
              if (a.order != b.order) return a.order.compareTo(b.order);
            } else if (aHasOrder) {
              return -1;
            } else if (bHasOrder) {
              return 1;
            }

            final aCreated = a.createdAt;
            final bCreated = b.createdAt;
            final DateTime aTime = aCreated is Timestamp
                ? aCreated.toDate()
                : (aCreated is String ? DateTime.tryParse(aCreated) ?? DateTime.fromMillisecondsSinceEpoch(0) : DateTime.fromMillisecondsSinceEpoch(0));
            final DateTime bTime = bCreated is Timestamp
                ? bCreated.toDate()
                : (bCreated is String ? DateTime.tryParse(bCreated) ?? DateTime.fromMillisecondsSinceEpoch(0) : DateTime.fromMillisecondsSinceEpoch(0));
            return aTime.compareTo(bTime);
          });

          return list;
        });
  }

  /// Batch updates the arrangement order numbers of events in Firestore (chunked <= 400).
  static Future<void> updateEventsOrder(List<EventModel> reorderedEvents) async {
    const chunkSize = 400;
    for (int i = 0; i < reorderedEvents.length; i += chunkSize) {
      final batch = _firestore.batch();
      final end = (i + chunkSize < reorderedEvents.length) ? i + chunkSize : reorderedEvents.length;
      for (int j = i; j < end; j++) {
        final event = reorderedEvents[j];
        final docRef = _firestore.collection('events').doc(event.id);
        batch.update(docRef, {
          'order': j + 1, // 1-indexed arrangement numbering (#1, #2, #3...)
          'updated_at': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }
    if (kDebugMode) {
      print('AdminService: Batch updated arrangement order for ${reorderedEvents.length} events.');
    }
  }

  /// Adds a new event and dispatches an automated deduplicated notification.
  static Future<void> addEvent(EventModel event) async {
    final initialHistory = [
      {
        'status': event.status,
        'changed_at': Timestamp.now(),
        'note': 'Initial event created',
      }
    ];

    int assignedOrder = event.order;
    if (assignedOrder <= 0) {
      try {
        final existingSnap = await _firestore.collection('events').get();
        assignedOrder = existingSnap.docs.length + 1;
      } catch (_) {
        assignedOrder = 1;
      }
    }

    final docRef = await _firestore.collection('events').add({
      'title': event.title,
      'title_ur': event.titleUr,
      'date_time': event.dateTime,
      'date': event.dateTime,
      'location': event.location,
      'location_ur': event.locationUr,
      'status': event.status,
      'description': event.description,
      'description_ur': event.descriptionUr,
      'image_type': event.imageType,
      'imageType': event.imageType,
      'image_url': event.imageUrl,
      'imageUrl': event.imageUrl,
      'image_base64': event.imageBase64,
      'imageBase64': event.imageBase64,
      'order': assignedOrder,
      'status_history': initialHistory,
      'last_notified_status': event.status,
      'last_notification_sent_at': FieldValue.serverTimestamp(),
      'created_at': FieldValue.serverTimestamp(),
      'updated_at': FieldValue.serverTimestamp(),
    });

    // Dispatch automated event creation notification only when event has a valid title
    if (event.title.trim().isNotEmpty) {
      await sendNotification(
        title: 'New Event Announced! 📢',
        titleUr: 'نئے ایونٹ کا اعلان! 📢',
        body: '${event.title.trim()} is ${event.status.toLowerCase() == 'coming soon' ? 'coming soon' : event.status}. Stay tuned!',
        bodyUr: '${event.titleUr.trim().isNotEmpty ? event.titleUr.trim() : event.title.trim()} جلد آ رہا ہے۔ باخبر رہیں!',
        target: 'all_users',
        type: 'event_announcement',
        eventId: docRef.id,
      );
    }
  }


  /// Modifies event status directly inside a transaction with deduplicated status transition notification.
  static Future<void> updateEventStatus(String eventId, String newStatus, {EventModel? currentEvent}) async {
    final docRef = _firestore.collection('events').doc(eventId);
    EventModel? eventToNotify;
    bool shouldNotify = false;

    await _firestore.runTransaction((tx) async {
      final doc = await tx.get(docRef);
      if (!doc.exists || doc.data() == null) return;

      final event = EventModel.fromMap(doc.id, doc.data()!);
      final oldStatus = event.status;
      final lastNotified = event.lastNotifiedStatus;

      // Deduplication check: only notify if status has truly transitioned to an unnotified state
      shouldNotify = newStatus.trim().toLowerCase() != oldStatus.trim().toLowerCase() &&
          newStatus.trim().toLowerCase() != (lastNotified?.trim().toLowerCase() ?? '');

      final updateData = <String, dynamic>{
        'status': newStatus,
        'updated_at': FieldValue.serverTimestamp(),
        'status_history': FieldValue.arrayUnion([
          {
            'status': newStatus,
            'previous_status': oldStatus,
            'changed_at': Timestamp.now(),
          }
        ]),
      };

      if (shouldNotify) {
        updateData['last_notified_status'] = newStatus;
        updateData['last_notification_sent_at'] = FieldValue.serverTimestamp();
        eventToNotify = event;
      }

      tx.set(docRef, updateData, SetOptions(merge: true));
    });

    // If status changed and hasn't been notified yet, dispatch tailored notification once
    if (shouldNotify && eventToNotify != null && eventToNotify!.title.trim().isNotEmpty) {
      unawaited(() async {
        try {
          final title = _getNotificationTitleForStatus(eventToNotify!.title, newStatus);
          final titleUr = _getNotificationTitleUrForStatus(eventToNotify!.getTitle(true), newStatus);
          final body = _getNotificationBodyForStatus(eventToNotify!.title, newStatus);
          final bodyUr = _getNotificationBodyUrForStatus(eventToNotify!.getTitle(true), newStatus);

          await sendNotification(
            title: title,
            titleUr: titleUr,
            body: body,
            bodyUr: bodyUr,
            target: 'all_users',
            type: 'event_update',
            eventId: eventId,
          );
        } catch (e) {
          if (kDebugMode) print('Event notification error: $e');
        }
      }());
    }
  }

  /// Updates event document with deduplicated status checking.
  /// Never resurrects a deleted event if the document no longer exists.
  static Future<void> updateEvent(String id, Map<String, dynamic> data) async {
    final docRef = _firestore.collection('events').doc(id);
    final doc = await docRef.get();
    if (!doc.exists || doc.data() == null) {
      throw StateError('This event no longer exists (it may have been deleted).');
    }

    final currentEvent = EventModel.fromMap(doc.id, doc.data()!);
    final newStatus = data['status'] as String?;

    if (newStatus != null &&
        newStatus.trim().toLowerCase() != currentEvent.status.trim().toLowerCase()) {
      await updateEventStatus(id, newStatus, currentEvent: currentEvent);
    }

    await docRef.update({
      ...data,
      'updated_at': FieldValue.serverTimestamp(),
    });
  }

  static Future<void> deleteEvent(String id) async {
    await _firestore.collection('events').doc(id).delete();
  }

  // ── Notification Helpers ─────────────────────────────────────

  static String _getNotificationTitleForStatus(String eventTitle, String status) {
    switch (status.toLowerCase()) {
      case 'featured':
        return 'Event Update: $eventTitle ⭐';
      case 'ongoing':
        return 'Event Started: $eventTitle 🔴';
      case 'completed':
        return 'Event Concluded: $eventTitle ✅';
      case 'cancelled':
        return 'Event Notice: $eventTitle ⚠️';
      case 'coming soon':
      default:
        return 'Event Update: $eventTitle 📢';
    }
  }

  static String _getNotificationTitleUrForStatus(String eventTitleUr, String status) {
    switch (status.toLowerCase()) {
      case 'featured':
        return 'نمایاں ایونٹ: $eventTitleUr ⭐';
      case 'ongoing':
        return 'ایونٹ شروع ہو چکا ہے: $eventTitleUr 🔴';
      case 'completed':
        return 'ایونٹ مکمل ہوا: $eventTitleUr ✅';
      case 'cancelled':
        return 'اہم اطلاع: $eventTitleUr ⚠️';
      case 'coming soon':
      default:
        return 'ایونٹ کی معلومات: $eventTitleUr 📢';
    }
  }

  static String _getNotificationBodyForStatus(String eventTitle, String status) {
    switch (status.toLowerCase()) {
      case 'featured':
        return '$eventTitle is now Featured! Check the schedule and details.';
      case 'ongoing':
        return '$eventTitle is now Live & Ongoing! Join now.';
      case 'completed':
        return '$eventTitle has successfully concluded. JazakAllah Khair for participating!';
      case 'cancelled':
        return '$eventTitle has been cancelled or rescheduled.';
      case 'coming soon':
      default:
        return '$eventTitle is coming soon. Stay tuned for further updates!';
    }
  }

  static String _getNotificationBodyUrForStatus(String eventTitleUr, String status) {
    switch (status.toLowerCase()) {
      case 'featured':
        return '$eventTitleUr اب نمایاں ایونٹ ہے۔ شیڈول اور تفصیلات دیکھیں۔';
      case 'ongoing':
        return '$eventTitleUr اس وقت جاری ہے! ابھی شرکت کریں۔';
      case 'completed':
        return '$eventTitleUr کامیابی سے مکمل ہو گیا۔ شرکت کرنے پر جزاک اللہ خیراً!';
      case 'cancelled':
        return '$eventTitleUr منسوخ یا مؤخر کر دیا گیا ہے۔';
      case 'coming soon':
      default:
        return '$eventTitleUr جلد آ رہا ہے۔ مزید معلومات کے لیے باخبر رہیں!';
    }
  }

  // ── Masail CRUD ─────────────────────────────────────────────

  static Stream<List<MasailItemModel>> get masailStream {
    return _firestore
        .collection('masail_entries')
        .snapshots()
        .map((snap) {
          final list = <MasailItemModel>[];
          for (int i = 0; i < snap.docs.length; i++) {
            final doc = snap.docs[i];
            list.add(MasailItemModel.fromMap(doc.id, doc.data(), defaultOrderIndex: i));
          }
          list.sort((a, b) {
            final cmp = a.orderIndex.compareTo(b.orderIndex);
            if (cmp != 0) return cmp;
            return a.id.compareTo(b.id);
          });
          return list;
        });
  }

  static Future<void> addMasail(MasailItemModel item) async {
    final snap = await _firestore.collection('masail_entries').get();
    int maxIndex = -1;
    for (var doc in snap.docs) {
      final idx = (doc.data()['orderIndex'] as num?)?.toInt() ??
          (doc.data()['order'] as num?)?.toInt();
      if (idx != null && idx > maxIndex) {
        maxIndex = idx;
      }
    }
    if (maxIndex < snap.docs.length - 1) {
      maxIndex = snap.docs.length - 1;
    }
    final newIndex = maxIndex + 1;
    final map = item.toMap();
    map['orderIndex'] = newIndex;
    await _firestore.collection('masail_entries').add(map);
  }

  static Future<void> updateMasail(String id, Map<String, dynamic> data) async {
    await _firestore.collection('masail_entries').doc(id).update({
      ...data,
      'updated_at': FieldValue.serverTimestamp(),
    });
  }

  static Future<void> deleteMasail(String id) async {
    await _firestore.collection('masail_entries').doc(id).delete();
  }

  static Future<void> reorderMasail(List<String> orderedDocIds) async {
    if (orderedDocIds.isEmpty) return;
    const chunkSize = 400;
    for (int i = 0; i < orderedDocIds.length; i += chunkSize) {
      final batch = _firestore.batch();
      final end = (i + chunkSize < orderedDocIds.length) ? i + chunkSize : orderedDocIds.length;
      for (int j = i; j < end; j++) {
        final docRef = _firestore.collection('masail_entries').doc(orderedDocIds[j]);
        batch.update(docRef, {
          'orderIndex': j,
          'updated_at': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }
  }

  // ── Aqaid CRUD ──────────────────────────────────────────────

  static Stream<List<AqaidItemModel>> get aqaidStream {
    return _firestore
        .collection('aqaid_entries')
        .snapshots()
        .map((snap) {
          final list = <AqaidItemModel>[];
          for (int i = 0; i < snap.docs.length; i++) {
            final doc = snap.docs[i];
            list.add(AqaidItemModel.fromMap(doc.id, doc.data(), defaultOrderIndex: i));
          }
          list.sort((a, b) {
            final cmp = a.orderIndex.compareTo(b.orderIndex);
            if (cmp != 0) return cmp;
            return a.id.compareTo(b.id);
          });
          return list;
        });
  }

  static Future<void> addAqaid(AqaidItemModel item) async {
    final snap = await _firestore.collection('aqaid_entries').get();
    int maxIndex = -1;
    for (var doc in snap.docs) {
      final idx = (doc.data()['orderIndex'] as num?)?.toInt() ??
          (doc.data()['order'] as num?)?.toInt();
      if (idx != null && idx > maxIndex) {
        maxIndex = idx;
      }
    }
    if (maxIndex < snap.docs.length - 1) {
      maxIndex = snap.docs.length - 1;
    }
    final newIndex = maxIndex + 1;
    final map = item.toMap();
    map['orderIndex'] = newIndex;
    map['order'] = newIndex;
    await _firestore.collection('aqaid_entries').add(map);
  }

  static Future<void> updateAqaid(String id, Map<String, dynamic> data) async {
    await _firestore.collection('aqaid_entries').doc(id).update({
      ...data,
      'updated_at': FieldValue.serverTimestamp(),
    });
  }

  static Future<void> deleteAqaid(String id) async {
    await _firestore.collection('aqaid_entries').doc(id).delete();
  }

  static Future<void> reorderAqaid(List<String> orderedDocIds) async {
    if (orderedDocIds.isEmpty) return;
    const chunkSize = 400;
    for (int i = 0; i < orderedDocIds.length; i += chunkSize) {
      final batch = _firestore.batch();
      final end = (i + chunkSize < orderedDocIds.length) ? i + chunkSize : orderedDocIds.length;
      for (int j = i; j < end; j++) {
        final docRef = _firestore.collection('aqaid_entries').doc(orderedDocIds[j]);
        batch.update(docRef, {
          'orderIndex': j,
          'order': j,
          'updated_at': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }
  }

  // ── Daily Hadith / Ayat CRUD ────────────────────────────────

  static Stream<List<DailyContentModel>> get dailyContentStream {
    return _firestore
        .collection('daily_content')
        .snapshots()
        .map((snap) {
      final list = snap.docs
          .map((doc) => DailyContentModel.fromMap(doc.id, doc.data()))
          .toList();
      list.sort((a, b) {
        final aTime = a.updatedAt ?? a.createdAt ?? a.scheduledDate ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.updatedAt ?? b.createdAt ?? b.scheduledDate ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });
      return list;
    });
  }

  static Future<void> addDailyContent(DailyContentModel item) async {
    final normalizedType = (item.type.toLowerCase() == 'topic_of_the_day' ||
            item.type.toLowerCase() == 'topic')
        ? 'topicOfTheDay'
        : item.type;
    final payload = item.copyWith(type: normalizedType).toMap();
    payload['is_topic_of_the_day'] = normalizedType == 'topicOfTheDay';
    payload['created_at'] = FieldValue.serverTimestamp();
    payload['updated_at'] = FieldValue.serverTimestamp();
    await _firestore.collection('daily_content').add(payload);
  }

  static Future<void> updateDailyContent(String id, Map<String, dynamic> data) async {
    final normalizedData = Map<String, dynamic>.from(data);
    final rawType = (normalizedData['type'] as String?)?.trim();
    if (rawType != null && rawType.isNotEmpty) {
      final normalizedType = (rawType.toLowerCase() == 'topic_of_the_day' ||
              rawType.toLowerCase() == 'topic')
          ? 'topicOfTheDay'
          : rawType;
      normalizedData['type'] = normalizedType;
      normalizedData['is_topic_of_the_day'] = normalizedType == 'topicOfTheDay';
    }
    normalizedData['updated_at'] = FieldValue.serverTimestamp();
    await _firestore.collection('daily_content').doc(id).update(normalizedData);
  }

  static Future<void> deleteDailyContent(String id) async {
    await _firestore.collection('daily_content').doc(id).delete();
  }


  // ── Push Notifications ─────────────────────────────────────

  static Stream<List<Map<String, dynamic>>> get notificationsStream {
    return _firestore
        .collection('notifications')
        .snapshots()
        .map((snap) {
      final list = snap.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList();
      list.sort((a, b) {
        final aTime = a['sent_at'];
        final bTime = b['sent_at'];
        DateTime aDate = aTime is Timestamp
            ? aTime.toDate()
            : (aTime is String ? DateTime.tryParse(aTime) ?? DateTime.fromMillisecondsSinceEpoch(0) : DateTime.fromMillisecondsSinceEpoch(0));
        DateTime bDate = bTime is Timestamp
            ? bTime.toDate()
            : (bTime is String ? DateTime.tryParse(bTime) ?? DateTime.fromMillisecondsSinceEpoch(0) : DateTime.fromMillisecondsSinceEpoch(0));
        return bDate.compareTo(aDate); // newest first
      });
      return list;
    }).handleError((e) {
      if (kDebugMode) print('AdminService.notificationsStream error: $e');
      return <Map<String, dynamic>>[];
    });
  }

  /// Retrieves configured FCM Server Key from Firestore app_config.
  static Future<String?> getFcmServerKey() async {
    try {
      final doc = await _firestore.collection('app_config').doc('fcm_settings').get();
      if (doc.exists && doc.data() != null) {
        return doc.data()!['server_key'] as String?;
      }
    } catch (_) {}
    return null;
  }

  /// Saves FCM Server Key in Firestore app_config.
  static Future<void> saveFcmServerKey(String key) async {
    await _firestore.collection('app_config').doc('fcm_settings').set({
      'server_key': key.trim(),
      'updated_at': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  static String _routeForNotificationType(String type) {
    switch (type) {
      case 'event':
      case 'event_announcement':
      case 'event_update':
        return '/events';
      case 'question_answered':
      case 'question_received':
        return '/qna';
      default:
        return '/home';
    }
  }

  static Future<String> sendNotification({
    required String title,
    required String body,
    String? titleUr,
    String? bodyUr,
    String target = 'all_users',
    String type = 'broadcast',
    String? eventId,
  }) async {
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (cleanTitle.isEmpty || cleanBody.isEmpty) {
      if (kDebugMode) print('AdminService.sendNotification skipped: empty title or body.');
      return 'empty_ignored';
    }

    final cleanTarget = target.trim().isEmpty ? 'all_users' : target.trim();
    if (!shouldAllowOutgoingNotification(
      target: cleanTarget,
      type: type,
      title: cleanTitle,
      body: cleanBody,
      eventId: eventId,
    )) {
      if (kDebugMode) print('AdminService.sendNotification suppressed rapid duplicate.');
      return 'duplicate_ignored';
    }

    final cleanTitleUr = (titleUr != null && titleUr.trim().isNotEmpty) ? titleUr.trim() : cleanTitle;
    final cleanBodyUr = (bodyUr != null && bodyUr.trim().isNotEmpty) ? bodyUr.trim() : cleanBody;
    final route = _routeForNotificationType(type);

    final data = <String, dynamic>{
      'title': cleanTitle,
      'title_ur': cleanTitleUr,
      'body': cleanBody,
      'body_ur': cleanBodyUr,
      'target': cleanTarget,
      'type': type,
      // Prevent Cloud Function triggers (if deployed) from sending a second copy.
      'fcm_dispatched': true,
      'dispatch_source': 'client_fcm_v1',
      'status': 'sending',
      'sent_at': FieldValue.serverTimestamp(),
    };
    if (eventId != null && eventId.isNotEmpty) {
      data['event_id'] = eventId;
    }

    // 1. Write single record to Firestore notifications collection (for in-app notification center)
    final docRef = await _firestore.collection('notifications').add(data);

    String fcmResult = 'saved_to_database';

    // 2. Single authoritative FCM v1 dispatch (FcmV1Service handles safe fallback internally)
    try {
      final v1Sent = await FcmV1Service.sendBroadcast(
        title: cleanTitle,
        body: cleanBody,
        topic: cleanTarget,
        type: type,
        id: docRef.id,
        route: route,
        eventId: eventId,
      );
      if (v1Sent) {
        fcmResult = 'fcm_v1_success';
      }
    } catch (e) {
      if (kDebugMode) print('AdminService FCM v1 dispatch error: $e');
    }

    try {
      await docRef.update({
        'status': fcmResult == 'fcm_v1_success' ? 'delivered' : 'saved_only',
      });
    } catch (_) {}

    return fcmResult;
  }

  static Future<void> deleteNotification(String id) async {
    await _firestore.collection('notifications').doc(id).delete();
  }

  static Future<void> clearAllNotifications() async {
    final snap = await _firestore.collection('notifications').get();
    const chunkSize = 400;
    for (int i = 0; i < snap.docs.length; i += chunkSize) {
      final batch = _firestore.batch();
      final end = (i + chunkSize < snap.docs.length) ? i + chunkSize : snap.docs.length;
      for (int j = i; j < end; j++) {
        batch.delete(snap.docs[j].reference);
      }
      await batch.commit();
    }
  }


  // ── Questions & Answers (Q&A) Management ────────────────────

  static Stream<List<QuestionModel>> get questionsStream {
    return _firestore
        .collection('user_questions')
        .snapshots()
        .map((snap) {
      final list = snap.docs
          .map((doc) => QuestionModel.fromMap(doc.id, doc.data()))
          .toList();
      list.sort((a, b) {
        final aTime = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime); // newest first
      });
      return list;
    }).handleError((e) {
      if (kDebugMode) print('AdminService.questionsStream error: $e');
      return <QuestionModel>[];
    });
  }

  static Stream<int> get pendingQuestionsCountStream {
    return _firestore
        .collection('user_questions')
        .where('status', isEqualTo: 'Pending')
        .snapshots()
        .map((snap) => snap.docs.length);
  }

  /// Answers a question and atomically dispatches a single targeted 1-to-1 notification
  /// only when transitioning from unanswered -> Answered.
  static Future<bool> answerQuestion({
    required String questionId,
    required String answer,
    bool isPublic = false,
    required String answeredBy,
  }) async {
    final cleanAnswer = answer.trim();
    if (cleanAnswer.isEmpty) return false;

    final questionRef = _firestore.collection('user_questions').doc(questionId);
    QuestionModel? question;
    bool shouldNotify = false;

    await _firestore.runTransaction((tx) async {
      final doc = await tx.get(questionRef);
      if (!doc.exists || doc.data() == null) return;

      final data = doc.data()!;
      final parsed = QuestionModel.fromMap(doc.id, data);
      question = parsed;

      final alreadyNotified = data['answer_notification_sent'] == true;
      final canTargetUser = parsed.userId.isNotEmpty && parsed.userId != 'guest';
      shouldNotify = !parsed.isAnswered && !alreadyNotified && canTargetUser;

      final updateMap = <String, dynamic>{
        'status': 'Answered',
        'answer': cleanAnswer,
        'answered_by': answeredBy,
        'answered_at': FieldValue.serverTimestamp(),
        'updated_at': FieldValue.serverTimestamp(),
        'is_public': isPublic,
      };
      if (shouldNotify) {
        updateMap['answer_notification_sent'] = true;
      }

      tx.update(questionRef, updateMap);
    });

    if (question == null || !shouldNotify) {
      return false;
    }

    // Automated targeted 1-to-1 notification strictly once to the author
    try {
      const notifTitle = 'آپ کے سوال کا جواب دے دیا گیا ہے / Question Answered';
      const notifBody = 'علمائے کرام نے آپ کے سوال کا جواب فراہم کر دیا ہے۔ دیکھنے کے لیے ٹیپ کریں۔';

      final notifData = <String, dynamic>{
        'title': notifTitle,
        'title_ur': 'آپ کے سوال کا جواب دے دیا گیا ہے! ✍️',
        'title_en': 'Your Question Has Been Answered! ✍️',
        'body': notifBody,
        'body_ur': notifBody,
        'body_en': 'Admin has responded to your question regarding ${question!.category}. Tap to view.',
        'target': question!.userId,
        'user_id': question!.userId,
        'type': 'question_answered',
        'question_id': questionId,
        // Prevent Cloud Function triggers (if deployed) from sending a second copy.
        'fcm_dispatched': true,
        'dispatch_source': 'client_fcm_v1',
        'status': 'sending',
        'sent_at': FieldValue.serverTimestamp(),
      };

      if (question!.fcmToken != null && question!.fcmToken!.isNotEmpty) {
        notifData['fcm_token'] = question!.fcmToken;
        notifData['token'] = question!.fcmToken;
      }

      final notifDocRef = await _firestore.collection('notifications').add(notifData);

      // Pass exact Firestore notification doc ID so FCM and in-app listener share one canonical dedup ID.
      bool v1Sent = false;
      if (question!.fcmToken != null && question!.fcmToken!.isNotEmpty) {
        try {
          v1Sent = await FcmV1Service.sendToToken(
            fcmToken: question!.fcmToken!,
            title: notifTitle,
            body: notifBody,
            type: 'question_answered',
            id: notifDocRef.id,
            route: '/qna',
            questionId: questionId,
          );
        } catch (_) {}
      } else {
        try {
          v1Sent = await FcmV1Service.sendBroadcast(
            topic: 'user_${question!.userId}',
            title: notifTitle,
            body: notifBody,
            type: 'question_answered',
            id: notifDocRef.id,
            route: '/qna',
            questionId: questionId,
          );
        } catch (_) {}
      }

      try {
        await notifDocRef.update({
          'status': v1Sent ? 'delivered' : 'saved_only',
        });
      } catch (_) {}

      return v1Sent;
    } catch (e) {
      if (kDebugMode) print('AdminService.answerQuestion notification error: $e');
      return false;
    }
  }

  /// Permanently deletes a user question from Firestore.
  static Future<void> deleteQuestion(String questionId) async {
    await _firestore.collection('user_questions').doc(questionId).delete();
  }

  // ── User Management ─────────────────────────────────────────

  static Stream<List<AppUser>> get usersStream {
    return _firestore
        .collection('users')
        .snapshots()
        .map((snap) => snap.docs
            .map((doc) => AppUser.fromMap({'user_id': doc.id, ...doc.data()}))
            .toList());
  }

  static Future<void> toggleAdminStatus(String userId, bool currentStatus) async {
    await _firestore.collection('users').doc(userId).update({
      'is_admin': !currentStatus,
    });
  }

  // ── Global Counter Stats ─────────────────────────────────────

  static Map<String, dynamic> _lastGlobalCounterData = {
    'globalTotal': 0,
    'todayTotal': 0,
    'date': '',
  };

  /// Synchronously returns the most recent in-memory global counter data snapshot.
  static Map<String, dynamic> get currentGlobalCounterData => _lastGlobalCounterData;

  /// Resilient real-time stream listening directly and strictly to 'global_counter/main'
  /// extracting dynamic user recitations without any mock/dummy defaults.
  static Stream<Map<String, dynamic>> get globalCounterStream {
    return _firestore
        .collection('global_counter')
        .doc('main')
        .snapshots()
        .map((snap) {
          final data = snap.data();
          if (data != null && data.isNotEmpty) {
            final todayStr = DateTime.now().toIso8601String().split('T')[0];
            final docDate = (data['date'] ?? data['last_reset_date'] ?? data['lastUpdatedDate'])?.toString().split('T')[0];
            final isSameDay = docDate == todayStr;

            _lastGlobalCounterData = {
              'globalTotal': ((data['globalTotal'] ?? data['total_count'] ?? data['totalCount']) as num?)?.toInt() ?? 0,
              'todayTotal': isSameDay
                  ? (((data['todayTotal'] ?? data['today_count'] ?? data['globalToday']) as num?)?.toInt() ?? 0)
                  : 0,
              'date': data['date']?.toString() ?? '',
            };
            return _lastGlobalCounterData;
          }
          return _lastGlobalCounterData;
        })
        .handleError((error) {
          if (kDebugMode) print('AdminService.globalCounterStream error: $error');
        });
  }

  /// One-time fetch of global counter data strictly from global_counter/main.
  static Future<Map<String, dynamic>> fetchGlobalCounterStats() async {
    try {
      final snap = await _firestore.collection('global_counter').doc('main').get();
      if (snap.exists && snap.data() != null && snap.data()!.isNotEmpty) {
        final data = snap.data()!;
        final todayStr = DateTime.now().toIso8601String().split('T')[0];
        final docDate = (data['date'] ?? data['last_reset_date'] ?? data['lastUpdatedDate'])?.toString().split('T')[0];
        final isSameDay = docDate == todayStr;

        _lastGlobalCounterData = {
          'globalTotal': ((data['globalTotal'] ?? data['total_count'] ?? data['totalCount']) as num?)?.toInt() ?? 0,
          'todayTotal': isSameDay
              ? (((data['todayTotal'] ?? data['today_count'] ?? data['globalToday']) as num?)?.toInt() ?? 0)
              : 0,
          'date': data['date']?.toString() ?? '',
        };
        return _lastGlobalCounterData;
      }
    } catch (e) {
      if (kDebugMode) print('AdminService.fetchGlobalCounterStats error: $e');
    }
    return _lastGlobalCounterData;
  }

  // ── User Count & Leaderboard ─────────────────────────────────

  static int _lastUsersCount = 0;
  static int get currentUsersCount => _lastUsersCount;

  /// Real-time stream dynamically reflecting actual registered users in Firestore.
  static Stream<int> get usersCountStream {
    return _firestore
        .collection('users')
        .snapshots()
        .map((snap) {
          _lastUsersCount = snap.docs.length;
          return _lastUsersCount;
        })
        .handleError((error) {
          if (kDebugMode) print('AdminService.usersCountStream error: $error');
        });
  }

  /// Calculates total registered users strictly using Firestore count() aggregation.
  static Future<int> fetchTotalUsersCount() async {
    try {
      final countSnap = await _firestore.collection('users').count().get();
      _lastUsersCount = countSnap.count ?? 0;
      return _lastUsersCount;
    } catch (_) {
      try {
        final snap = await _firestore.collection('users').get();
        _lastUsersCount = snap.docs.length;
        return _lastUsersCount;
      } catch (e) {
        if (kDebugMode) print('AdminService.fetchTotalUsersCount error: $e');
        return _lastUsersCount;
      }
    }
  }

  /// Real-time stream of users for Leaderboard.
  /// Fetches all user docs without restricting to current_streak index, ensuring
  /// documents with alternative field names ('streak', 'currentStreak') are fully included,
  /// and sorts them by points / durood count descending, then streak descending.
  static Stream<List<AppUser>> get leaderboardUsersStream {
    return _firestore
        .collection('users')
        .snapshots()
        .map((snap) {
          final users = snap.docs
              .map((doc) => AppUser.fromMap({'user_id': doc.id, ...doc.data()}))
              .toList();
          users.sort((a, b) {
            // 1. Primary: Current Streak descending
            final streakCmp = b.streak.compareTo(a.streak);
            if (streakCmp != 0) return streakCmp;
            // 2. Secondary: Total Durood count descending
            final duroodA = a.myTotal > 0 ? a.myTotal : a.totalCount;
            final duroodB = b.myTotal > 0 ? b.myTotal : b.totalCount;
            final duroodCmp = duroodB.compareTo(duroodA);
            if (duroodCmp != 0) return duroodCmp;
            // 3. Tertiary: Total Points descending
            final pointsA = a.totalPoints > 0 ? a.totalPoints : a.duroodPoints;
            final pointsB = b.totalPoints > 0 ? b.totalPoints : b.duroodPoints;
            return pointsB.compareTo(pointsA);
          });
          return users;
        })
        .handleError((error) {
          if (kDebugMode) print('AdminService.leaderboardUsersStream error: $error');
        });
  }

  static Future<int> getTotalUserCount() async {
    try {
      final snap = await _firestore.collection('users').count().get();
      return snap.count ?? 0;
    } catch (e) {
      if (kDebugMode) print('AdminService.getTotalUserCount error: $e');
      return 0;
    }
  }

  // ── Active User Streams ───────────────────────────────────────

  /// Real-time stream of the active authenticated user's Firestore document snapshot ('users/{uid}').
  static Stream<DocumentSnapshot<Map<String, dynamic>>?> get activeUserDocStream {
    return FirebaseAuth.instance.authStateChanges().asyncExpand((user) {
      if (user == null) return Stream.value(null);
      return _firestore.collection('users').doc(user.uid).snapshots();
    });
  }

  /// Real-time stream of the active authenticated AppUser.
  static Stream<AppUser?> get activeAppUserStream {
    return FirebaseAuth.instance.authStateChanges().asyncExpand((user) {
      if (user == null) return Stream.value(null);
      return _firestore
          .collection('users')
          .doc(user.uid)
          .snapshots()
          .map((snap) {
            if (!snap.exists || snap.data() == null) return null;
            return AppUser.fromMap({'user_id': snap.id, ...snap.data()!});
          });
    });
  }
}
