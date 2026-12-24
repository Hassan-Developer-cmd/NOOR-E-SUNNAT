import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/utils/streak_helper.dart';
import 'auth_service.dart';

/// Holds a snapshot of all counter values for the UI to consume.
class CounterSnapshot {
  final int globalTotal;
  final int globalToday;
  final int personalTotal;
  final int personalToday;
  final int currentStreak;
  final int duroodPoints;

  const CounterSnapshot({
    this.globalTotal = 0,
    this.globalToday = 0,
    this.personalTotal = 0,
    this.personalToday = 0,
    this.currentStreak = 0,
    this.duroodPoints = 0,
  });

  CounterSnapshot copyWith({
    int? globalTotal,
    int? globalToday,
    int? personalTotal,
    int? personalToday,
    int? currentStreak,
    int? duroodPoints,
  }) {
    return CounterSnapshot(
      globalTotal: globalTotal ?? this.globalTotal,
      globalToday: globalToday ?? this.globalToday,
      personalTotal: personalTotal ?? this.personalTotal,
      personalToday: personalToday ?? this.personalToday,
      currentStreak: currentStreak ?? this.currentStreak,
      duroodPoints: duroodPoints ?? this.duroodPoints,
    );
  }
}

class CounterService extends ChangeNotifier with WidgetsBindingObserver {
  static CounterService _instance = CounterService._internal();
  factory CounterService() {
    if (_instance._isDisposed) {
      _instance = CounterService._internal();
    }
    return _instance;
  }

  bool _isDisposed = false;
  bool get isDisposed => _isDisposed;

  static final _firestore = FirebaseFirestore.instance;
  static final _auth = FirebaseAuth.instance;

  // SharedPreferences Storage Keys
  static const String _keyGlobalTotal = 'cached_global_total';
  static const String _keyGlobalToday = 'cached_global_today';
  static const String _keyGlobalDate = 'cached_global_date';
  static const String _keyPersonalTotal = 'cached_personal_total';
  static const String _keyStreak = 'cached_current_streak';
  static const String _keyPoints = 'cached_durood_points';
  static const String _prefixMyDurood = 'my_durood_';
  static const String _prefixMyTodayLegacy = 'my_durood_today_';
  static const String _keyMyDuroodDate = 'my_durood_date';
  static const String _keyActiveUid = 'cached_active_uid';
  static const String _kProductionZeroResetKey = 'production_zero_reset_v2';

  static SharedPreferences? _prefs;

  /// Returns today's ISO calendar date string: "YYYY-MM-DD"
  static String get _todayDateString => DateTime.now().toIso8601String().split('T')[0];

  /// Isolated SharedPreferences key for the current user's count today:
  /// my_today_${userId}_${todayDateString}
  String get _todayKey {
    final uid = _auth.currentUser?.uid ?? _activeUid ?? 'guest';
    final today = _todayDateString;
    return 'my_today_${uid}_$today';
  }

  /// Computes isolated SharedPreferences key for user's personal count today:
  /// my_today_${userId}_${todayDateString}
  static String _getUserTodayKey(String? uid, String dateStr) {
    final effectiveUid = (uid != null && uid.isNotEmpty) ? uid : 'guest';
    return 'my_today_${effectiveUid}_$dateStr';
  }

  // --- State ---
  CounterSnapshot _snapshot = const CounterSnapshot();
  CounterSnapshot get snapshot => _snapshot;

  final StreamController<CounterSnapshot> _snapshotController =
      StreamController<CounterSnapshot>.broadcast();

  /// Reactive stream emitting latest CounterSnapshot whenever counts update.
  Stream<CounterSnapshot> get snapshotStream => _snapshotController.stream;

  // Exposed live streams for UI StreamBuilders
  /// Stream of global counter document snapshots ('global_counter/main').
  Stream<DocumentSnapshot<Map<String, dynamic>>> get globalCounterStream =>
      _firestore.collection('global_counter').doc('main').snapshots();

  /// Stream of current user's profile document snapshots ('users/{uid}').
  Stream<DocumentSnapshot<Map<String, dynamic>>?> get userCounterStream {
    return _auth.authStateChanges().asyncExpand((user) {
      if (user == null) return Stream.value(null);
      return _firestore.collection('users').doc(user.uid).snapshots();
    });
  }

  /// Stream of current user's daily stats document ('users/{uid}/daily_stats/{todayDateString}').
  Stream<DocumentSnapshot<Map<String, dynamic>>?> get userDailyStatsStream {
    final todayStr = _todayDateString;
    return _auth.authStateChanges().asyncExpand((user) {
      if (user == null) return Stream.value(null);
      return _firestore
          .collection('users')
          .doc(user.uid)
          .collection('daily_stats')
          .doc(todayStr)
          .snapshots();
    });
  }

  // Internal buffers for debounced writes & in-flight network synchronization
  int _pendingBuffer = 0;
  int _inFlightBuffer = 0;
  DateTime? _lastTapTime;
  DateTime? _lastResetTime;
  Timer? _debounceTimer;
  String? _lastKnownGlobalDate;
  String? _boundDailyDate;
  bool _hasDailySnapshotForToday = false;

  static const Duration _debounceDuration = Duration(milliseconds: 650);
  static const Duration _idleThreshold = Duration(milliseconds: 1800);

  static String _pendingDiffKey(String uid) => 'pending_durood_diff_$uid';
  static String _pendingDateKey(String uid) => 'pending_durood_date_$uid';

  static int _parseNonNegativeInt(dynamic raw) {
    if (raw == null) return 0;
    final int parsed = raw is num
        ? raw.toInt()
        : (int.tryParse(raw.toString().replaceAll(',', '').trim()) ??
            double.tryParse(raw.toString().replaceAll(',', '').trim())?.toInt() ??
            0);
    if (parsed < 0 || parsed > 1000000000) return 0;
    return parsed;
  }

