import 'package:flutter_test/flutter_test.dart';
import 'package:islamic_app/core/models/app_user.dart';
import 'package:islamic_app/core/models/daily_content_model.dart';
import 'package:islamic_app/core/providers/language_provider.dart';
import 'package:islamic_app/core/utils/streak_helper.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Core Bugfix Verification Tests', () {
    test('AppUser respects explicit zero on canonical fields instead of falling back to stale legacy values', () {
      final today = DateTime.now().toIso8601String().split('T')[0];
      final user = AppUser.fromMap({
        'user_id': 'u_zero_test',
        'email': 'test@example.com',
        'username': 'Tester',
        'myTotal': 0,
        'personal_total_durood': 500,
        'myToday': 0,
        'personal_today_durood': 200,
        'totalPoints': 0,
        'durood_points': 300,
        'lastActiveDate': today,
      });

      expect(user.myTotal, equals(0));
      expect(user.myToday, equals(0));
      expect(user.duroodPoints, equals(0));
      expect(user.totalCount, equals(0));
    });

    test('DailyContentModel keeps English titles/citations containing ﷺ or ﷻ', () {
      const model = DailyContentModel(
        id: 'dc_test',
        type: 'hadith',
        title: 'Love of Prophet ﷺ',
        titleUr: 'نبی کریم ﷺ کی محبت',
        content: 'Sending Salawat upon the Prophet ﷺ brings peace.',
        citation: 'Sahih Muslim ﷺ Edition (408)',
      );

      expect(model.getTitle(false), equals('Love of Prophet ﷺ'));
      expect(model.getTitle(true), equals('نبی کریم ﷺ کی محبت'));
      expect(model.getCitation(false), equals('Reference: Sahih Muslim ﷺ Edition (408)'));
    });

    test('StreakHelper calendar day difference handles DST transition dates via UTC', () {
      // Across US DST spring-forward (March 8, 2026) and fall-back (November 1, 2026)
      expect(StreakHelper.calendarDaysDifference('2026-03-07', '2026-03-08'), equals(1));
      expect(StreakHelper.calendarDaysDifference('2026-03-08', '2026-03-09'), equals(1));
      expect(StreakHelper.calendarDaysDifference('2026-10-31', '2026-11-01'), equals(1));
      expect(StreakHelper.calendarDaysDifference('2026-11-01', '2026-11-02'), equals(1));
      expect(StreakHelper.getYesterdayDateString(DateTime(2026, 11, 2)), equals('2026-11-01'));
    });

    test('LanguageProvider ignores unsupported language codes', () async {
      SharedPreferences.setMockInitialValues({});
      final lp = LanguageProvider();
      await lp.setLanguage('en');
      await lp.setLanguage('fr');
      expect(lp.locale.languageCode, equals('en'));
      await lp.setLanguage('ur');
      expect(lp.locale.languageCode, equals('ur'));
      await lp.setLanguage('invalid');
      expect(lp.locale.languageCode, equals('ur'));
    });
  });
}
