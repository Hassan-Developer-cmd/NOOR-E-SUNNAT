import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;

class FcmV1Service {
  static const String projectId = 'islamic-app-ed1ed';
  static const String fcmV1Endpoint =
      'https://fcm.googleapis.com/v1/projects/$projectId/messages:send';
  static const String cloudFunctionProxyEndpoint =
      'https://us-central1-islamic-app-ed1ed.cloudfunctions.net/sendFCMBroadcastHttp';

  /// Embedded fallback Service Account configuration (islamic-app-ed1ed)
  static const Map<String, dynamic> _embeddedServiceAccount = {
    "type": "service_account",
    "project_id": "islamic-app-ed1ed",
    "private_key_id": "4c86a78ce111801435edc56080a39fead51467a5",
    "private_key":
        "-----BEGIN PRIVATE KEY-----\nMIIEvwIBADANBgkqhkiG9w0BAQEFAASCBKkwggSlAgEAAoIBAQDK4DwpxziXhR+x\n/4KFwFIyICJDZj7r6i0xwVYfYaRZNPd3SuTYOtAnpYlSfGDxi4AEJY7KWvDZZWjS\n2Cg15SLYcxZ+9c8l1OH/VVwD8pSoNm3ualylEwStE9WnHqtpSQjfwg39ftUOSHgi\nvFm1Va6ctSYmvAoJXo2zAqhUvuz9iEkKY5rwtxg4R/TM6DXrD2CMj9hOuAuhgigt\nQrz8IudE0x1NtRb9jHlgyH7mGYF3vlJY3wlvkORjrTpPvI0FdKBU7slf+u2JZ9Nc\nmiQbbj8DXjIDxoQwn771apu2uX3acwxazGJjfSa9a2BRHxL0kLMJDZ90H7HJHZfY\noQ1KFXX7AgMBAAECggEANsn2FYZS90Chfa22by6wRA8/kZo0VfwJNo2zF4iEHP9b\n8aCNSwQfIQXonxkuCS2WZghKlsWWk+96Lq7ntR5rma8DHUh/KAVk/1LrJbnGgeMp\nLyEUYhRPx/o6UgbLXgS2W8+JfbNaEKBrqV3akElSfcnCQuW3hC4/8F9AXJqvYAyK\nLAvdqzQ/IFm5BUlBwB5BF7QFejE7gA6dQNAuALChnYH5ERwxWvsdcsZqTtLrMXiq\nbrRoTO38/3vH84Q6EvjXaL99r0fKkx50zJx4FoVFOZGxAd07efw+i4Qcnm9RfnaF\n39hR5JhPafmgGtS1JMnSGqqc1MToWs00taqangHP8QKBgQDmAmiEi3F1dIrdK8ky\nNIRBX8vG5gU43LAiAm7RSTKGCewTTZcS6uIraTWt/sxI7ZhwrxwsWrZ8ClbrrWBG\nR1G44DmKZRZkvCYE+bduHDrdfpnGLIS0BLSTdMpDNJ4vTIHv+bARLFo1xdhg1pSN\n2Wz6ZJS+9fOIZlefKhiDoU/XAwKBgQDhzOxhsdTpjsX3x4E9WNhQR/Ts04Fu0Vg7\nX+A3xH09v2ZJLazmY9wgjSnDGe/pqUqMo0iZObt/t1P4309AB0wFILAA9hkkc4HE\ngZ4vNMVBR81lJoCcgK6osVFEwb/lEiwelkcey3Z8WnqnW1hB8SpN0W5Ayg4PYjN8\nc5ZvAe/XqQKBgQDB1t+8bEPnB5uLvz3lCKs46QG0Et/txtbNIp2/1N82ZSBGOEqM\nT9ThXt41T5lcEJg6xuiIXL6TlKciIVAUikBN/PGhN4YCySmFYen7auEVD3+KqrP/\nfkOsTW2z66EwHVsYIaYHIwi3bo/nNI+nZ8hW0PMmZ+KgXheT9IcKT6UYfwKBgQDd\nzAQ5povEa8kMLb1GfFnm6fetFckjCKHJmNDPFsQK/lJD+YjHujmFBASMr5KZDAC9\nirqKQEpsFrF2WiwnccN7mfMozpQ92PQUCVpPdl94U0ZvYFWe5UwrShnRFxwesC4E\nUYtEtYkKd3nZoIFeLL1oORs6qv8Kn2SBj6yqF9X3GQKBgQCBb8e2pyHAF611gTRY\n7SqP+sIKrP9254Sj4/BpZ7T4tJXrpf35ELSamuHBei9Mig3VaF/BfA2QOC7UheZP\nXGjDpndJMA/s8GDaZQ32H8u2DMJTm4TdZHSXprBKr0cA38qjvaIektJjNlDJI18E\n2k1kDXQMkPejsMO2HR/2IbMxdw==\n-----END PRIVATE KEY-----\n",
    "client_email":
        "firebase-adminsdk-fbsvc@islamic-app-ed1ed.iam.gserviceaccount.com",
    "client_id": "114161757705768045022",
    "auth_uri": "https://accounts.google.com/o/oauth2/auth",
    "token_uri": "https://oauth2.googleapis.com/token",
    "auth_provider_x509_cert_url":
        "https://www.googleapis.com/oauth2/v1/certs",
    "client_x509_cert_url":
        "https://www.googleapis.com/robot/v1/metadata/x509/firebase-adminsdk-fbsvc%40islamic-app-ed1ed.iam.gserviceaccount.com",
    "universe_domain": "googleapis.com",
  };