  Future<void> _persistPendingBuffer() async {
    try {
      final uid = _activeUid ?? _auth.currentUser?.uid;
      if (uid == null || uid == 'guest') return;
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      final totalPending = _pendingBuffer + _inFlightBuffer;
      if (totalPending > 0) {
        await prefs.setInt(_pendingDiffKey(uid), totalPending);
        await prefs.setString(_pendingDateKey(uid), _todayDateString);
      } else {
        await prefs.remove(_pendingDiffKey(uid));
        await prefs.remove(_pendingDateKey(uid));
      }
    } catch (_) {}
  }

  void _restorePendingBufferIfNeeded(String uid) {
    try {
      final prefs = _prefs;
      if (prefs == null) return;
      final savedDiff = prefs.getInt(_pendingDiffKey(uid)) ?? 0;
      final savedDate = prefs.getString(_pendingDateKey(uid));
      if (savedDiff > 0 && savedDate == _todayDateString && _pendingBuffer == 0 && _inFlightBuffer == 0) {
        _pendingBuffer = savedDiff;
        _debounceTimer?.cancel();
        _debounceTimer = Timer(_debounceDuration, () => _commitPendingBuffer());
      } else if (savedDiff > 0 && savedDate != _todayDateString) {
        prefs.remove(_pendingDiffKey(uid));
        prefs.remove(_pendingDateKey(uid));
      }
    } catch (_) {}
  }

  /// Returns total active uncommitted increment (pending in timer queue + actively in-flight to Firestore)
  int get pendingBuffer => _pendingBuffer + _inFlightBuffer;

  /// True when the user is actively in a tapping burst or has uncommitted writes
  bool get isActivelyTapping {
    if (pendingBuffer > 0) return true;
    if (_lastTapTime == null) return false;
    return DateTime.now().difference(_lastTapTime!) < _idleThreshold;
  }

  /// True when the user is completely idle and remote updates can be safely evaluated
  bool get isIdle => !isActivelyTapping;

  /// Backward-compatible alias for existing callers
  bool get isBurstActive => isActivelyTapping;

  StreamSubscription? _authSub;
  StreamSubscription? _globalSub;
  StreamSubscription? _userSub;
  StreamSubscription? _userDailySub;

  CounterService._internal() {
    WidgetsBinding.instance.addObserver(this);
    _hydrateFromStorage();
    _startStreams();
  }

  /// Explicit storage pre-hydration called in main() before runApp().
  static Future<void> initStorage() async {
    try {
      _prefs = await SharedPreferences.getInstance();

      // CRITICAL PRODUCTION ZERO RESET GUARD:
      // Purge all legacy test client cache across SharedPreferences on first launch.
      if (_prefs?.getBool(_kProductionZeroResetKey) != true) {
        await _clearAllLocalCounterCache(_prefs);
        await _prefs?.setBool(_kProductionZeroResetKey, true);
      }

      _instance._hydrateFromStorage();
    } catch (e) {
      if (kDebugMode) print('CounterService.initStorage error: $e');
    }
  }

  /// Clears all local counter, points, and streak caches across SharedPreferences.
  static Future<void> _clearAllLocalCounterCache(SharedPreferences? prefs) async {
    if (prefs == null) return;
    final keys = prefs.getKeys().toList();
    for (final key in keys) {
      if (key.startsWith('cached_global_') ||
          key.startsWith('cached_personal_') ||
          key.startsWith('cached_current_streak') ||
          key.startsWith('cached_durood_points') ||
          key.startsWith('my_today_') ||
          key.startsWith('my_durood_') ||
          key.startsWith('my_total_') ||
          key.startsWith('durood_points_') ||
          key.startsWith('user_streak_') ||
          key.startsWith('last_streak_date_') ||
          key.startsWith('last_active_date_') ||
          key.startsWith('streak_') ||
          key == 'cached_active_uid' ||
          key == 'my_durood_date') {
        await prefs.remove(key);
      }
    }
    _instance._snapshot = const CounterSnapshot();
    if (!_instance._snapshotController.isClosed) {
      _instance._snapshotController.add(const CounterSnapshot());
    }
  }

