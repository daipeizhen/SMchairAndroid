import 'dart:async';
import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../services/browser_notification_stub.dart'
    if (dart.library.html) '../services/browser_notification_web.dart';

class ChairSyncController extends ChangeNotifier {
  ChairSyncController() : sessionOpenedAt = null;

  String postureLabel = '';
  String postureCode = '';
  int? _dailyScore;
  int? get postureScore => _dailyScore;
  String get postureScoreText =>
      _dailyScore == null ? '尚無資料' : '$_dailyScore 分';

  // 專題自訂的每日坐姿表現分級，不代表醫療診斷。
  String get dailyRisk => switch (_dailyScore) {
    null => '尚無資料',
    >= 80 => '低風險',
    >= 60 => '中風險',
    _ => '高風險',
  };
  bool isGoodPosture = false;
  String latestAdvice = '等待後端資料同步';
  DateTime? sessionOpenedAt;
  DateTime updatedAt = DateTime.now();
  DateTime? lastBackendSyncAt;
  bool syncFailed = false;
  bool offline = false;
  String? _device;
  Future<void>? _statusRequest;
  Future<void>? _historyRequest;
  DateTime? _lastAutoCheckoutPromptAt;
  int _identity = 0;
  int get identity => _identity;
  bool weeklyError = false;
  List<Map<String, dynamic>> _weekly = [];

  /// 登出時一次清除提醒、計時與座椅資料，並取消所有輪詢。
  void clearUserData() {
    _lastAutoCheckoutPromptAt = null;
    stopSession();
  }

  /// 最多每 15 分鐘允許顯示一次自動離座彈窗。
  bool tryAcquireAutoCheckoutPrompt() {
    final now = DateTime.now();
    final lastPromptAt = _lastAutoCheckoutPromptAt;
    if (lastPromptAt != null &&
        now.isBefore(lastPromptAt.add(const Duration(minutes: 15)))) {
      return false;
    }

    _lastAutoCheckoutPromptAt = now;
    return true;
  }

  bool notificationError = false;
  bool get notificationsLoaded => _notificationHistoryLoaded;
  String get todayReminderText {
    if (!_notificationHistoryLoaded || notificationError) return '尚無資料';
    final today = DateTime.now();
    final reminders = notifications.where((n) => n['kind'] != 'weekly');
    if (reminders.any((n) => n['date'] == null)) return '尚無資料';
    final count = reminders
        .where((n) => DateUtils.isSameDay(n['date'], today))
        .length;
    return '$count 次';
  }

  bool _lastPostureWasSedentary = false;
  ChairBattery? chairBattery;
  bool chairOnline = false;
  final Set<String> _knownNotificationIds = {};
  bool _notificationHistoryLoaded = false;

  Timer? _syncTimer;
  Timer? _todayTimer;
  int _syncGeneration = 0;
  double sittingMinutes = 0;
  List<Map<String, dynamic>> todayPostures = [];

  final List<Map<String, dynamic>> notifications = [];
  final List<Map<String, dynamic>> postureHistory = [];

  void clearNotifications() {
    notifications.clear();
    notifyListeners();
  }

  void clearPostureHistory() {
    postureHistory.clear();
    notifyListeners();
  }

  void startSession() {
    sessionOpenedAt ??= DateTime.now();
    notifyListeners();
  }

  void stopSession() {
    _knownNotificationIds.clear();
    notifications.clear();
    _notificationHistoryLoaded = false;
    notificationError = false;
    resetChairStatus();
  }

  /// 換椅先中止輪詢並清空即時資料，帳號通知由登出流程清除。
  void resetChairStatus() {
    stopAutoSync();
    _identity++;
    _weekly = [];
    weeklyError = false;
    postureHistory.clear();
    _dailyScore = null;
    todayPostures = [];
    sittingMinutes = 0;
    offline = syncFailed = false;
    lastBackendSyncAt = null;
    _device = null;
    _applyPosturePayload(const {'posture': 'empty'});
    sessionOpenedAt = null;
    _lastPostureWasSedentary = false;
    chairBattery = null;
    chairOnline = false;
    notifyListeners();
  }

  @override
  void dispose() {
    stopAutoSync();
    super.dispose();
  }