  static AccessToken? _cachedToken;
  static String? _cachedServiceAccountJson;

  /// Loads service account JSON from memory, local file, Firestore app_config, or embedded fallback.
  static Future<Map<String, dynamic>> getServiceAccountCredentials() async {
    // 1. Check in-memory cached string
    if (_cachedServiceAccountJson != null) {
      try {
        return jsonDecode(_cachedServiceAccountJson!) as Map<String, dynamic>;
      } catch (_) {}
    }

    // 2. Check local file (if running in IO environment)
    if (!kIsWeb) {
      try {
        final file = File('service-account.json');
        if (file.existsSync()) {
          final content = await file.readAsString();
          _cachedServiceAccountJson = content;
          return jsonDecode(content) as Map<String, dynamic>;
        }
      } catch (e) {
        if (kDebugMode) print('FcmV1Service file read note: $e');
      }
    }

    // 3. Check Firestore app_config collection
    try {
      final doc = await FirebaseFirestore.instance
          .collection('app_config')
          .doc('fcm_v1_credentials')
          .get();
      if (doc.exists && doc.data() != null) {
        final rawJson = doc.data()!['service_account_json'] as String?;
        if (rawJson != null && rawJson.isNotEmpty) {
          _cachedServiceAccountJson = rawJson;
          return jsonDecode(rawJson) as Map<String, dynamic>;
        }
        if (doc.data()!['client_email'] != null) {
          return Map<String, dynamic>.from(doc.data()!);
        }
      }
    } catch (e) {
      if (kDebugMode) print('FcmV1Service firestore read note: $e');
    }

    // 4. Return embedded fallback credentials
    return Map<String, dynamic>.from(_embeddedServiceAccount);
  }