  void _hydrateFromStorage() {
    final prefs = _prefs;
    if (prefs == null) return;

    final todayStr = _todayDateString;

    // 1. Global totals from cache with corruption purge
    final cachedGlobalDate = prefs.getString(_keyGlobalDate);
    final isGlobalSameDay = StreakHelper.isSameDay(cachedGlobalDate, todayStr);
    final rawGlobalTotal = prefs.getInt(_keyGlobalTotal) ?? _snapshot.globalTotal;
    final int globalTotal = (rawGlobalTotal > 1000000000 || rawGlobalTotal < 0) ? 0 : rawGlobalTotal;
    if (rawGlobalTotal != globalTotal) {
      prefs.remove(_keyGlobalTotal);
    }

    final rawGlobalToday = prefs.getInt(_keyGlobalToday) ?? _snapshot.globalToday;
    final int globalToday = isGlobalSameDay
        ? ((rawGlobalToday > 1000000000 || rawGlobalToday < 0) ? 0 : rawGlobalToday)
        : 0;
    if (rawGlobalToday != globalToday) {
      prefs.remove(_keyGlobalToday);
    }

    // 2. User-specific "My Today" from isolated key 'my_today_${userId}_${todayDateString}'
    final storedDate = prefs.getString(_keyMyDuroodDate);
    final activeUid = _auth.currentUser?.uid ?? prefs.getString(_keyActiveUid) ?? _activeUid;
    _activeUid = activeUid;

    final int myToday;
    if (storedDate != null && (storedDate != todayStr || storedDate.compareTo(todayStr) < 0)) {
      // Midnight transition (current date > stored key date): reset "My Today" count to 0 and update storedDate
      myToday = 0;
      prefs.setInt(_todayKey, 0);
      if (activeUid != null) {
        prefs.setInt('my_today_${activeUid}_$todayStr', 0);
        prefs.setInt('my_durood_${activeUid}_$todayStr', 0);
      }
      prefs.setInt('$_prefixMyDurood$todayStr', 0);
      prefs.setString(_keyMyDuroodDate, todayStr);
    } else {
      // Same day: read user-isolated key immediately
      final rawMyToday = _readMyTodayFromPrefs(prefs, todayStr);
      myToday = (rawMyToday > 1000000000 || rawMyToday < 0) ? 0 : rawMyToday;
      prefs.setString(_keyMyDuroodDate, todayStr);
    }

    // 3. Personal Total strictly from user-isolated key
    final rawPersonalTotal = (activeUid != null && activeUid != 'guest')
        ? (prefs.getInt('my_total_$activeUid') ?? prefs.getInt('${_keyPersonalTotal}_$activeUid') ?? 0)
        : 0;
    final int personalTotal = (rawPersonalTotal > 1000000000 || rawPersonalTotal < 0) ? 0 : rawPersonalTotal;
    // Purge deprecated shared keys if present to avoid cross-user contamination
    prefs.remove(_keyPersonalTotal);
    prefs.remove(_keyStreak);
    prefs.remove(_keyPoints);
    prefs.remove('cached_durood_points');

    // 4. Streak from user-isolated key
    final rawCachedStreak = (activeUid != null && activeUid != 'guest')
        ? (prefs.getInt('user_streak_$activeUid') ?? prefs.getInt('${_keyStreak}_$activeUid') ?? 0)
        : 0;

    final cachedLastStreakDate = (activeUid != null && activeUid != 'guest')
        ? (prefs.getString('last_streak_date_$activeUid') ?? prefs.getString('last_active_date_$activeUid') ?? storedDate)
        : storedDate;

    final effectiveCachedStreak = StreakHelper.calculateEffectiveStreak(
      storedStreak: rawCachedStreak,
      lastActiveDate: cachedLastStreakDate,
    );
    final streak = effectiveCachedStreak > 0
        ? effectiveCachedStreak
        : (myToday > 0 ? (rawCachedStreak > 0 ? rawCachedStreak : 1) : 0);

    // 5. Durood Points from user-isolated key only (never global/shared fallback)
    final rawPoints = (activeUid != null && activeUid != 'guest')
        ? (prefs.getInt('durood_points_$activeUid') ?? prefs.getInt('${_keyPoints}_$activeUid') ?? 0)
        : 0;
    final int points = (rawPoints > 1000000000 || rawPoints < 0) ? 0 : rawPoints;

    _updateSnapshot(CounterSnapshot(
      globalTotal: globalTotal,
      globalToday: globalToday,
      personalTotal: personalTotal,
      personalToday: myToday,
      currentStreak: streak,
      duroodPoints: points,
    ));
  }

  int _readMyTodayFromPrefs(SharedPreferences prefs, String todayStr) {
    final uid = _activeUid ?? _auth.currentUser?.uid ?? 'guest';
    if (uid == 'guest') return 0;

    // 0. Primary unified key: my_today_${userId}_${todayDateString}
    final unifiedVal = prefs.getInt('my_today_${uid}_$todayStr');
    if (unifiedVal != null && unifiedVal > 0) return unifiedVal;

    // 1. User-isolated key
    final userKey = _todayKey;
    final primaryVal = prefs.getInt(userKey);
    if (primaryVal != null && primaryVal > 0) return primaryVal;

    // 2. Active UID key if set
    final activeVal = prefs.getInt('my_durood_${uid}_$todayStr');
    if (activeVal != null && activeVal > 0) return activeVal;

    return 0;
  }

