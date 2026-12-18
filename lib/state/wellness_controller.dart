import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/wellness_models.dart';
import '../services/api_service.dart';

/// 管理每日介入任務、完成紀錄與健康花園進度。
class WellnessController extends ChangeNotifier {
  static const _baseTasks = <WellnessTask>[
    WellnessTask(
      id: 'neck-reset',
      title: '頸部回正呼吸',
      description: '下巴微收，肩膀放鬆，配合 3 次慢呼吸。',
      postureCode: 'forward',
      durationSeconds: 45,
      points: 10,
    ),
    WellnessTask(
      id: 'side-open',
      title: '側身開展',
      description: '身體向相反側延展，讓腰側慢慢恢復活動度。',
      postureCode: 'left',
      durationSeconds: 40,
      points: 10,
    ),
    WellnessTask(
      id: 'side-balance',
      title: '左右平衡伸展',
      description: '雙腳踩穩，軀幹回到中央，左右各停留一次。',
      postureCode: 'right',
      durationSeconds: 40,
      points: 10,
    ),
    WellnessTask(
      id: 'chest-open',
      title: '胸口開展',
      description: '雙手向後延伸，打開胸腔並維持自然呼吸。',
      postureCode: 'recline',
      durationSeconds: 45,
      points: 10,
    ),
    WellnessTask(
      id: 'stand-reset',
      title: '起身重置',
      description: '離開座位走動一下，讓久坐狀態重新開始。',
      postureCode: 'sedentary',
      durationSeconds: 60,
      points: 10,
    ),
    WellnessTask(
      id: 'posture-check',
      title: '姿勢覺察練習',
      description: '確認腳掌、骨盆、肩膀與頭部位於同一條穩定軸線。',
      postureCode: 'normal',
      durationSeconds: 30,
      points: 10,
    ),
  ];

  String _scope = 'guest';
  int _scopeVersion = 0;
  int? totalCompletions;
  int? activeDays;
  Object? completedToday;
  String? _completionDay;
  int points = 0;
  int streak = 0;
  String? activeTaskId;
  String? latestFeedback;
  final List<WellnessRecord> records = [];
  List<WellnessTask> _dailyTasks = const [];
  final Set<String> _aiAdviceTaskKeys = {};

  /// 保留後端指定的每日任務，只有備用任務才排除重複的 AI 建議。
  List<WellnessTask> get tasks {
    if (_dailyTasks.isNotEmpty) return List.unmodifiable(_dailyTasks);
    return List.unmodifiable(
      _baseTasks.where((task) => !_conflictsWithAiAdvice(task)).take(3),
    );
  }

  int? level;
  int? pointsInLevel;
  int? levelSize;
  int _gardenRevision = 0;
  bool _submitting = false;

  double get growthProgress {
    final size = levelSize;
    if (size == null || size <= 0) return 0;
    return ((pointsInLevel ?? 0) / size).clamp(0.0, 1.0);
  }

  /// 依姿勢代碼選取任務；找不到對應項目時使用姿勢覺察任務。
  WellnessTask taskForPosture(String postureCode) {
    if (_dailyTasks.isNotEmpty && postureCode == 'ai') {
      return _dailyTasks.first;
    }
    return _baseTasks.firstWhere(
      (task) => task.postureCode == postureCode,
      orElse: () => _baseTasks.last,
    );
  }

  /// 將已儲存的任務 ID 轉換為歷史紀錄使用的顯示名稱。
  String taskTitleForRecord(String taskId) {
    for (final task in [..._dailyTasks, ..._baseTasks]) {
      if (task.id == taskId) return task.title;
    }
    return '伸展任務';
  }

  /// 排除與目前 AI 推薦伸展重複的每日任務。
  void setAiAdviceTasks(List<Map<String, dynamic>> exercises) {
    _aiAdviceTaskKeys
      ..clear()
      ..addAll(
        exercises
            .expand(
              (exercise) => [
                exercise['id']?.toString(),
                exercise['group']?.toString(),
                exercise['name']?.toString(),
                exercise['title']?.toString(),
              ],
            )
            .whereType<String>()
            .map(_taskKey)
            .where((key) => key.isNotEmpty),
      );
    notifyListeners();
  }