  /// Saves or updates the Service Account JSON in Firestore app_config
  static Future<void> saveServiceAccountCredentials(String jsonStr) async {
    _cachedServiceAccountJson = jsonStr.trim();
    _cachedToken = null;
    await FirebaseFirestore.instance
        .collection('app_config')
        .doc('fcm_v1_credentials')
        .set({
      'service_account_json': jsonStr.trim(),
      'updated_at': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// Generates a valid OAuth2 Bearer Access Token for FCM v1.
  static Future<String?> getOAuth2AccessToken() async {
    // Return cached token if still valid (with 60-second buffer)
    if (_cachedToken != null) {
      final now = DateTime.now().toUtc();
      if (_cachedToken!.expiry.isAfter(now.add(const Duration(seconds: 60)))) {
        return _cachedToken!.data;
      }
    }

    try {
      final credsMap = await getServiceAccountCredentials();
      final credentials = ServiceAccountCredentials.fromJson(credsMap);
      final scopes = ['https://www.googleapis.com/auth/firebase.messaging'];
      final client = await clientViaServiceAccount(credentials, scopes);
      _cachedToken = client.credentials.accessToken;
      client.close();
      return _cachedToken?.data;
    } catch (e) {
      if (kDebugMode) print('FcmV1Service OAuth2 Token Error: $e');
      return null;
    }
  }

  /// Builds strictly typed FCM v1 broadcast payload for topic targeting.
  static Map<String, dynamic> buildBroadcastPayload({
    required String title,
    required String body,
    String topic = 'all_users',
    String type = 'broadcast',
    String? id,
    String? route,
    String? eventId,
    String? questionId,
  }) {
    final cleanTopic = topic.replaceAll('/topics/', '').trim();
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    final rawCollapseId = (id != null && id.trim().isNotEmpty)
        ? id.trim()
        : ((questionId != null && questionId.trim().isNotEmpty)
            ? 'q_${questionId.trim()}'
            : '');
    final collapseId = rawCollapseId.length > 64
        ? rawCollapseId.substring(0, 64)
        : rawCollapseId;

    final androidNotification = <String, dynamic>{
      'channel_id': 'high_importance_channel',
      'sound': 'default',
      'default_sound': true,
      'default_vibrate_timings': true,
      'notification_priority': 'PRIORITY_MAX',
      if (collapseId.isNotEmpty) 'tag': collapseId,
    };

    return {
      'message': {
        'topic': cleanTopic,
        'notification': {
          'title': cleanTitle,
          'body': cleanBody,
        },
        'data': {
          'click_action': 'FLUTTER_NOTIFICATION_CLICK',
          'type': type,
          'title': cleanTitle,
          'body': cleanBody,
          'route': route ?? '/home',
          'id': collapseId,
          'eventId': eventId ?? '',
          'questionId': questionId ?? '',
        },
        'android': {
          'priority': 'HIGH',
          'notification': androidNotification,
        },
        'apns': {
          if (collapseId.isNotEmpty)
            'headers': {
              'apns-collapse-id': collapseId,
            },
          'payload': {
            'aps': {
              'sound': 'default',
              'content-available': 1,
            },
          },
        },
      },
    };
  }

  /// Builds strictly typed FCM v1 payload for 1-to-1 device token targeting.
  static Map<String, dynamic> buildTokenPayload({
    required String fcmToken,
    required String title,
    required String body,
    String type = 'question_answered',
    String? id,
    String? route,
    String? questionId,
  }) {
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    final rawCollapseId = (id != null && id.trim().isNotEmpty)
        ? id.trim()
        : ((questionId != null && questionId.trim().isNotEmpty)
            ? 'q_${questionId.trim()}'
            : '');
    final collapseId = rawCollapseId.length > 64
        ? rawCollapseId.substring(0, 64)
        : rawCollapseId;

    final androidNotification = <String, dynamic>{
      'channel_id': 'high_importance_channel',
      'sound': 'default',
      'default_sound': true,
      'default_vibrate_timings': true,
      'notification_priority': 'PRIORITY_MAX',
      if (collapseId.isNotEmpty) 'tag': collapseId,
    };

    return {
      'message': {
        'token': fcmToken.trim(),
        'notification': {
          'title': cleanTitle,
          'body': cleanBody,
        },
        'data': {
          'click_action': 'FLUTTER_NOTIFICATION_CLICK',
          'type': type,
          'title': cleanTitle,
          'body': cleanBody,
          'route': route ?? '/qna',
          'id': collapseId,
          'questionId': questionId ?? '',
        },
        'android': {
          'priority': 'HIGH',
          'notification': androidNotification,
        },
        'apns': {
          if (collapseId.isNotEmpty)
            'headers': {
              'apns-collapse-id': collapseId,
            },
          'payload': {
            'aps': {
              'sound': 'default',
              'content-available': 1,
            },
          },
        },
      },
    };
  }

  static const Duration _httpTimeout = Duration(seconds: 15);

  /// Dispatches a prepared FCM v1 payload exactly once, only falling back when
  /// Google definitely did NOT accept the message (never retrying ambiguous timeouts/5xx).
  static Future<bool> _dispatchPayloadOnce({
    required Map<String, dynamic> payload,
    required Map<String, dynamic> proxyBody,
    required String logLabel,
  }) async {
    bool shouldTryProxy = false;

    // 1. Direct FCM v1 HTTP Dispatch via Google Authenticated Client
    AuthClient? client;
    try {
      final credsMap = await getServiceAccountCredentials();
      final credentials = ServiceAccountCredentials.fromJson(credsMap);
      final scopes = ['https://www.googleapis.com/auth/firebase.messaging'];
      client = await clientViaServiceAccount(credentials, scopes);
      final response = await client
          .post(
            Uri.parse(fcmV1Endpoint),
            headers: {
              'Content-Type': 'application/json; charset=UTF-8',
            },
            body: jsonEncode(payload),
          )
          .timeout(_httpTimeout);

      if (kDebugMode) {
        print('$logLabel status: ${response.statusCode} response: ${response.body}');
      }

      if (response.statusCode == 200) {
        return true;
      }
      // Do NOT retry on ambiguous 5xx server responses — FCM may have already accepted the push.
      if (response.statusCode >= 500) {
        return false;
      }
      // Only fall back to bearer/proxy for auth failures.
      if (response.statusCode != 401 && response.statusCode != 403) {
        return false;
      }
      shouldTryProxy = true;
    } on TimeoutException catch (e) {
      if (kDebugMode) print('$logLabel timeout (no retry to avoid duplicate push): $e');
      return false;
    } catch (e) {
      if (kDebugMode) print('$logLabel auth client note: $e');
      // Only fall back on Web (where CORS/auth client can fail before HTTP reaches Google).
      // On mobile/IO, avoid retrying ambiguous transport errors that could double-deliver.
      if (!kIsWeb) return false;
      shouldTryProxy = true;
    } finally {
      client?.close();
    }

    // 2. Fallback: Direct FCM v1 HTTP POST using cached Bearer token
    if (shouldTryProxy) {
      try {
        final token = await getOAuth2AccessToken();
        if (token != null) {
          final response = await http
              .post(
                Uri.parse(fcmV1Endpoint),
                headers: {
                  'Authorization': 'Bearer $token',
                  'Content-Type': 'application/json; charset=UTF-8',
                },
                body: jsonEncode(payload),
              )
              .timeout(_httpTimeout);

          if (kDebugMode) {
            print('$logLabel bearer status: ${response.statusCode} response: ${response.body}');
          }

          if (response.statusCode == 200) {
            return true;
          }
          if (response.statusCode >= 500 || (response.statusCode != 401 && response.statusCode != 403)) {
            return false;
          }
        }
      } on TimeoutException catch (e) {
        if (kDebugMode) print('$logLabel bearer timeout (no retry to avoid duplicate push): $e');
        return false;
      } catch (e) {
        if (kDebugMode) print('$logLabel direct bearer note: $e');
      }
    }

    // 3. Last-resort fallback to Cloud Function HTTP Proxy (CORS-enabled for Web browsers)
    try {
      final proxyResponse = await http
          .post(
            Uri.parse(cloudFunctionProxyEndpoint),
            headers: {
              'Content-Type': 'application/json; charset=UTF-8',
            },
            body: jsonEncode(proxyBody),
          )
          .timeout(_httpTimeout);

      if (kDebugMode) {
        print('$logLabel proxy status: ${proxyResponse.statusCode} response: ${proxyResponse.body}');
      }

      if (proxyResponse.statusCode == 200) {
        return true;
      }
    } catch (proxyError) {
      if (kDebugMode) {
        print('$logLabel proxy note: $proxyError');
      }
    }

    return false;
  }

  /// Sends a broadcast push notification to a topic (default: "all_users") via FCM v1 REST API.
  static Future<bool> sendBroadcast({
    required String title,
    required String body,
    String topic = 'all_users',
    String type = 'broadcast',
    String? id,
    String? route,
    String? eventId,
    String? questionId,
  }) async {
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (cleanTitle.isEmpty || cleanBody.isEmpty) {
      if (kDebugMode) print('FcmV1Service.sendBroadcast skipped: empty title or body.');
      return false;
    }

    final cleanTopic = topic.replaceAll('/topics/', '').trim();
    if (cleanTopic.isEmpty) return false;

    final payload = buildBroadcastPayload(
      title: cleanTitle,
      body: cleanBody,
      topic: cleanTopic,
      type: type,
      id: id,
      route: route,
      eventId: eventId,
      questionId: questionId,
    );

    return _dispatchPayloadOnce(
      payload: payload,
      proxyBody: {
        'title': cleanTitle,
        'body': cleanBody,
        'target': cleanTopic,
        'type': type,
        'route': route ?? '/home',
        'id': id ?? '',
        'eventId': eventId ?? '',
        'questionId': questionId ?? '',
      },
      logLabel: 'FcmV1Service.sendBroadcast',
    );
  }

  /// Sends a targeted 1-to-1 push notification directly to a specific device FCM token via FCM v1 REST API.
  static Future<bool> sendToToken({
    required String fcmToken,
    required String title,
    required String body,
    String type = 'question_answered',
    String? id,
    String? route,
    String? questionId,
  }) async {
    final cleanToken = fcmToken.trim();
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    if (cleanToken.isEmpty || cleanTitle.isEmpty || cleanBody.isEmpty) {
      if (kDebugMode) print('FcmV1Service.sendToToken skipped: empty token, title, or body.');
      return false;
    }

    final payload = buildTokenPayload(
      fcmToken: cleanToken,
      title: cleanTitle,
      body: cleanBody,
      type: type,
      id: id,
      route: route,
      questionId: questionId,
    );

    return _dispatchPayloadOnce(
      payload: payload,
      proxyBody: {
        'fcmToken': cleanToken,
        'title': cleanTitle,
        'body': cleanBody,
        'type': type,
        'route': route ?? '/qna',
        'id': id ?? '',
        'questionId': questionId ?? '',
      },
      logLabel: 'FcmV1Service.sendToToken',
    );
  }
}