  Future<void> _saveToStorage() async {
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      final todayStr = _todayDateString;
      final uid = _activeUid ?? _auth.currentUser?.uid;
      final userKey = _todayKey;

    // 0. Check global date roll-over before overwriting stored date
    final prevGlobalDate = prefs.getString(_keyGlobalDate);
    final bool isSameGlobalDay = prevGlobalDate == null || StreakHelper.isSameDay(todayStr, prevGlobalDate);
    await prefs.setInt(_keyGlobalTotal, _snapshot.globalTotal);
    if (isSameGlobalDay) {
      await prefs.setInt(_keyGlobalToday, _snapshot.globalToday);
    } else {
      await prefs.setInt(_keyGlobalToday, 0);
    }
    await prefs.setString(_keyGlobalDate, todayStr);
      await prefs.setInt(userKey, _snapshot.personalToday);
      if (uid != null && uid != 'guest') {
        await prefs.setInt('my_today_${uid}_$todayStr', _snapshot.personalToday);
        await prefs.setInt('my_total_$uid', _snapshot.personalTotal);
        await prefs.setInt('durood_points_$uid', _snapshot.duroodPoints);
        await prefs.setInt('user_streak_$uid', _snapshot.currentStreak);
        await prefs.setString('last_streak_date_$uid', todayStr);

        await prefs.setInt('my_durood_${uid}_$todayStr', _snapshot.personalToday);
        await prefs.setInt('${_keyPersonalTotal}_$uid', _snapshot.personalTotal);
        await prefs.setInt('${_keyStreak}_$uid', _snapshot.currentStreak);
        await prefs.setInt('${_keyPoints}_$uid', _snapshot.duroodPoints);
        await prefs.setString('last_active_date_$uid', todayStr);
      }
      await prefs.setString(_keyMyDuroodDate, todayStr);
      if (_activeUid != null) {
        await prefs.setString(_keyActiveUid, _activeUid!);
      }
      // Ensure shared/global keys are never populated with user metrics
      await prefs.remove(_keyPersonalTotal);
      await prefs.remove(_keyStreak);
      await prefs.remove(_keyPoints);
      await prefs.remove('cached_durood_points');
    } catch (e) {
      if (kDebugMode) print('CounterService._saveToStorage error: $e');
    }
  }

  void _updateSnapshot(CounterSnapshot newSnap) {
    if (_isDisposed) return;
    _snapshot = newSnap;
    if (!_snapshotController.isClosed) {
      _snapshotController.add(_snapshot);
    }
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  String? _activeUid;
  int _resetEpoch = 0;
  Timer? _retryTimer;

  /// Completely resets in-memory and local cached personal counter state on sign out or account deletion.
  void resetLocalState() {
    final oldUid = _activeUid;
    _activeUid = null;
    _boundDailyDate = null;
    _hasDailySnapshotForToday = false;
    _pendingBuffer = 0;
    _inFlightBuffer = 0;
    _lastTapTime = null;
    _lastResetTime = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _userDailySub?.cancel();
    _userDailySub = null;
    _userSub?.cancel();
    _userSub = null;
    _updateSnapshot(CounterSnapshot(
      globalTotal: _snapshot.globalTotal,
      globalToday: _snapshot.globalToday,
      personalTotal: 0,
      personalToday: 0,
      currentStreak: 0,
      duroodPoints: 0,
    ));
    try {
      _prefs?.remove(_keyActiveUid);
      _prefs?.remove(_keyMyDuroodDate);
      _prefs?.remove(_keyPersonalTotal);
      _prefs?.remove(_keyStreak);
      _prefs?.remove(_keyPoints);
      _prefs?.remove('cached_durood_points');
      final todayStr = _todayDateString;
      if (oldUid != null) {
        _prefs?.remove(_pendingDiffKey(oldUid));
        _prefs?.remove(_pendingDateKey(oldUid));
        _prefs?.remove('my_durood_${oldUid}_$todayStr');
        _prefs?.remove('my_today_${oldUid}_$todayStr');
        _prefs?.remove('my_total_$oldUid');
        _prefs?.remove('${_keyPersonalTotal}_$oldUid');
        _prefs?.remove('durood_points_$oldUid');
        _prefs?.remove('${_keyPoints}_$oldUid');
        _prefs?.remove('user_streak_$oldUid');
        _prefs?.remove('${_keyStreak}_$oldUid');
        _prefs?.remove('last_streak_date_$oldUid');
        _prefs?.remove('last_active_date_$oldUid');
      }
      _prefs?.remove('$_prefixMyDurood$todayStr');
      _prefs?.remove('$_prefixMyTodayLegacy$todayStr');
    } catch (_) {}
  }

  // ── Streams ────────────────────────────────────────────────

  void _startStreams() {
    try {
      if (Firebase.apps.isEmpty) return;
    } catch (_) {
      return;
    }

    // 1. Global counter stream ('global_counter/main')
    _globalSub = globalCounterStream.listen((snap) {
      if (snap.exists && snap.data() != null) {
        _processGlobalSnap(snap.data()!);
      }
    }, onError: (e) {
      if (kDebugMode) print('CounterService global stream error: $e');
    });

    // 2. User counter stream reacting to Auth state changes
    _authSub = _auth.authStateChanges().listen((user) async {
      await _userSub?.cancel();
      await _userDailySub?.cancel();
      if (user != null) {
        _activeUid = user.uid;
        _prefs?.setString(_keyActiveUid, user.uid);

        // When the user is loaded/authenticated, re-run _hydrateFromStorage()
        // so the user-specific count, streak, and points are restored instantly
        _hydrateFromStorage();
        _restorePendingBufferIfNeeded(user.uid);

        // Ensure user doc exists in Firestore safely without overwriting existing counts
        await AuthService.ensureUserDocExists(user);

        // 1. Stream strictly to users/{userId}/daily_stats/{todayDateString}
        _listenToUserDailyStats(user.uid);

        // 2. Stream user profile doc for streak, points, total
        _userSub = _firestore.collection('users').doc(user.uid).snapshots().listen((snap) {
          if (snap.exists && snap.data() != null) {
            _processUserSnap(snap.data()!);
          }
        }, onError: (e) {
          if (kDebugMode) print('CounterService user stream error: $e');
        });
      } else {
        _activeUid = null;
        // Do NOT call resetLocalState() here on transient null auth events at startup!
        // Explicit logout in AuthService.signOut() / deleteAccount() calls resetLocalState().
      }
    });
  }

  /// Streams strictly to users/{userId}/daily_stats/{todayDateString} for isolated "My Today"
  void _listenToUserDailyStats(String uid) {
    _userDailySub?.cancel();
    final todayStr = _todayDateString;
    _boundDailyDate = todayStr;
    _hasDailySnapshotForToday = false;
    final userKey = _todayKey;

    _userDailySub = _firestore
        .collection('users')
        .doc(uid)
        .collection('daily_stats')
        .doc(todayStr)
        .snapshots()
        .listen((snap) {
      if (_todayDateString != _boundDailyDate) {
        _checkMidnightReset();
        return;
      }
      if (!snap.exists || snap.data() == null) return;

      final data = snap.data()!;
      _hasDailySnapshotForToday = true;
      final int cloudMyToday = _parseNonNegativeInt(
        data['myToday'] ?? data['todayDuroodCount'] ?? data['todayCount'] ?? data['count'],
      );

      // Ignore lagging cloud snapshots right after an explicit local reset
      if (_lastResetTime != null &&
          DateTime.now().difference(_lastResetTime!).inSeconds < 5 &&
          !isActivelyTapping) {
        return;
      }

      // Skip local unconfirmed writes while a flush is still pending.
      final int effectiveMyToday = (isActivelyTapping || pendingBuffer > 0)
          ? math.max(_snapshot.personalToday, cloudMyToday)
          : cloudMyToday;

      if (effectiveMyToday != _snapshot.personalToday) {
        _updateSnapshot(_snapshot.copyWith(personalToday: effectiveMyToday));
      }
      _prefs?.setInt(userKey, effectiveMyToday);
      if (_activeUid != null && _activeUid != 'guest') {
        _prefs?.setInt('my_today_${_activeUid}_$todayStr', effectiveMyToday);
        _prefs?.setInt('my_durood_${_activeUid}_$todayStr', effectiveMyToday);
      }
      _prefs?.setString(_keyMyDuroodDate, todayStr);
    }, onError: (e) {
      if (kDebugMode) print('CounterService user daily stats stream error: $e');
    });
  }

  void _processGlobalSnap(Map<String, dynamic> data) {
    final todayStr = _todayDateString;
    final docDate = StreakHelper.toCalendarDateString(
      data['date'] ?? data['last_reset_date'] ?? data['lastUpdatedDate'],
    );
    _lastKnownGlobalDate = docDate.isNotEmpty ? docDate : null;
    final isSameDay = docDate == todayStr;

    final int firestoreToday = isSameDay
        ? _parseNonNegativeInt(data['todayTotal'] ?? data['today_count'] ?? data['globalToday'])
        : 0;
    final int firestoreTotal = _parseNonNegativeInt(
      data['globalTotal'] ?? data['total_count'] ?? data['totalCount'],
    );

    // While actively tapping or flushing, protect optimistic taps from stale snapshots.
    // Once idle with zero pending buffer, trust Firestore authoritatively (including 0 resets
    // and downward admin sync corrections).
    final int effectiveGlobalTotal;
    final int effectiveGlobalToday;

    if (isActivelyTapping || pendingBuffer > 0) {
      effectiveGlobalTotal = math.max(_snapshot.globalTotal, firestoreTotal);
      effectiveGlobalToday = isSameDay
          ? math.max(_snapshot.globalToday, firestoreToday)
          : _snapshot.globalToday;
    } else {
      effectiveGlobalTotal = firestoreTotal;
      effectiveGlobalToday = isSameDay ? firestoreToday : 0;
    }

    _updateSnapshot(CounterSnapshot(
      globalTotal: effectiveGlobalTotal,
      globalToday: effectiveGlobalToday,
      personalTotal: _snapshot.personalTotal,
      personalToday: _snapshot.personalToday,
      currentStreak: _snapshot.currentStreak,
      duroodPoints: _snapshot.duroodPoints,
    ));

    _saveToStorage();

    if (!isSameDay && docDate.isNotEmpty && todayStr.compareTo(docDate) > 0) {
      _resetGlobalTodayInFirestore(todayStr);
    }
  }

  void _processUserSnap(Map<String, dynamic> data) {
    final todayStr = _todayDateString;
    if (_boundDailyDate != null && _boundDailyDate != todayStr) {
      _checkMidnightReset();
    }

    final dynamic rawStreakDateVal = data['lastStreakDate'];
    final dynamic rawStreakDate = (rawStreakDateVal is String && rawStreakDateVal.trim().isEmpty)
        ? null
        : rawStreakDateVal;

    final lastActive = rawStreakDate ??
        data['lastActiveDate'] ??
        data['lastDuroodDate'] ??
        data['last_active_durood_date'] ??
        data['last_active_timestamp'] ??
        data['last_active_date'] ??
        data['last_durood_at'];

    // 1. STREAK: Parse from streak, current_streak, or daily_streak
    final int rawStreak = _parseNonNegativeInt(
      data['streak'] ?? data['current_streak'] ?? data['daily_streak'],
    );

    int effectiveStreak = StreakHelper.calculateEffectiveStreak(
      storedStreak: rawStreak,
      lastActiveDate: lastActive,
    );

    if (pendingBuffer > 0 && effectiveStreak == 0) {
      effectiveStreak = 1;
    }

    final bool busy = isActivelyTapping || pendingBuffer > 0;

    // 2. PERSONAL TOTAL (authoritative when idle so corrections/resets propagate cleanly)
    final int firestorePersonalTotal = _parseNonNegativeInt(
      data['myTotal'] ??
          data['personal_total_durood'] ??
          data['total_durood_count'] ??
          data['personal_durood'] ??
          data['total_recitations'] ??
          data['total_count'] ??
          data['totalDurood'],
    );
    final int effectivePersonalTotal = busy
        ? math.max(_snapshot.personalTotal, firestorePersonalTotal)
        : firestorePersonalTotal;

    // 3. PERSONAL TODAY (prefer daily_stats/{today} snapshot when available)
    final bool isSameDay = StreakHelper.isSameDay(lastActive, todayStr);
    final int? rawUserDocToday = isSameDay
        ? _parseNonNegativeInt(
            data['myToday'] ??
                data['todayDuroodCount'] ??
                data['personal_today_durood'] ??
                data['todayCount'],
          )
        : null;

    int effectivePersonalToday = _snapshot.personalToday;
    if (!busy && !_hasDailySnapshotForToday) {
      effectivePersonalToday = rawUserDocToday ?? 0;
    } else if (busy && rawUserDocToday != null) {
      effectivePersonalToday = math.max(_snapshot.personalToday, rawUserDocToday);
    }

    // If midnight passed and the user doc in Firestore has stale yesterday count, purge it
    if (!isSameDay && lastActive != null && !busy) {
      final int staleCount = _parseNonNegativeInt(
        data['myToday'] ?? data['personal_today_durood'],
      );
      if (staleCount > 0) {
        final uid = _activeUid ?? _auth.currentUser?.uid;
        if (uid != null && uid != 'guest') {
          _firestore.collection('users').doc(uid).set({
            'myToday': 0,
            'todayTotal': 0,
            'todayCount': 0,
            'todayDuroodCount': 0,
            'personal_today_durood': 0,
          }, SetOptions(merge: true)).catchError((e) {
            if (kDebugMode) print('CounterService: purge stale user today in Firestore: $e');
          });
        }
      }
    }

    // 4. DUROOD POINTS (authoritative when idle)
    final int firestorePoints = _parseNonNegativeInt(
      data['duroodPoints'] ??
          data['total_durood_points'] ??
          data['durood_points'] ??
          data['points'],
    );
    final int effectivePoints = busy
        ? math.max(_snapshot.duroodPoints, firestorePoints)
        : firestorePoints;

    _updateSnapshot(CounterSnapshot(
      globalTotal: _snapshot.globalTotal,
      globalToday: _snapshot.globalToday,
      personalTotal: effectivePersonalTotal,
      personalToday: effectivePersonalToday,
      currentStreak: effectiveStreak,
      duroodPoints: effectivePoints,
    ));

    final uid = _activeUid ?? _auth.currentUser?.uid;
    if (uid != null && uid != 'guest') {
      _prefs?.setInt('my_total_$uid', effectivePersonalTotal);
      _prefs?.setInt('${_keyPersonalTotal}_$uid', effectivePersonalTotal);
      _prefs?.setInt('my_today_${uid}_$todayStr', effectivePersonalToday);
      _prefs?.setInt('durood_points_$uid', effectivePoints);
      _prefs?.setInt('${_keyPoints}_$uid', effectivePoints);
      _prefs?.setInt('user_streak_$uid', effectiveStreak);
      _prefs?.setInt('${_keyStreak}_$uid', effectiveStreak);
    }

    _saveToStorage();
  }

  Future<void> _resetGlobalTodayInFirestore(String todayStr) async {
    try {
      final globalRef = _firestore.collection('global_counter').doc('main');
      await _firestore.runTransaction((tx) async {
        final snap = await tx.get(globalRef);
        if (!snap.exists || snap.data() == null) return;
        final data = snap.data()!;
        final docDate = StreakHelper.toCalendarDateString(
          data['date'] ?? data['last_reset_date'] ?? data['lastUpdatedDate'],
        );
        // Only roll over if today is strictly later than stored docDate.
        if (docDate.isEmpty || todayStr.compareTo(docDate) <= 0) return;
        final existingTotal = _parseNonNegativeInt(
          data['globalTotal'] ?? data['total_count'] ?? data['totalCount'],
        );
        tx.set(globalRef, {
          'globalTotal': existingTotal,
          'todayTotal': 0,
          'date': todayStr,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
    } catch (e) {
      if (kDebugMode) print('CounterService._resetGlobalTodayInFirestore error: $e');
    }
  }

  /// Unified atomic pipeline for submitting Durood counts (both single-tap and Quick Add).
  ///
  /// Optimistic UI update is immediate for responsive feedback; Firestore write is debounced
  /// (650ms after the last tap) using FieldValue.increment(diff) across all documents.
  Future<void> submitDuroodCount({required int count}) async {
    if (count <= 0) return;

    final todayStr = _todayDateString;
    if (_boundDailyDate != null && _boundDailyDate != todayStr) {
      _checkMidnightReset();
    }

    final bool isGlobalPastDate = _lastKnownGlobalDate != null &&
        _lastKnownGlobalDate!.isNotEmpty &&
        todayStr.compareTo(_lastKnownGlobalDate!) > 0;
    final int baseGlobalToday = isGlobalPastDate ? 0 : _snapshot.globalToday;
    if (isGlobalPastDate) {
      _lastKnownGlobalDate = todayStr;
    }

    _lastTapTime = DateTime.now();
    final int nextToday = _snapshot.personalToday + count;
    final int nextTotal = _snapshot.personalTotal + count;
    final int nextGlobalTotal = _snapshot.globalTotal + count;
    final int nextGlobalToday = baseGlobalToday + count;
    final int nextPoints = _snapshot.duroodPoints + count;
    final int nextStreak = _snapshot.currentStreak <= 0 ? 1 : _snapshot.currentStreak;

    // 1. Immediate optimistic UI state update (zero delay, instant feedback)
    _updateSnapshot(CounterSnapshot(
      globalTotal: nextGlobalTotal,
      globalToday: nextGlobalToday,
      personalTotal: nextTotal,
      personalToday: nextToday,
      currentStreak: nextStreak,
      duroodPoints: nextPoints,
    ));

    // 2. Accumulate into pending buffer & persist so offline crashes never drop counts
    _pendingBuffer += count;
    unawaited(_persistPendingBuffer());

    // 3. Immediately persist to local storage (offline/crash resilient)
    final userKey = _todayKey;
    _prefs?.setInt(userKey, nextToday);
    final uid = _activeUid ?? _auth.currentUser?.uid ?? 'guest';
    _prefs?.setInt('my_today_${uid}_$todayStr', nextToday);
    _prefs?.setInt('my_total_$uid', nextTotal);
    _prefs?.setInt('durood_points_$uid', nextPoints);
    _prefs?.setInt('user_streak_$uid', nextStreak);

    if (uid != 'guest') {
      _prefs?.setInt('my_durood_${uid}_$todayStr', nextToday);
      _prefs?.setInt('${_keyPersonalTotal}_$uid', nextTotal);
      _prefs?.setInt('${_keyStreak}_$uid', nextStreak);
      _prefs?.setInt('${_keyPoints}_$uid', nextPoints);
    }
    _prefs?.setString(_keyMyDuroodDate, todayStr);

    // 4. Debounce Firestore writes: resets timer on every tap, commits 650ms after the last tap
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDuration, () => _commitPendingBuffer());
  }

  /// Commits all accumulated pending counts atomically inside a Firestore transaction.
  Future<void> _commitPendingBuffer() async {
    final int diff = _pendingBuffer;
    if (diff <= 0) return;
    final int epochAtStart = _resetEpoch;

    // Move pending buffer into in-flight before the async network call
    _inFlightBuffer += diff;
    _pendingBuffer = 0;
    _retryTimer?.cancel();
    _retryTimer = null;

    try {
      final committed = await _flushBufferToFirestore(diff);
      if (_resetEpoch == epochAtStart) {
        _inFlightBuffer = math.max(0, _inFlightBuffer - diff);
        unawaited(_persistPendingBuffer());
        if (committed != null && _inFlightBuffer == 0) {
          final remainingPending = _pendingBuffer;
          _updateSnapshot(CounterSnapshot(
            globalTotal: committed.globalTotal + remainingPending,
            globalToday: committed.globalToday + remainingPending,
            personalTotal: committed.personalTotal + remainingPending,
            personalToday: committed.personalToday + remainingPending,
            currentStreak: committed.currentStreak,
            duroodPoints: committed.duroodPoints + remainingPending,
          ));
        }
        _saveToStorage();
      }
    } catch (e) {
      if (kDebugMode) print('CounterService._commitPendingBuffer error: $e');
      if (_resetEpoch == epochAtStart) {
        // Restore diff into pending buffer and schedule retry so taps are not lost
        _pendingBuffer += diff;
        _inFlightBuffer = math.max(0, _inFlightBuffer - diff);
        unawaited(_persistPendingBuffer());
        if (!_isDisposed) {
          _retryTimer?.cancel();
          _retryTimer = Timer(const Duration(seconds: 5), () {
            if (!_isDisposed && _pendingBuffer > 0) {
              _commitPendingBuffer();
            }
          });
        }
      }
    }
  }

  /// Atomically commits [diff] to Firestore inside a single transaction so globalTotal,
  /// globalToday, myTotal, myToday, duroodPoints, and streak stay mathematically exact
  /// across midnight rollovers, concurrent devices, and retries.
  Future<CounterSnapshot?> _flushBufferToFirestore(int diff) async {
    if (diff <= 0) return null;
    final todayStr = _todayDateString;
    final effectiveUid = _auth.currentUser?.uid ?? _activeUid;
    final bool hasAuthenticatedUser = effectiveUid != null && effectiveUid != 'guest';

    // Keep Global Total strictly equal to the sum of all users' Durood.
    if (!hasAuthenticatedUser) {
      return null;
    }

    try {
      final globalRef = _firestore.collection('global_counter').doc('main');
      final userRef = _firestore.collection('users').doc(effectiveUid);
      final dailyStatRef = userRef.collection('daily_stats').doc(todayStr);

      final committed = await _firestore.runTransaction<CounterSnapshot>((tx) async {
        // 1. All reads before writes
        final globalSnap = await tx.get(globalRef);
        final userSnap = await tx.get(userRef);
        final dailySnap = await tx.get(dailyStatRef);

        final globalData = globalSnap.data();
        final userData = userSnap.data();
        final dailyData = dailySnap.data();

        // 2. Global Counter calculation (canonical fields only)
        final int existingGlobalTotal = _parseNonNegativeInt(
          globalData?['globalTotal'] ?? globalData?['total_count'] ?? globalData?['totalCount'],
        );
        final int existingGlobalToday = _parseNonNegativeInt(
          globalData?['todayTotal'] ?? globalData?['today_count'] ?? globalData?['globalToday'],
        );
        final String existingGlobalDate = StreakHelper.toCalendarDateString(
          globalData?['date'] ?? globalData?['last_reset_date'] ?? globalData?['lastUpdatedDate'],
        );

        final int nextGlobalTotal = existingGlobalTotal + diff;
        final int nextGlobalToday;
        final String nextGlobalDate;

        if (existingGlobalDate.isEmpty || todayStr.compareTo(existingGlobalDate) > 0) {
          // New calendar day rollover: start Global Today strictly at diff
          nextGlobalToday = diff;
          nextGlobalDate = todayStr;
        } else if (existingGlobalDate == todayStr) {
          // Same day: exact increment
          nextGlobalToday = existingGlobalToday + diff;
          nextGlobalDate = todayStr;
        } else {
          // Device clock is behind existingGlobalDate: never regress date or wipe tomorrow's todayTotal
          nextGlobalToday = existingGlobalToday;
          nextGlobalDate = existingGlobalDate;
        }

        tx.set(globalRef, {
          'globalTotal': nextGlobalTotal,
          'todayTotal': nextGlobalToday,
          'date': nextGlobalDate,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        // 3. User Total, Daily Stats & Streak calculation
        final int existingMyTotal = _parseNonNegativeInt(
          userData?['myTotal'] ??
              userData?['personal_total_durood'] ??
              userData?['total_durood_count'] ??
              userData?['totalCount'] ??
              userData?['totalDurood'],
        );
        final int existingPoints = _parseNonNegativeInt(
          userData?['duroodPoints'] ??
              userData?['total_durood_points'] ??
              userData?['durood_points'] ??
              userData?['points'],
        );
        final int storedStreak = _parseNonNegativeInt(
          userData?['streak'] ?? userData?['current_streak'] ?? userData?['daily_streak'],
        );
        final int longestStreak = _parseNonNegativeInt(
          userData?['longest_streak'] ?? userData?['best_streak'],
        );
        final dynamic lastActiveRaw = (userData?['lastStreakDate'] is String &&
                (userData!['lastStreakDate'] as String).trim().isNotEmpty)
            ? userData['lastStreakDate']
            : (userData?['lastActiveDate'] ??
                userData?['last_active_durood_date'] ??
                userData?['lastDuroodDate']);

        final bool isUserSameDay = StreakHelper.isSameDay(lastActiveRaw, todayStr);
        final int existingUserToday = isUserSameDay
            ? _parseNonNegativeInt(
                userData?['myToday'] ??
                    userData?['todayDuroodCount'] ??
                    userData?['personal_today_durood'] ??
                    userData?['todayCount'],
              )
            : 0;
        final int existingDailyToday = dailySnap.exists
            ? _parseNonNegativeInt(
                dailyData?['myToday'] ??
                    dailyData?['todayDuroodCount'] ??
                    dailyData?['todayCount'] ??
                    dailyData?['count'],
              )
            : existingUserToday;

        final int nextMyTotal = existingMyTotal + diff;
        final int nextMyToday = existingDailyToday + diff;
        final int nextPoints = existingPoints + diff;

        final streakUpdate = StreakHelper.computeStreakOnDuroodRecitation(
          currentStoredStreak: storedStreak,
          longestStoredStreak: longestStreak,
          lastActiveDate: lastActiveRaw,
          todayDateStr: todayStr,
        );
        final int nextStreak = (streakUpdate['streak'] as num?)?.toInt() ?? 1;
        final int nextLongest = (streakUpdate['longest_streak'] as num?)?.toInt() ??
            math.max(longestStreak, nextStreak);

        tx.set(
          dailyStatRef,
          {
            'myToday': nextMyToday,
            'todayDuroodCount': nextMyToday,
            'todayCount': nextMyToday,
            'count': nextMyToday,
            'date': todayStr,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        tx.set(
          userRef,
          {
            'myTotal': nextMyTotal,
            'totalDurood': nextMyTotal,
            'totalCount': nextMyTotal,
            'personal_total_durood': nextMyTotal,
            'myToday': nextMyToday,
            'todayTotal': nextMyToday,
            'todayCount': nextMyToday,
            'todayDuroodCount': nextMyToday,
            'personal_today_durood': nextMyToday,
            'duroodPoints': nextPoints,
            'totalPoints': nextPoints,
            'points': nextPoints,
            'durood_points': nextPoints,
            'total_durood_points': nextPoints,
            'streak': nextStreak,
            'current_streak': nextStreak,
            'currentStreak': nextStreak,
            'longest_streak': nextLongest,
            'lastStreakDate': todayStr,
            'lastActiveDate': todayStr,
            'lastDuroodDate': todayStr,
            'last_active_durood_date': todayStr,
            'last_active_timestamp': FieldValue.serverTimestamp(),
            'last_durood_at': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        return CounterSnapshot(
          globalTotal: nextGlobalTotal,
          globalToday: nextGlobalToday,
          personalTotal: nextMyTotal,
          personalToday: nextMyToday,
          currentStreak: nextStreak,
          duroodPoints: nextPoints,
        );
      });

      _lastKnownGlobalDate = todayStr;
      _hasDailySnapshotForToday = true;
      return committed;
    } catch (e) {
      if (kDebugMode) print('CounterService._flushBufferToFirestore error: $e');
      rethrow;
    }
  }

  /// Adds bulk Durood amount to counter (Quick Add).
  Future<void> addBulkDurood(int amount) => submitDuroodCount(count: amount);

  /// Single tap increment.
  Future<void> increment(int count) => submitDuroodCount(count: count);

  /// Immediately commits any buffered increments to Firestore.
  Future<void> flushImmediately() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    await _commitPendingBuffer();
  }

  // ── App Lifecycle: Flush on pause, inactive, or detach ───────

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkMidnightReset();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      flushImmediately();
      _saveToStorage();
    }
  }

  void _checkMidnightReset() {
    final todayStr = _todayDateString;
    final storedDate = _prefs?.getString(_keyMyDuroodDate);
    if (storedDate != null && (storedDate != todayStr || storedDate.compareTo(todayStr) < 0)) {
      // Midnight has elapsed while app was in background
      final userKey = _getUserTodayKey(_activeUid ?? _auth.currentUser?.uid, todayStr);
      _prefs?.setString(_keyMyDuroodDate, todayStr);
      _prefs?.setInt(userKey, 0);
      _prefs?.setInt('$_prefixMyDurood$todayStr', 0);
      _prefs?.setInt('$_prefixMyTodayLegacy$todayStr', 0);
      _updateSnapshot(_snapshot.copyWith(
        personalToday: 0,
        globalToday: 0,
      ));
      _saveToStorage();

      // Re-bind daily stats stream for current user on new day
      final uid = _auth.currentUser?.uid;
      if (uid != null) {
        _listenToUserDailyStats(uid);
      }
    }
  }

  // ── Reset ───────────────────────────────────────────────────

  Future<void> resetPersonalToday() async {
    _resetEpoch++;
    _lastResetTime = DateTime.now();
    _lastTapTime = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _pendingBuffer = 0;
    _inFlightBuffer = 0;
    unawaited(_persistPendingBuffer());

    final todayStr = _todayDateString;
    _updateSnapshot(_snapshot.copyWith(personalToday: 0));
    final userKey = _getUserTodayKey(_activeUid ?? _auth.currentUser?.uid, todayStr);
    await _prefs?.setInt(userKey, 0);
    await _prefs?.setInt('$_prefixMyDurood$todayStr', 0);
    await _prefs?.setInt('$_prefixMyTodayLegacy$todayStr', 0);

    final uid = _auth.currentUser?.uid;
    if (uid == null) return;
    try {
      await _firestore.collection('users').doc(uid).set({
        'myToday': 0,
        'todayDuroodCount': 0,
        'personal_today_durood': 0,
        'todayCount': 0,
      }, SetOptions(merge: true));

      await _firestore
          .collection('users')
          .doc(uid)
          .collection('daily_stats')
          .doc(todayStr)
          .set({
        'myToday': 0,
        'count': 0,
        'todayCount': 0,
        'todayDuroodCount': 0,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      if (kDebugMode) print('CounterService.resetPersonalToday error: $e');
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    flushImmediately();
    _saveToStorage();
    _debounceTimer?.cancel();
    _retryTimer?.cancel();
    _authSub?.cancel();
    _globalSub?.cancel();
    _userSub?.cancel();
    _userDailySub?.cancel();
    if (!_snapshotController.isClosed) {
      _snapshotController.close();
    }
    super.dispose();
  }
}
