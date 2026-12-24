import 'package:cloud_firestore/cloud_firestore.dart';

class DailyContentModel {
  final String id;
  final String type; // 'hadith', 'ayat', or 'topicOfTheDay' / 'topic_of_the_day'
  final String title;
  final String titleUr;
  final String arabicText;
  final String content;
  final String contentUr;
  final String citation;
  final String citationUr;
  final String imageUrl;
  final bool isActive;
  final bool isTopicOfTheDayFlag;
  final DateTime? scheduledDate;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const DailyContentModel({
    required this.id,
    this.type = 'hadith',
    required this.title,
    this.titleUr = '',
    this.arabicText = '',
    required this.content,
    this.contentUr = '',
    required this.citation,
    this.citationUr = '',
    this.imageUrl = '',
    this.isActive = true,
    bool isTopicOfTheDay = false,
    this.scheduledDate,
    this.createdAt,
    this.updatedAt,
  }) : isTopicOfTheDayFlag = isTopicOfTheDay;

  bool get isExplicitTopicType {
    final normalized = type.toLowerCase();
    return normalized == 'topicoftheday' ||
        normalized == 'topic_of_the_day' ||
        normalized == 'topic';
  }

  bool get isTopicOfTheDay => isExplicitTopicType || isTopicOfTheDayFlag;

  bool get isHadith => type.toLowerCase() == 'hadith';
  bool get isAyat => type.toLowerCase() == 'ayat';

