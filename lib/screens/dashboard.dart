import 'dart:async';

import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../state/chair_sync_controller.dart';
import '../services/api_service.dart';
import '../state/wellness_controller.dart';

/// 顯示座椅即時狀態、姿勢數據與應用程式功能捷徑。
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.controller,
    required this.isLoggedIn,
    required this.wellnessController,
    required this.onOpenAi,
    required this.onOpenGarden,
    required this.onOpenSettings,
  });

  final ChairSyncController controller;
  final bool isLoggedIn;
  final WellnessController wellnessController;
  final VoidCallback onOpenAi;
  final VoidCallback onOpenGarden;
  final VoidCallback onOpenSettings;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

/// 管理座椅入座、資料同步、校準與總覽頁狀態。
class _DashboardPageState extends State<DashboardPage> {
  bool _isLoading = false;
  final Set<String> _promptedAutoCheckoutIds = {};
  late final VoidCallback _controllerListener;
  Timer? _pageTimer;
  final ScrollController _scrollController = ScrollController();

  String _postureDisplay = '無人就坐';
  String _postureCode = '';

  Color _color = const Color(0xFF64748B);

  /// 將座椅使用時長格式化為精簡的時、分、秒文字。
  String get _pageElapsedText {
    final sessionOpenedAt = widget.controller.sessionOpenedAt;
    if (sessionOpenedAt == null) return '0秒';

    final elapsed = DateTime.now().difference(sessionOpenedAt);
    final hours = elapsed.inHours;
    final minutes = elapsed.inMinutes.remainder(60);
    final seconds = elapsed.inSeconds.remainder(60);
    if (hours > 0) {
      return '$hours時${minutes.toString().padLeft(2, '0')}分${seconds.toString().padLeft(2, '0')}秒';
    }
    if (minutes > 0) {
      return '$minutes分${seconds.toString().padLeft(2, '0')}秒';
    }
    return '$seconds秒';
  }

  /// 註冊控制器監聽器、啟動使用時長計時並入座。
  @override
  void initState() {
    super.initState();
    _controllerListener = () {
      if (mounted) _syncFromController();
    };
    widget.controller.addListener(_controllerListener);
    widget.wellnessController.addListener(_controllerListener);
    for (final item in widget.controller.notifications) {
      if (item['kind']?.toString() != 'auto_checkout') continue;
      final id = item['id']?.toString();
      if (id != null && id.isNotEmpty) _promptedAutoCheckoutIds.add(id);
    }
    _pageTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    _syncFromController();
    _enterPage();
  }

