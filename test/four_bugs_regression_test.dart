import 'package:flutter_test/flutter_test.dart';
import 'package:islamic_app/core/models/daily_content_model.dart';
import 'package:islamic_app/core/utils/streak_helper.dart';
import 'package:islamic_app/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Bug 1: Single-Delivery Notification Deduplication', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      NotificationService.clearDeduplicationCache();
    });

    test('resolveDedupKey prioritizes doc id, then question, event, messageId, then content', () {
      expect(
        NotificationService.resolveDedupKey(
          {'id': 'doc_1', 'questionId': 'q_9', 'eventId': 'e_7'},
          messageId: 'msg_1',
        ),
        equals('doc_1'),
      );
      expect(
        NotificationService.resolveDedupKey(
          {'questionId': '99', 'eventId': 'e_7'},
          messageId: 'msg_1',
        ),
        equals('q_99'),
      );
      expect(
        NotificationService.resolveDedupKey(
          {'eventId': '42'},
          messageId: 'msg_1',
        ),
        equals('e_42'),
      );
      expect(
        NotificationService.resolveDedupKey(
          {},
          messageId: 'msg_123',
        ),
        equals('msg_123'),
      );
      expect(
        NotificationService.resolveDedupKey(
          {},
          title: 'Hello',
          body: 'World',
        ),
        equals('Hello|World'),
      );
    });

    test('recordBackgroundDelivery persists dedup key and suppresses duplicate check', () async {
      await NotificationService.recordBackgroundDelivery(
        dedupKey: 'notif_bg_001',
        uid: 'guest',
      );
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('delivered_heads_up_ids_set_guest') ?? [];
      expect(saved, contains('notif_bg_001'));
      expect(
        NotificationService.isDuplicateNotification('notif_bg_001', 'Title', 'Body'),
        isTrue,
      );
    });
  });

  group('Bug 3: DailyContentModel Update & Topic Priority', () {
    test('fromMap parses updated_at, falls back past empty string aliases, and normalizes topic type', () {
      final model = DailyContentModel.fromMap('dc_1', {
        'type': 'topic_of_the_day',
        'title': '',
        'title_en': 'Friday Salawat',
        'content': 'Send abundant blessings on Friday.',
        'citation': 'Sunan Abi Dawud 1047',
        'created_at': '2026-12-20T08:00:00Z',
        'updated_at': '2026-12-24T12:00:00Z',
      });

      expect(model.type, equals('topicOfTheDay'));
      expect(model.isExplicitTopicType, isTrue);
      expect(model.isTopicOfTheDay, isTrue);
      expect(model.title, equals('Friday Salawat'));
      expect(model.updatedAt, isNotNull);
      expect(model.updatedAt!.isAfter(model.createdAt!), isTrue);
    });

    test('Explicit topicOfTheDay sorts above Hadith flagged with is_topic_of_the_day', () {
      final hadithFlagged = DailyContentModel.fromMap('h_1', {
        'type': 'hadith',
        'title': 'Hadith Flagged',
        'content': 'Content',
        'citation': 'Muslim',
        'is_topic_of_the_day': true,
        'updated_at': '2026-12-24T15:00:00Z',
      });
      final explicitTopic = DailyContentModel.fromMap('t_1', {
        'type': 'topicOfTheDay',
        'title': 'Actual Topic',
        'content': 'Topic Content',
        'citation': 'Dalail',
        'is_topic_of_the_day': true,
        'updated_at': '2026-12-24T10:00:00Z',
      });

      final items = [hadithFlagged, explicitTopic];
      items.sort((a, b) {
        if (a.isExplicitTopicType != b.isExplicitTopicType) {
          return a.isExplicitTopicType ? -1 : 1;
        }
        final aTime = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });

      expect(items.first.id, equals('t_1'));
    });

    test('Updated older Hadith sorts first via updatedAt so mobile reflects edits immediately', () {
      final newerCreated = DailyContentModel.fromMap('h_new', {
        'type': 'hadith',
        'title': 'Unedited Newer',
        'content': 'Old text',
        'citation': 'Ref 1',
        'created_at': '2026-12-23T08:00:00Z',
      });
      final olderEdited = DailyContentModel.fromMap('h_old_edited', {
        'type': 'hadith',
        'title': 'Edited Older',
        'content': 'Updated text',
        'citation': 'Ref 2',
        'created_at': '2026-12-20T08:00:00Z',
        'updated_at': '2026-12-24T16:00:00Z',
      });

      final items = [newerCreated, olderEdited];
      items.sort((a, b) {
        final aTime = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });

      expect(items.first.id, equals('h_old_edited'));
    });
  });

  group('Bug 4: Transactional Global Rollover & Sum Consistency', () {
    Map<String, dynamic> applyGlobalIncrement({
      required int existingTotal,
      required int existingToday,
      required String existingDate,
      required String todayStr,
      required int diff,
    }) {
      final nextTotal = existingTotal + diff;
      int nextToday;
      String nextDate;
      if (existingDate.isEmpty || todayStr.compareTo(existingDate) > 0) {
        nextToday = diff;
        nextDate = todayStr;
      } else if (existingDate == todayStr) {
        nextToday = existingToday + diff;
        nextDate = todayStr;
      } else {
        // Device clock is behind stored date: never regress date or wipe tomorrow
        nextToday = existingToday;
        nextDate = existingDate;
      }
      return {
        'globalTotal': nextTotal,
        'todayTotal': nextToday,
        'date': nextDate,
      };
    }

    test('Same day adds diff cleanly to both globalTotal and todayTotal', () {
      final res = applyGlobalIncrement(
        existingTotal: 1000,
        existingToday: 50,
        existingDate: '2026-12-24',
        todayStr: '2026-12-24',
        diff: 7,
      );
      expect(res['globalTotal'], equals(1007));
      expect(res['todayTotal'], equals(57));
      expect(res['date'], equals('2026-12-24'));
    });

    test('New day rollover resets todayTotal strictly to diff (never yesterday + diff)', () {
      final res = applyGlobalIncrement(
        existingTotal: 1000,
        existingToday: 50,
        existingDate: '2026-12-24',
        todayStr: '2026-12-25',
        diff: 3,
      );
      expect(res['globalTotal'], equals(1003));
      expect(res['todayTotal'], equals(3));
      expect(res['date'], equals('2026-12-25'));
    });

    test('Behind-clock device never regresses date or wipes tomorrow count', () {
      final res = applyGlobalIncrement(
        existingTotal: 1003,
        existingToday: 3,
        existingDate: '2026-12-25',
        todayStr: '2026-12-24',
        diff: 5,
      );
      expect(res['globalTotal'], equals(1008));
      expect(res['todayTotal'], equals(3));
      expect(res['date'], equals('2026-12-25'));
    });

    test('StreakHelper calendar date comparison aligns ISO timestamps and YYYY-MM-DD', () {
      expect(
        StreakHelper.toCalendarDateString('2026-12-24T20:59:17.000'),
        equals('2026-12-24'),
      );
      expect(
        StreakHelper.isSameDay('2026-12-24T23:59:59Z', '2026-12-24'),
        isTrue,
      );
    });
  });
}