  static String _pickFirstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) {
        return value;
      }
    }
    return '';
  }

  static DateTime? _parseDate(dynamic raw) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw);
    if (raw is int && raw > 0) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }

  factory DailyContentModel.fromMap(String id, Map<String, dynamic> map) {
    final date = _parseDate(map['scheduled_date'] ?? map['scheduledDate'] ?? map['date']);
    final created = _parseDate(map['created_at'] ?? map['createdAt'] ?? map['timestamp']);
    final updated = _parseDate(map['updated_at'] ?? map['updatedAt']);

    final resolvedTitle = _pickFirstNonEmpty(map, const [
      'title',
      'title_en',
      'titleEn',
      'topic',
      'topic_en',
      'topicEn',
    ]);

    final resolvedTitleUr = _pickFirstNonEmpty(map, const [
      'title_ur',
      'titleUr',
      'title_urdu',
      'topic_ur',
      'topicUr',
      'topic_urdu',
      'topicUrdu',
      'urdu_title',
      'urduTitle',
    ]);

    final resolvedArabic = _pickFirstNonEmpty(map, const [
      'arabic_text',
      'arabicText',
      'arabic',
      'matn',
      'text_ar',
    ]);

    final resolvedContent = _pickFirstNonEmpty(map, const [
      'content',
      'content_en',
      'contentEn',
      'text',
      'text_en',
      'textEn',
      'translation',
      'translation_en',
      'translationEn',
      'english_text',
      'englishText',
      'body',
      'body_en',
    ]);

    final resolvedContentUr = _pickFirstNonEmpty(map, const [
      'content_ur',
      'contentUr',
      'content_urdu',
      'text_ur',
      'textUr',
      'text_urdu',
      'urduText',
      'urdu_text',
      'translation_ur',
      'translationUr',
      'translation_urdu',
      'translationUrdu',
      'urdu_translation',
      'urdu',
      'body_ur',
      'body_urdu',
    ]);

    final resolvedCitation = _pickFirstNonEmpty(map, const [
      'citation',
      'citation_en',
      'citationEn',
      'book',
      'book_en',
      'reference',
      'reference_en',
      'referenceEn',
      'source',
    ]);

    final resolvedCitationUr = _pickFirstNonEmpty(map, const [
      'citation_ur',
      'citationUr',
      'citation_urdu',
      'book_ur',
      'bookUr',
      'book_urdu',
      'reference_ur',
      'referenceUr',
      'reference_urdu',
      'source_ur',
      'source_urdu',
    ]);

    final rawType = (map['type'] as String? ?? 'hadith').trim();
    final normalizedType = (rawType.toLowerCase() == 'topic_of_the_day' ||
            rawType.toLowerCase() == 'topic')
        ? 'topicOfTheDay'
        : rawType;

    return DailyContentModel(
      id: id,
      type: normalizedType,
      title: resolvedTitle,
      titleUr: resolvedTitleUr,
      arabicText: resolvedArabic,
      content: resolvedContent,
      contentUr: resolvedContentUr,
      citation: resolvedCitation,
      citationUr: resolvedCitationUr,
      imageUrl: map['image_url'] as String? ?? map['imageUrl'] as String? ?? '',
      isActive: map['is_active'] as bool? ?? map['isActive'] as bool? ?? true,
      isTopicOfTheDay: map['is_topic_of_the_day'] as bool? ??
          map['isTopicOfTheDay'] as bool? ??
          false,
      scheduledDate: date,
      createdAt: created,
      updatedAt: updated,
    );
  }

  Map<String, dynamic> toMap() => {
        'type': type,
        'title': title,
        'title_ur': titleUr,
        'arabic_text': arabicText,
        'content': content,
        'content_ur': contentUr,
        'citation': citation,
        'citation_ur': citationUr,
        'image_url': imageUrl,
        'is_active': isActive,
        'is_topic_of_the_day': isExplicitTopicType || isTopicOfTheDayFlag,
        'scheduled_date': scheduledDate != null
            ? Timestamp.fromDate(scheduledDate!)
            : FieldValue.serverTimestamp(),
        'created_at': createdAt != null
            ? Timestamp.fromDate(createdAt!)
            : FieldValue.serverTimestamp(),
        'updated_at': updatedAt != null
            ? Timestamp.fromDate(updatedAt!)
            : FieldValue.serverTimestamp(),
      };

  DailyContentModel copyWith({
    String? id,
    String? type,
    String? title,
    String? titleUr,
    String? arabicText,
    String? content,
    String? contentUr,
    String? citation,
    String? citationUr,
    String? imageUrl,
    bool? isActive,
    bool? isTopicOfTheDay,
    DateTime? scheduledDate,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return DailyContentModel(
      id: id ?? this.id,
      type: type ?? this.type,
      title: title ?? this.title,
      titleUr: titleUr ?? this.titleUr,
      arabicText: arabicText ?? this.arabicText,
      content: content ?? this.content,
      contentUr: contentUr ?? this.contentUr,
      citation: citation ?? this.citation,
      citationUr: citationUr ?? this.citationUr,
      imageUrl: imageUrl ?? this.imageUrl,
      isActive: isActive ?? this.isActive,
      isTopicOfTheDay: isTopicOfTheDay ?? this.isTopicOfTheDay,
      scheduledDate: scheduledDate ?? this.scheduledDate,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  static bool _containsUrduOrArabic(String text) {
    // Strip common honorific ligatures (ﷺ U+FDFA, ﷻ U+FDFB) so English text containing them
    // is not misclassified as Urdu/Arabic script.
    final cleaned = text.replaceAll(RegExp(r'[\uFDFA\uFDFB]'), '');
    return RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]').hasMatch(cleaned);
  }

  String getTitle(bool isUrdu) {
    if (isUrdu) {
      if (titleUr.isNotEmpty) return titleUr;
      if (title.isNotEmpty && _containsUrduOrArabic(title)) return title;
      if (isTopicOfTheDay) return 'آج کا خاص موضوع';
      return isAyat ? 'آج کی آیت' : 'آج کی حدیث';
    } else {
      if (title.isNotEmpty && !_containsUrduOrArabic(title)) return title;
      if (isTopicOfTheDay) return 'Topic of the Day';
      return isAyat ? 'Ayat of the Day' : 'Hadees of the Day';
    }
  }

  String getContent(bool isUrdu) {
    if (isUrdu) {
      if (contentUr.isNotEmpty) return contentUr;
      if (content.isNotEmpty && _containsUrduOrArabic(content)) return content;
      if (content.isNotEmpty) return content;
      return 'جو شخص مجھ پر ایک بار درود بھیجتا ہے، اللہ تعالیٰ اس پر دس رحمتیں نازل فرماتا ہے۔';
    } else {
      if (content.isNotEmpty && !_containsUrduOrArabic(content)) return content;
      if (content.isNotEmpty) return content;
      if (contentUr.isNotEmpty) return contentUr;
      return 'Whoever sends blessings upon me once, Allah will send blessings upon him ten times.';
    }
  }

  String getCitation(bool isUrdu) {
    if (isUrdu) {
      if (citationUr.isNotEmpty) {
        return citationUr.startsWith('حوالہ:') ? citationUr : 'حوالہ: $citationUr';
      }
      if (citation.isNotEmpty) {
        return citation.startsWith('حوالہ:') ? citation : 'حوالہ: $citation';
      }
      if (isTopicOfTheDay) return 'حوالہ: منتخب کتب و احادیث';
      return isAyat ? 'حوالہ: سورۃ الاحزاب (۳۳:۵۶)' : 'حوالہ: صحیح مسلم ۴۰۸';
    } else {
      if (citation.isNotEmpty && !_containsUrduOrArabic(citation)) {
        return citation.startsWith('Reference:') ? citation : 'Reference: $citation';
      }
      if (citation.isNotEmpty) return citation;
      if (citationUr.isNotEmpty) return citationUr;
      if (isTopicOfTheDay) return 'Reference: Selected Islamic Texts';
      return isAyat ? 'Reference: Surah Al-Ahzab (33:56)' : 'Reference: Sahih Muslim 408';
    }
  }
}