  /// 使用正規化後的 AI 伸展 ID 與名稱比對任務。
  bool _conflictsWithAiAdvice(WellnessTask task) {
    if (_aiAdviceTaskKeys.isEmpty) return false;
    final titleKey = _taskKey(task.title);
    final idKey = _taskKey(task.id);
    return _aiAdviceTaskKeys.contains(titleKey) ||
        _aiAdviceTaskKeys.contains(idKey);
  }

  /// 移除標點並統一英文大小寫，避免影響文字比對。
  String _taskKey(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');

  /// 檢查今天是否已有相同任務的完成紀錄。
  bool isCompletedToday(String taskId) {
    final today = _todayKey;
    final completed = completedToday;
    if (_completionDay == today &&
        completed is List &&
        completed.any((id) => id.toString() == taskId)) {
      return true;
    }
    return records.any(
      (record) => record.taskId == taskId && record.dateKey == today,
    );
  }

  /// 切換帳號範圍並重設狀態，再載入本機與後端資料。
  Future<void> initialize(String? userScope) async {
    final nextScope = userScope?.trim().toLowerCase();
    final scope = nextScope == null || nextScope.isEmpty ? 'guest' : nextScope;
    final version = ++_scopeVersion;
    _gardenRequest = null;
    if (_scope != scope) {
      // 切換使用者時先清掉舊資料，並忽略上一個帳號的非同步結果。
      _scope = scope;
      totalCompletions = activeDays = null;
      completedToday = _completionDay = null;
      points = 0;
      streak = 0;
      level = pointsInLevel = levelSize = null;
      activeTaskId = null;
      latestFeedback = null;
      records.clear();
      _dailyTasks = const [];
      _aiAdviceTaskKeys.clear();
    }

    final prefs = await SharedPreferences.getInstance();
    if (version != _scopeVersion) return;
    // 登入後先讀取本機快取，避免畫面短暫顯示為零進度。
    points = prefs.getInt(_key('points')) ?? points;
    streak = prefs.getInt(_key('streak')) ?? streak;
    level = prefs.getInt(_key('level'));
    pointsInLevel = prefs.getInt(_key('points_in_level'));
    levelSize = prefs.getInt(_key('level_size'));
    final savedTaskId = prefs.getString(_key('activeTaskId'));
    activeTaskId = savedTaskId == null || savedTaskId.isEmpty
        ? null
        : savedTaskId;
    latestFeedback = prefs.getString(_key('latestFeedback'));
    records
      ..clear()
      ..addAll(_decodeRecords(prefs.getString(_key('records'))));
    await _loadDailyTasks();
    if (version != _scopeVersion) return;
    await _loadWellnessHistory();
    if (version != _scopeVersion) return;
    await refreshGarden();
  }

  @override
  void dispose() {
    _scopeVersion++;
    super.dispose();
  }

  // 完成任務的回應可能只包含部分欄位；先套用已回傳的值，再查詢完整花園。
  void _applyGarden(Map<String, dynamic> garden) {
    int? count(String key) {
      final value = garden[key];
      return value is num &&
              value.isFinite &&
              value >= 0 &&
              value == value.truncate()
          ? value.toInt()
          : null;
    }

    points = count('points') ?? points;
    streak = count('streak') ?? streak;
    final nextLevel = count('level');
    if (nextLevel != null && nextLevel > 0) level = nextLevel;
    pointsInLevel = count('points_in_level') ?? pointsInLevel;
    final size = count('level_size');
    if (size != null && size > 0) levelSize = size;
    totalCompletions = count('total_completions') ?? totalCompletions;
    activeDays = count('active_days') ?? activeDays;
    if (garden['completed_today'] != null) {
      completedToday = garden['completed_today'];
      _completionDay = _todayKey;
    }
  }

  Future<void> refreshDailyTasks() async {
    final version = _scopeVersion;
    await _loadDailyTasks(force: true);
    if (version == _scopeVersion) notifyListeners();
  }

  Future<void> refreshHistory() async {
    final version = _scopeVersion;
    final prefs = await SharedPreferences.getInstance();
    if (version != _scopeVersion) return;
    records
      ..clear()
      ..addAll(_decodeRecords(prefs.getString(_key('records'))));
    await _loadWellnessHistory();
    if (version != _scopeVersion) return;
    await refreshGarden();
  }

  /// 相同帳號的並行查詢共用請求，完成任務後舊快照不得覆蓋新積分。
  Future<void>? _gardenRequest;
  Future<void> refreshGarden() {
    final version = _scopeVersion;
    final revision = _gardenRevision;
    return _gardenRequest ??= _syncGarden(version, revision).whenComplete(() {
      if (version == _scopeVersion && revision == _gardenRevision) {
        _gardenRequest = null;
      }
    });
  }

  Future<void> _syncGarden(int version, int revision) async {
    final garden = await ApiService.getWellnessGarden();
    if (version != _scopeVersion || revision != _gardenRevision) return;
    if (garden != null) _applyGarden(garden);
    await _persist();
    if (version == _scopeVersion) notifyListeners();
  }

  Future<void> _loadDailyTasks({bool force = false}) async {
    final version = _scopeVersion;
    final prefs = await SharedPreferences.getInstance();
    if (version != _scopeVersion) return;
    final today = _todayKey;
    if (!force && prefs.getString(_key('dailyTasksDateV2')) == today) {
      final cached = prefs.getString(_key('dailyTasks'));
      if (cached != null && cached.isNotEmpty) {
        try {
          final decoded = jsonDecode(cached);
          if (decoded is List) {
            _dailyTasks = decoded
                .whereType<Map>()
                .map((item) => _taskFromExercise(item.cast<String, dynamic>()))
                .take(3)
                .toList();
            if (_dailyTasks.isNotEmpty) return;
          }
        } on FormatException {
          // 快取格式不正確時，重新向後端取得任務。
        }
      }
    }

    final exercises = await ApiService.getStretchPlan();
    if (version != _scopeVersion) return;
    if (exercises.isEmpty) {
      if (!force) _dailyTasks = const [];
      return;
    }

    _dailyTasks = exercises.take(3).map(_taskFromExercise).toList();
    await Future.wait([
      prefs.setString(
        _key('dailyTasks'),
        jsonEncode(exercises.take(3).toList()),
      ),
      prefs.setString(_key('dailyTasksDateV2'), today),
    ]);
  }

  /// 將後端伸展項目的資料格式轉換為應用程式的任務模型。
  WellnessTask _taskFromExercise(Map<String, dynamic> exercise) {
    final name =
        exercise['name']?.toString().trim() ??
        exercise['title']?.toString().trim();
    final title = name == null || name.isEmpty ? 'AI 伸展任務' : name;
    final description =
        exercise['description']?.toString().trim() ??
        exercise['reps']?.toString().trim() ??
        '依照 AI 建議完成伸展動作。';
    final rawDuration =
        exercise['duration_sec'] ?? exercise['duration_seconds'];
    final duration = rawDuration is num
        ? rawDuration.toInt()
        : int.tryParse(rawDuration?.toString() ?? '') ?? 45;
    final id = exercise['id']?.toString().trim();
    return WellnessTask(
      id: id == null || id.isEmpty ? 'ai-${title.hashCode}' : id,
      title: title,
      description: description,
      postureCode: 'ai',
      durationSeconds: duration.clamp(15, 300).toInt(),
      points: 10,
      exerciseId: int.tryParse(id ?? ''),
      group: exercise['group']?.toString(),
      videoUrl: _videoUrl(exercise),
    );
  }

  Uri? _videoUrl(Map<String, dynamic> exercise) {
    for (final key in ['video_url', 'youtube_url']) {
      final raw = exercise[key];
      if (raw is! String) continue;
      final uri = Uri.tryParse(raw.trim());
      if (uri == null || !['https', 'http'].contains(uri.scheme)) continue;
      if (uri.host == 'youtu.be' ||
          uri.host == 'youtube.com' ||
          uri.host.endsWith('.youtube.com')) {
        return uri;
      }
    }
    return null;
  }

  /// 匯入後端完成紀錄，並略過本機已有的重複項目。
  Future<void> _loadWellnessHistory() async {
    final version = _scopeVersion;
    if (!await ApiService.isLoggedIn()) return;
    if (version != _scopeVersion) return;
    final history = await ApiService.getWellnessHistory();
    if (version != _scopeVersion) return;
    for (final item in history) {
      final exerciseId = item['exercise_id']?.toString();
      final date = item['date']?.toString();
      if (exerciseId == null || date == null) continue;
      if (records.any(
        (record) => record.taskId == exerciseId && record.dateKey == date,
      )) {
        continue;
      }
      records.add(
        WellnessRecord(
          taskId: exerciseId,
          dateKey: date,
          completedAt:
              DateTime.tryParse(item['completed_at']?.toString() ?? '') ??
              DateTime.now(),
          feedback: item['feedback']?.toString() ?? '',
          points: item['points'] is int && item['points'] >= 0
              ? item['points']
              : 0,
        ),
      );
    }
  }

  Future<void> acceptTask(WellnessTask task) async {
    final version = _scopeVersion;
    activeTaskId = task.id;
    await _persist();
    if (version == _scopeVersion) notifyListeners();
  }

  /// 同一時間僅允許一次提交，成功後由後端花園快照決定獎勵。
  Future<bool> completeTask(WellnessTask task, {String feedback = '完成'}) async {
    if (_submitting) return false;
    _submitting = true;
    try {
      return await _submitTask(task, feedback);
    } finally {
      _submitting = false;
    }
  }

  Future<bool> _submitTask(WellnessTask task, String feedback) async {
    final exerciseId = task.exerciseId;
    if (exerciseId == null || isCompletedToday(task.id)) return false;
    final version = _scopeVersion;
    final previousPoints = points;
    final garden = await ApiService.completeWellnessTask(
      exerciseId: exerciseId,
      source: 'daily',
      feedback: feedback,
    );
    if (version != _scopeVersion ||
        garden == null ||
        isCompletedToday(task.id)) {
      return false;
    }

    final today = _todayKey;
    _gardenRevision++;
    _gardenRequest = null;
    _applyGarden(garden);
    if (!garden.keys.toSet().containsAll({
      'points',
      'level',
      'level_size',
      'points_in_level',
      'streak',
    })) {
      final current = await ApiService.getWellnessGarden();
      if (version != _scopeVersion) return false;
      if (current != null) _applyGarden({...current, ...garden});
    }
    // 表 3.17：只標示後端確認的單項增量，不將跨裝置補同步的總差額當成單項獎勵。
    final delta = points - previousPoints;
    final earnedPoints = delta == 10 || delta == 15 ? delta : 0;
    records.removeWhere((r) => r.taskId == task.id && r.dateKey == today);
    records.insert(
      0,
      WellnessRecord(
        taskId: task.id,
        dateKey: today,
        completedAt: DateTime.now(),
        feedback: feedback,
        points: earnedPoints,
      ),
    );
    activeTaskId = null;
    latestFeedback = feedback;
    await _persist();
    if (version != _scopeVersion) return false;
    notifyListeners();
    return true;
  }

  /// 建立目前帳號專屬的偏好設定鍵值。
  String _key(String field) => 'wellness_${_scope}_$field';

  /// 解碼已儲存的紀錄；JSON 無效時回傳空清單，讓初始化繼續。
  List<WellnessRecord> _decodeRecords(String? encoded) {
    if (encoded == null || encoded.isEmpty) return [];
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((item) => WellnessRecord.fromJson(item.cast<String, dynamic>()))
          .toList();
    } on FormatException {
      return [];
    }
  }

  /// 產生台灣日期鍵值，用於彙整每日任務完成紀錄。
  String get _todayKey {
    final date = DateTime.now().toUtc().add(const Duration(hours: 8));
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  Future<void> _persist() async {
    final version = _scopeVersion;
    final prefs = await SharedPreferences.getInstance();
    if (version != _scopeVersion) return;
    // 在同一個同步區段取出帳號鍵值與要寫入的資料。
    await Future.wait([
      prefs.setString(_key('activeTaskId'), activeTaskId ?? ''),
      prefs.setString(_key('latestFeedback'), latestFeedback ?? ''),
      prefs.setInt(_key('points'), points),
      prefs.setInt(_key('streak'), streak),
      if (level != null) prefs.setInt(_key('level'), level!),
      if (pointsInLevel != null)
        prefs.setInt(_key('points_in_level'), pointsInLevel!),
      if (levelSize != null) prefs.setInt(_key('level_size'), levelSize!),
      prefs.setString(
        _key('records'),
        jsonEncode(records.map((record) => record.toJson()).toList()),
      ),
    ]);
  }
}