  /// 定時同步最新姿勢與通知，並以較低頻率更新當日統計。
  void startAutoSync({Duration interval = const Duration(seconds: 5)}) {
    stopAutoSync();
    _syncTimer = Timer.periodic(interval, (_) async {
      if (_statsDay != _day) unawaited(_pullPostureToday());
      await _pullFromServer();
    });
    _todayTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) async => _pullPostureToday(),
    );
    // 首次進入時立即取資料，畫面無須等到第一個同步週期。
    _pullFromServer();
    _pullPostureToday();
  }

  Future<void> refreshFromServer() async {
    await Future.wait([_pullFromServer(), _pullPostureToday()]);
  }

  void stopAutoSync() {
    // 取消計時器後，忽略已送出但尚未回來的同步結果。
    _syncGeneration++;
    _statusRequest = _historyRequest = null;
    _syncTimer?.cancel();
    _syncTimer = null;
    _todayTimer?.cancel();
    _todayTimer = null;
  }

  /// 分鐘被截為零時由占比還原秒數，分數仍只採用原始分鐘。
  static String durationText(Map<String, dynamic> row, double sitting) {
    final minutes = row['minutes'];
    final ratio = row['ratio'];
    if (minutes is! num || !minutes.isFinite || minutes < 0) return '尚無資料';
    final duration = minutes > 0
        ? minutes
        : ratio is num && ratio > 0 && ratio <= 1
        ? ratio * sitting
        : 0;
    if (!duration.isFinite || duration <= 0 || duration > 1440) return '尚無資料';
    final seconds = (duration * 60).round().clamp(1, 86400);
    final time = seconds < 60
        ? '$seconds秒'
        : seconds % 60 == 0
        ? '${seconds ~/ 60}分'
        : '${seconds ~/ 60}分${seconds % 60}秒';
    final count = row['episodes'] ?? row['records'];
    return count is int && count >= 0
        ? '$time・$count${row['episodes'] == null ? '筆' : '次'}'
        : time;
  }

  // 每次僅採用後端當日快照，不依裝置時區或輪詢次數累加。
  static int? _scoreForToday(Object? sitting, Object? rows) {
    if (sitting is! num || !sitting.isFinite || sitting <= 0 || rows is! List) {
      return null;
    }
    double normalMinutes = 0;
    for (final row in rows) {
      if (row is! Map) return null;
      final code = row['posture'];
      if (code is! String || code.trim().isEmpty) return null;
      if (code == 'empty') continue;
      if (ApiService.toPostureCode(code) != code) return null;
      final minutes = row['minutes'];
      if (minutes is! num || !minutes.isFinite || minutes < 0) return null;
      if (code == 'normal') normalMinutes += minutes;
    }
    return (normalMinutes / sitting * 100).clamp(0, 100).round();
  }

  // 跨越台灣午夜時立即失效，避免前一天送出的回應回填。
  DateTime Function() clock = DateTime.now;
  int get _day =>
      clock().toUtc().add(const Duration(hours: 8)).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
  int? _statsDay;
  int _todayRequest = 0;
  Future<void> _pullPostureToday() async {
    final day = _day;
    if (_statsDay != day) {
      _statsDay = day;
      _dailyScore = null;
      todayPostures = [];
      sittingMinutes = 0;
    }
    final request = ++_todayRequest;
    final generation = _syncGeneration;
    final data = await ApiService.getPostureToday();
    if (generation != _syncGeneration || request != _todayRequest) return;
    if (day != _day) return _pullPostureToday();
    final sitting = data?['sitting_minutes'];
    final postures = data?['postures'];
    _dailyScore = _scoreForToday(sitting, postures);

    sittingMinutes = sitting is num && sitting.isFinite && sitting > 0
        ? sitting.toDouble()
        : 0;
    todayPostures = [];
    if (postures is List && sittingMinutes > 0) {
      for (final row in postures.whereType<Map<String, dynamic>>()) {
        final code = row['posture'];
        if (code is! String ||
            code == 'empty' ||
            ApiService.toPostureCode(code) != code) {
          continue;
        }
        final minutes = row['minutes'] ?? 0;
        final ratio =
            row['ratio'] ?? (minutes is num ? minutes / sittingMinutes : null);
        if (minutes is! num ||
            !minutes.isFinite ||
            minutes < 0 ||
            ratio is! num ||
            !ratio.isFinite ||
            ratio <= 0 ||
            ratio > 1) {
          continue;
        }
        todayPostures.add({
          ...row,
          'ratio': ratio.toDouble(),
          'minutes': minutes,
        });
      }
    }
    notifyListeners();
  }

  int _weeklyRequest = 0;
  Future<List<Map<String, dynamic>>> getRecentWeeklyReports() async {
    final identity = _identity;
    final request = ++_weeklyRequest;
    const count = 3;
    final response = await ApiService.getNotificationHistory(
      limit: count,
      kind: 'weekly',
    );
    // 部分後端會忽略 kind。先去重再判斷筆數，避免重複週報擠掉其他週次。
    final unique = <String, Map<String, dynamic>>{};
    void collect(List<Map<String, dynamic>>? items) {
      if (items == null) return;
      for (final item in items) {
        if (item['kind'] != 'weekly') continue;
        final key =
            item['week_start']?.toString() ??
            item['id']?.toString() ??
            [
              item['timestamp'] ?? item['updated_at'] ?? item['time'],
              item['message'] ?? item['content'],
            ].join('|');
        unique.putIfAbsent(key, () => item);
      }
    }

    collect(response);
    if (unique.length < count) {
      final extra = await ApiService.getNotificationHistory(limit: 200);
      if (identity != _identity || request != _weeklyRequest) return [];
      weeklyError = extra == null && (response == null || _weekly.isNotEmpty);
      if (weeklyError) return _weekly;
      collect(extra);
    }
    if (identity != _identity || request != _weeklyRequest) return [];
    weeklyError = false;
    final reports = unique.values.toList();
    final dates = {
      for (final report in reports)
        report: DateTime.tryParse(
          (report['timestamp'] ?? report['updated_at'] ?? report['time'] ?? '')
              .toString(),
        ),
    };
    if (dates.values.every((date) => date != null)) {
      reports.sort((a, b) => dates[b]!.compareTo(dates[a]!));
    }
    return _weekly = reports.take(count).map(_notificationEntry).toList();
  }

  Future<void> _pullFromServer() async {
    final generation = _syncGeneration;
    await Future.wait([
      _statusRequest ??= _pullStatus(generation).whenComplete(() {
        if (generation == _syncGeneration) _statusRequest = null;
      }),
      _historyRequest ??= _pullHistory(generation).whenComplete(() {
        if (generation == _syncGeneration) _historyRequest = null;
      }),
    ]);
  }

  Future<void> _pullStatus(int generation) async {
    try {
      final device = await ApiService.getSavedChairId();
      final status = await ApiService.getChairStatus(deviceId: device);
      if (device != await ApiService.getSavedChairId() ||
          generation != _syncGeneration) {
        return;
      }
      if (_device != device) {
        _device = device;
        lastBackendSyncAt = null;
        sessionOpenedAt = null;
      }
      offline = status?['online'] == false;
      chairOnline = status?['online'] == true;
      syncFailed = !chairOnline && !offline;
      chairBattery = null;
      if (status != null) {
        final source = {...status, ..._postureSource(status)};
        for (final field in ['last_seen', 'timestamp', 'updated_at']) {
          final time = DateTime.tryParse(source[field]?.toString() ?? '');
          if (time != null) {
            lastBackendSyncAt = time.toLocal();
            break;
          }
        }
        if (chairOnline) {
          chairBattery = ChairBattery.fromJson(status['battery']);
          _applyPosturePayload(
            _occupancyFrom(status) == false
                ? const {'posture': 'empty'}
                : source,
          );
        }
      }
    } catch (error) {
      if (generation != _syncGeneration) return;
      chairOnline = offline = false;
      syncFailed = true;
      debugPrint('Chair status: $error');
    }
    if (!chairOnline) {
      _applyPosturePayload(const {'posture': 'empty'});
      chairBattery = null;
    }
    notifyListeners();
  }

  Future<void> _pullHistory(int generation) async {
    try {
      final (history, notificationHistory) = await (
        ApiService.getPostureHistory(limit: 100),
        ApiService.getNotificationHistory(limit: 50),
      ).wait;
      if (generation != _syncGeneration) return;
      if (history.isNotEmpty) postureHistory.clear();
      for (final item in history) {
        final label =
            item['posture']?.toString() ?? item['label']?.toString() ?? '未知';
        final score = item['score'];
        final isGood = label == 'normal' || label == '姿勢正常';
        final parsedTime = DateTime.tryParse(
          (item['timestamp'] ?? item['updated_at'] ?? '').toString(),
        )?.toLocal();
        postureHistory.add({
          'code': label,
          'label':
              item['posture_display']?.toString() ??
              ApiService.toDisplayName(label),
          'score': score,
          'isGood': isGood,
          'time': parsedTime,
        });
      }

      notificationError = notificationHistory == null;
      if (notificationHistory == null) {
        notifyListeners();
        return;
      }
      final seen = <String>{};

      // 同一批紀錄先去重，再比對先前收到的通知，以免輪詢時重複提醒。
      notifications.clear();
      for (final n in notificationHistory) {
        final notificationId = n['id']?.toString();
        final key =
            notificationId ??
            [
              n['kind'],
              n['timestamp'] ?? n['updated_at'] ?? n['time'],
              n['device_id'],
              n['posture'],
              n['message'] ?? n['content'],
              n['reason'],
            ].join('|');
        if (!seen.add(key)) continue;
        final isNewAutoCheckout =
            _notificationHistoryLoaded &&
            n['kind']?.toString() == 'auto_checkout' &&
            notificationId != null &&
            !_knownNotificationIds.contains(notificationId);
        notifications.add(_notificationEntry(n));
        _knownNotificationIds.add(key);
        if (isNewAutoCheckout) {
          unawaited(
            showBrowserNotification(
              '智慧座椅自動離座',
              n['message']?.toString() ?? '請回到 App 重新入座。',
            ),
          );
        }
      }
      if (notifications.every((n) => n['date'] is DateTime)) {
        notifications.sort(
          (a, b) => (b['date'] as DateTime).compareTo(a['date']),
        );
      }
      _notificationHistoryLoaded = true;

      notifyListeners();
    } catch (error) {
      // 舊工作階段可能已經登出或切換座椅。
      if (generation != _syncGeneration) return;
      notificationError = true;
      debugPrint('同步歷史紀錄失敗：$error');
      notifyListeners();
    }
  }

  Map<String, dynamic> _notificationEntry(Map<String, dynamic> item) {
    final displayPosture = _notificationPostureLabel(item);
    final kind = item['kind']?.toString() ?? 'posture';
    final isWeekly = kind == 'weekly';
    final time = _notificationTime(item);
    return {
      'id': item['id']?.toString(),
      'title': isWeekly
          ? '週報'
          : kind == 'auto_checkout'
          ? '自動離座'
          : displayPosture,
      'chair': item['chair_name'] ?? item['device_name'] ?? item['device_id'],
      'date': DateTime.tryParse(
        (item['timestamp'] ?? item['updated_at'] ?? item['time'] ?? '')
            .toString(),
      )?.toLocal(),
      'time': time.isNotEmpty ? time : '時間未知',
      'message': _notificationMessage(item, displayPosture),
      'kind': kind,
      'icon': Icons.notifications_active_rounded,
      'color': isWeekly
          ? const Color(0xFF2563EB)
          : ApiService.postureColor(displayPosture),
    };
  }

  /// 將後端不同格式的姿勢欄位轉為控制器狀態並更新計時資訊。
  void _applyPosturePayload(Map<String, dynamic> payload) {
    final source = {...payload, ..._postureSource(payload)};
    final backendDisplay = source['posture_display']?.toString().trim();
    final occupied = _occupancyFrom(payload) ?? _occupancyFrom(source);
    final occupiedBySomeoneElse = occupied != false && source['mine'] == false;
    final code = occupiedBySomeoneElse
        ? ''
        : _postureCodeFrom(source, occupied);
    final displayName = occupiedBySomeoneElse
        ? '使用中'
        : code == 'empty'
        ? ApiService.toDisplayName(code)
        : code.isEmpty
        ? '等待坐姿資料'
        : backendDisplay?.isNotEmpty == true
        ? backendDisplay!
        : ApiService.toDisplayName(code);

    final isSedentary =
        code == 'sedentary' ||
        displayName.contains('久坐') ||
        displayName.contains('sedentary');
    final shouldResetTimer =
        _lastPostureWasSedentary && !isSedentary && code.isNotEmpty;

    postureCode = code;
    postureLabel = displayName;

    isGoodPosture = code == 'normal' || displayName == '姿勢正常';
    latestAdvice = code.isEmpty || code == 'empty'
        ? ''
        : _cleanAdviceText(
            source['physio_advice']?.toString() ??
                source['advice']?.toString() ??
                (isGoodPosture ? '目前姿勢良好，請繼續維持。' : '請依照後端建議調整姿勢。'),
          );

    if (code == 'empty') {
      sessionOpenedAt = null;
      _lastPostureWasSedentary = false;
    } else if (code.isNotEmpty) {
      if (sessionOpenedAt == null || shouldResetTimer) {
        sessionOpenedAt = DateTime.now();
      }
    }

    _lastPostureWasSedentary = isSedentary;
  }

  /// 移除 Markdown 粗體標記，讓後端建議以純文字顯示。
  String _cleanAdviceText(String text) {
    return text.replaceAll('**', '').trim();
  }

  /// 後端將姿勢資料包在已知欄位中時，取出內層資料。
  Map<String, dynamic> _postureSource(Map<String, dynamic> payload) {
    for (final key in ['latest', 'current', 'posture_data', 'data']) {
      final value = payload[key];
      if (value is Map) {
        return value.cast<String, dynamic>();
      }
    }
    return payload;
  }

  Object? _occupancyFrom(Map<String, dynamic> payload) =>
      payload['occupied'] ?? payload['is_occupied'] ?? payload['active'];

  /// 讀取後端支援的姿勢欄位別名與座椅使用狀態。
  String _postureCodeFrom(Map<String, dynamic> payload, Object? occupied) {
    if (occupied == false) return 'empty';
    if (payload.containsKey('posture') && payload['posture'] == null) {
      return '';
    }

    for (final key in [
      'posture',
      'posture_display',
      'posture_code',
      'current_posture',
      'status',
      'state',
      'label',
    ]) {
      final value = payload[key]?.toString().trim().toLowerCase();
      if (value == null || value.isEmpty) continue;
      final code = ApiService.toPostureCode(value);
      if (code != null) return code;
      if (value == 'unoccupied' || value == 'none' || value == 'no_data') {
        return '';
      }
    }

    return '';
  }

  /// 從結構化或舊版通知資料中擷取可讀的姿勢名稱。
  String _notificationPostureLabel(Map<String, dynamic> item) {
    for (final key in ['posture', 'posture_code', 'posture_display', 'label']) {
      final raw = item[key]?.toString().trim();
      if (raw != null && raw.isNotEmpty) {
        final displayName = ApiService.toDisplayName(raw);
        if (displayName != 'notification' && displayName != 'alert') {
          return displayName;
        }
      }
    }

    final message =
        item['message']?.toString().trim() ??
        item['content']?.toString().trim() ??
        item['description']?.toString().trim() ??
        '';
    final parsed = RegExp(
      r'坐姿(?:提醒|通知)\s*[:：]\s*([^，。,.]+)',
    ).firstMatch(message);
    if (parsed != null) {
      return parsed.group(1)?.trim() ?? '姿勢提醒';
    }

    final quoted = RegExp(r'目前姿勢為[「"]([^」"]+)[」"]').firstMatch(message);
    if (quoted != null) {
      return quoted.group(1)?.trim() ?? '姿勢提醒';
    }

    return '姿勢提醒';
  }

  String _notificationMessage(Map<String, dynamic> item, String postureLabel) {
    final reason = item['reason']?.toString().trim();
    final message =
        item['message']?.toString().trim() ??
        item['content']?.toString().trim() ??
        item['description']?.toString().trim();
    if (message != null && message.isNotEmpty) {
      return message;
    }
    return reason ?? postureLabel;
  }

  String _notificationTime(Map<String, dynamic> item) {
    final raw =
        item['timestamp']?.toString() ??
        item['updated_at']?.toString() ??
        item['time']?.toString() ??
        '';
    if (raw.isEmpty) return '';

    final parsed = DateTime.tryParse(raw)?.toLocal();
    if (parsed == null) return raw;

    final now = DateTime.now();
    if (parsed.year == now.year &&
        parsed.month == now.month &&
        parsed.day == now.day) {
      return '${parsed.hour.toString().padLeft(2, '0')}:${parsed.minute.toString().padLeft(2, '0')}';
    }

    return '${parsed.month.toString().padLeft(2, '0')}-${parsed.day.toString().padLeft(2, '0')} ${parsed.hour.toString().padLeft(2, '0')}:${parsed.minute.toString().padLeft(2, '0')}';
  }
}