  /// 控制器或登入狀態變更時，重新綁定監聽器並更新姿勢資料。
  @override
  void didUpdateWidget(DashboardPage old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_controllerListener);
      widget.controller.addListener(_controllerListener);
      _syncFromController();
    }
    // 登入狀態改變時立即重新拉資料
    if (old.isLoggedIn != widget.isLoggedIn) _fetch();
  }

  /// 取消頁面計時器、釋放捲動控制器並移除控制器訂閱。
  @override
  void dispose() {
    _pageTimer?.cancel();
    _scrollController.dispose();
    widget.controller.removeListener(_controllerListener);
    widget.wellnessController.removeListener(_controllerListener);
    super.dispose();
  }

  /// 入座已儲存的座椅並開始同步；必要時提供校準操作。
  Future<void> _enterPage() async {
    if (!widget.isLoggedIn) return;

    try {
      final identity = widget.controller.identity;
      final chairId = await ApiService.getSavedChairId();
      if (!mounted || identity != widget.controller.identity) return;
      if (chairId == null || chairId.isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('請先到設定選擇椅子，再開始坐姿監測。')));
        return;
      }
      final checkin = await ApiService.chairCheckin(deviceId: chairId);
      if (!mounted || identity != widget.controller.identity) return;
      if (!checkin.success) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(checkin.message)));
        return;
      }
      // 首頁已啟動定時輪詢，入座後只需更新一次最新狀態。
      widget.controller.startSession();
      await _fetch();
      if (!mounted ||
          identity != widget.controller.identity ||
          checkin.calibrated) {
        return;
      }
      final openSettings = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('需要校準坐姿'),
          content: const Text('請前往個人設定的座椅設定進行校準。校準時請坐正並保持不動約 5 秒。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('稍後'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('前往設定'),
            ),
          ],
        ),
      );
      if (openSettings == true && mounted) widget.onOpenSettings();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('進入坐姿監測頁失敗，請稍後再試。')));
    }
  }

  /// 將控制器狀態同步至總覽，並對新的自動離座狀態僅提示一次。
  void _syncFromController() {
    setState(() {
      _postureDisplay = widget.controller.postureLabel.isNotEmpty
          ? widget.controller.postureLabel
          : '無人就坐';
      _postureCode = widget.controller.postureCode;
      // 不在同步時自動顯示 AI 建議；改為按鈕按下時才載入/顯示
      _color = widget.controller.postureCode.isNotEmpty
          ? ApiService.postureColor(widget.controller.postureCode)
          : const Color(0xFF64748B);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      var hasUnpromptedAutoCheckout = false;
      for (final item in widget.controller.notifications.reversed) {
        if (item['kind']?.toString() != 'auto_checkout') continue;
        final id = item['id']?.toString();
        if (id == null || id.isEmpty) continue;
        if (_promptedAutoCheckoutIds.add(id)) {
          hasUnpromptedAutoCheckout = true;
        }
      }
      if (hasUnpromptedAutoCheckout &&
          widget.controller.tryAcquireAutoCheckoutPrompt()) {
        _promptRecheckIn();
      }
    });
  }

  /// 後端回報自動離座後，詢問是否要再次入座。
  Future<void> _promptRecheckIn() async {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final shouldCheckin = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('椅子已自動離座'),
        content: const Text('要重新入座並繼續監測嗎？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('稍後'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('重新入座'),
          ),
        ],
      ),
    );
    if (shouldCheckin != true || !mounted) return;
    final chairId = await ApiService.getSavedChairId();
    if (!mounted) return;
    if (chairId == null || chairId.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('請先到設定選擇椅子。')));
      return;
    }
    final result = await ApiService.chairCheckin(deviceId: chairId);
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(content: Text(result.success ? '已重新入座' : result.message)),
    );
    if (result.success) {
      widget.controller.startSession();
      await widget.controller.refreshFromServer();
    }
  }

  /// 更新後端狀態，並回報是否取得姿勢資料。
  Future<void> _fetch() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);

    // 由控制器依後端輪詢同步資料，畫面跟著控制器狀態更新
    await widget.controller.refreshFromServer();
    if (mounted) setState(() => _isLoading = false);
  }

  /// 顯示即時姿勢數據、近期歷史紀錄與座椅操作。
  @override
  Widget build(BuildContext context) {
    final isGood = _postureCode == 'normal';

    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 姿勢狀態主卡片
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  _color.withValues(alpha: 0.92),
                  _color.withValues(alpha: 0.68),
                ],
              ),
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: _color.withValues(alpha: 0.25),
                  blurRadius: 20,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.airline_seat_recline_normal_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '目前姿勢狀態',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 4),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 350),
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, 0.2),
                                      end: Offset.zero,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                            child: Text(
                              _postureDisplay,
                              key: ValueKey(_postureDisplay),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 28,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (_isLoading)
                          const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        if (_isLoading) const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.18),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              const Text(
                                '你已就座時長',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _pageElapsedText,
                                style: const TextStyle(
                                  color: Colors.white,

                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _postureDisplay == '無人就坐'
                    ? const SizedBox.shrink()
                    : Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          isGood ? '目前良好，請維持這個姿勢' : '建議立即調整肩頸與背部角度',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          LayoutBuilder(
            builder: (context, constraints) {
              final battery = widget.controller.chairBattery;
              final chairOnline = widget.controller.chairOnline;
              final batteryColor = !chairOnline
                  ? const Color(0xFF94A3B8)
                  : (battery?.isLow ?? false)
                  ? const Color(0xFFDC2626)
                  : const Color(0xFF16A34A);
              final cards = [
                _InfoCard(
                  title: '姿勢評分',
                  value: widget.controller.postureScoreText,
                  icon: Icons.speed_rounded,
                  accent: _color,
                ),
                _InfoCard(
                  title: '風險等級',
                  value: widget.controller.dailyRisk,
                  icon: Icons.warning_amber_rounded,
                  accent: _color,
                ),
                _InfoCard(
                  title: '今日提醒',
                  value: widget.controller.todayReminderText,
                  icon: Icons.notifications_active_rounded,
                  accent: const Color(0xFF7C3AED),
                ),
                _InfoCard(
                  title: '椅子電量',
                  value:
                      battery?.label(online: chairOnline) ??
                      (chairOnline ? '電量未知' : '離線'),
                  icon: Icons.battery_std_rounded,
                  accent: batteryColor,
                  valueColor: batteryColor,
                ),
              ];
              final columns = constraints.maxWidth >= 560 ? 4 : 2;
              final cardWidth =
                  (constraints.maxWidth - (columns - 1) * 10) / columns;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: cards
                    .map((card) => SizedBox(width: cardWidth, child: card))
                    .toList(),
              );
            },
          ),

          const SizedBox(height: 16),

          _buildReportSnapshot(),
        ],
      ),
    );
  }

  /// 彙整總覽畫面顯示的近期姿勢紀錄。
  Widget _buildReportSnapshot() {
    final postureCounts = <String, double>{};
    final postureLabels = <String, String>{};
    final details = <String, String>{};
    for (final item in widget.controller.todayPostures) {
      final code = item['posture'] as String;
      final ratio = item['ratio'] as double;
      postureCounts[code] = (postureCounts[code] ?? 0) + ratio;
      postureLabels[code] =
          item['posture_display']?.toString() ?? ApiService.toDisplayName(code);
      details[code] = ChairSyncController.durationText(
        item,
        widget.controller.sittingMinutes,
      );
    }
    // 今日統計尚未取得時，沿用 Android 最近紀錄的次數分布。
    if (postureCounts.isEmpty) {
      for (final item in widget.controller.postureHistory) {
        final code = item['code']?.toString() ?? '';
        if (code == 'empty' || ApiService.toPostureCode(code) != code) continue;
        postureCounts[code] = (postureCounts[code] ?? 0) + 1;
        postureLabels[code] =
            item['label']?.toString() ?? ApiService.toDisplayName(code);
      }
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '最近姿勢紀錄分布',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 8),
          _buildPosturePieChart(postureCounts, postureLabels, details),
        ],
      ),
    );
  }

  /// 建立姿勢分布圖表與可調整版面的圖例。
  Widget _buildPosturePieChart(
    Map<String, double> postureCounts,
    Map<String, String> postureLabels,
    Map<String, String> details,
  ) {
    final total = postureCounts.values.fold<double>(0, (a, b) => a + b);
    if (total == 0) {
      return Container(
        height: 180,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Text(
          '目前尚無今日坐姿資料',
          style: TextStyle(color: Color(0xFF64748B)),
        ),
      );
    }

    final entries = postureCounts.entries
        .where((entry) => entry.value > 0)
        .toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 560;
        final chart = PieChart(
          PieChartData(
            centerSpaceRadius: compact ? 46 : 38,
            sectionsSpace: 2,
            centerSpaceColor: Colors.white,
            sections: entries
                .map(
                  (entry) => PieChartSectionData(
                    value: entry.value.toDouble(),
                    title: entry.value / total >= 0.08
                        ? '${((entry.value / total) * 100).round()}%'
                        : '',
                    color: ApiService.postureColor(entry.key),
                    radius: compact ? 68 : 54,
                    titleStyle: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                )
                .toList(),
          ),
        );
        final legendItems = entries
            .map(
              (entry) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: ApiService.postureColor(
                      entry.key,
                    ).withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: ApiService.postureColor(
                        entry.key,
                      ).withValues(alpha: 0.22),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _postureIcon(entry.key),
                        color: ApiService.postureColor(entry.key),
                        size: 20,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          postureLabels[entry.key] ??
                              ApiService.toDisplayName(entry.key),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            details[entry.key] ?? '${entry.value.toInt()} 次',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          Text(
                            _postureStatus(entry.key),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: ApiService.postureColor(entry.key),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            )
            .toList();

        if (compact) {
          return Column(
            children: [
              SizedBox(height: 220, child: chart),
              const SizedBox(height: 12),
              ...legendItems,
            ],
          );
        }

        return SizedBox(
          height: 240,
          child: Row(
            children: [
              Expanded(flex: 5, child: chart),
              const SizedBox(width: 16),
              Expanded(
                flex: 6,
                child: ListView(
                  padding: EdgeInsets.zero,
                  children: legendItems,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  IconData _postureIcon(String code) {
    switch (code) {
      case 'normal':
        return Icons.check_circle_rounded;
      case 'forward':
        return Icons.accessibility_new_rounded;
      case 'left':
      case 'right':
        return Icons.swap_horiz_rounded;
      case 'recline':
        return Icons.airline_seat_recline_extra_rounded;
      case 'sedentary':
        return Icons.hourglass_bottom_rounded;
      default:
        return Icons.info_outline_rounded;
    }
  }

  /// 依目前姿勢分數提供簡短的狀態文字。
  String _postureStatus(String code) {
    return code == 'normal' ? '正常' : '需要调整';
  }

  /// 建立健康功能捷徑與個人資料摘要卡片。
  // ignore: unused_element
  Widget _buildHealthOverview() {
    final advice = widget.controller.latestAdvice.trim();
    final wellness = widget.wellnessController;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '今日健康總覽',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _OverviewTile(
                  icon: Icons.psychology_alt_rounded,
                  title: 'AI 建議',
                  value: advice.isEmpty ? '等待同步' : advice,
                  color: const Color(0xFF2563EB),
                  onTap: widget.onOpenAi,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _OverviewTile(
                  icon: Icons.local_florist_rounded,
                  title: '健康花園',
                  value: 'Lv.${wellness.level ?? '—'} · ${wellness.points} 能量',
                  color: const Color(0xFF16A34A),
                  onTap: widget.onOpenGarden,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _OverviewTile(
                  icon: Icons.history_rounded,
                  title: '歷史報表',
                  value: '${widget.controller.postureHistory.length} 筆姿勢紀錄',
                  color: const Color(0xFF7C3AED),
                  onTap: () {},
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _OverviewTile(
                  icon: Icons.tune_rounded,
                  title: '個人設定',
                  value: '調整身體資料與偏好',
                  color: const Color(0xFF0F766E),
                  onTap: widget.onOpenSettings,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 建立近期歷史清單，顯示姿勢分數、狀態與時間。
  // ignore: unused_element
  Widget _buildHistoryReport() {
    final history = widget.controller.postureHistory.reversed.take(12).toList();
    if (history.isEmpty) {
      return _reportSection(
        title: '歷史報表',
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: 20),
          child: Center(
            child: Text(
              '目前尚無姿勢歷史紀錄',
              style: TextStyle(color: Color(0xFF64748B)),
            ),
          ),
        ),
      );
    }

    return _reportSection(
      title: '歷史報表',
      child: Column(
        children: history.map((item) {
          final score = item['score'];
          final label = item['label']?.toString() ?? '未知姿勢';
          final time = item['time'] is DateTime
              ? _formatHistoryTime(item['time'] as DateTime)
              : '';
          final good = item['isGood'] == true;
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  good
                      ? Icons.check_circle_rounded
                      : Icons.warning_amber_rounded,
                  color: good
                      ? const Color(0xFF16A34A)
                      : const Color(0xFFEA580C),
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF334155),
                    ),
                  ),
                ),
                Text(
                  score is num && score.isFinite && score >= 0 && score <= 100
                      ? '$score 分'
                      : '尚無資料',
                  style: TextStyle(
                    color: good
                        ? const Color(0xFF16A34A)
                        : const Color(0xFFEA580C),
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  time,
                  style: const TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  /// 使用共用卡片樣式呈現報表標題與內容。
  Widget _reportSection({required String title, required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  String _formatHistoryTime(DateTime time) {
    return '${time.month}/${time.day} ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }
}

/// 在總覽區域顯示可點選的摘要卡片。
class _OverviewTile extends StatelessWidget {
  const _OverviewTile({
    required this.icon,
    required this.title,
    required this.value,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String value;
  final Color color;
  final VoidCallback onTap;

  /// 建立卡片圖示、標籤、數值與點選區域。
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        constraints: const BoxConstraints(minHeight: 104),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 7),
            Text(
              title,
              style: TextStyle(color: color, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF334155),
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顯示包含圖示、數值與說明文字的精簡數據卡片。
class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.accent,
    this.valueColor,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color accent;
  final Color? valueColor;

  /// 建立姿勢與座椅統計資料使用的精簡數據卡片。
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: accent),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: valueColor ?? const Color(0xFF0F172A),
            ),
          ),
        ],
      ),
    );
  }
}
