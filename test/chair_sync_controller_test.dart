import 'dart:async';
import 'package:smart_chair_app/services/api_service.dart';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_chair_app/state/chair_sync_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 首頁查詢可能包含重複週報，補查結果也可能與原資料重疊。
  test('weekly reports merge both responses before sorting by time', () async {
    SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
    final controller = ChairSyncController();
    addTearDown(controller.dispose);
    Map<String, String> weekly(int day) => {
      'kind': 'weekly',
      'id': '$day',
      'updated_at': '2026-01-0${day}T12:00:00Z',
    };
    final client = MockClient((request) async {
      final rows = request.url.queryParameters['kind'] == 'weekly'
          ? [weekly(3), weekly(3), weekly(1)]
          : [
              weekly(2),
              weekly(1),
              weekly(4),
              {'kind': 'posture'},
            ];
      return http.Response(jsonEncode(rows), 200);
    });
    await http.runWithClient(() async {
      final reports = await controller.getRecentWeeklyReports();
      expect(reports.map((row) => row['id']), ['4', '3', '2']);
    }, () => client);
  });

  test(
    'sync keeps historical posture separate from current occupancy',
    () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
      final controller = ChairSyncController();
      addTearDown(controller.dispose);
      Map<String, Object?>? status = {
        'online': true,
        'current': {
          'posture': 'normal',
          'confidence': 0.87,
          'timestamp': '2026-01-10T03:00:00Z',
          'posture_display': '標準坐姿',
        },
      };
      var failNotifications = false;
      final reminder = {
        'id': 'old-reminder',
        'posture': 'left',
        'chair_name': 'Chair A',
        'message': '震動指令已送出',
        'timestamp': DateTime.now().toIso8601String(),
      };
      final client = MockClient((request) async {
        final body = switch (request.url.path) {
          '/api/chair/status' => status,
          '/api/posture/history' => [
            {'posture': 'left'},
          ],
          '/api/notification/history' =>
            failNotifications ? null : [reminder, reminder],
          _ => null,
        };
        return http.Response(
          jsonEncode(body),
          body == null ? 503 : 200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      await http.runWithClient(() async {
        await controller.refreshFromServer();
        expect(controller.postureCode, 'normal');
        expect(controller.sessionOpenedAt, isNotNull);
        expect(controller.postureScore, isNull);
        expect(controller.postureLabel, '標準坐姿');
        expect(controller.todayReminderText, '1 次');
        expect(controller.notifications.single['chair'], 'Chair A');
        expect(controller.notifications.single['message'], '震動指令已送出');

        status = {'online': true, 'occupied': true};
        await controller.refreshFromServer();
        expect(controller.postureLabel, '等待坐姿資料');

        status = {
          'online': true,
          'active': true,
          'mine': false,
          'posture': null,
        };
        await controller.refreshFromServer();
        expect(controller.postureCode, isEmpty);
        expect(controller.postureLabel, '使用中');

        for (final nextStatus in <Map<String, Object>?>[
          {'online': false, 'posture': 'left'},
          {
            'online': true,
            'occupied': false,
            'latest': {'posture': 'left'},
          },
          {'online': true, 'status': 'online'},
          null,
        ]) {
          status = nextStatus;
          await controller.refreshFromServer();
          expect(
            controller.postureLabel,
            nextStatus?['online'] != true
                ? '無人就坐'
                : nextStatus?['status'] == 'online'
                ? '等待坐姿資料'
                : '無人就坐',
          );
          expect(controller.syncFailed, nextStatus == null);
          expect(controller.offline, nextStatus?['online'] == false);
          expect(
            controller.lastBackendSyncAt?.toUtc(),
            DateTime.utc(2026, 1, 10, 3),
          );
          expect(controller.postureScore, isNull);
          expect(controller.sessionOpenedAt, isNull);
          expect(controller.postureHistory.single['code'], 'left');
          expect(controller.notifications.single['id'], 'old-reminder');
        }
        failNotifications = true;
        status = {'online': true, 'posture': 'forward'};
        await controller.refreshFromServer();
        expect(controller.notificationError, isTrue);
        expect(controller.notifications, hasLength(1));
        expect(controller.chairOnline, isTrue);
        expect(controller.postureLabel, '頭部前傾');
        expect(controller.postureScore, isNull);
        status = {'online': false, 'last_seen': '2026-01-12T00:00:00Z'};
        await controller.refreshFromServer();
        expect(
          controller.lastBackendSyncAt?.toUtc(),
          DateTime.utc(2026, 1, 12),
        );
        controller.resetChairStatus();
        expect(controller.lastBackendSyncAt, isNull);
        controller.stopSession();
        expect(controller.lastBackendSyncAt, isNull);
        expect(controller.notifications, isEmpty);
      }, () => client);
    },
  );
  test(
    'today score and risk use server minutes, not live posture or ratio',
    () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
      final controller = ChairSyncController();
      addTearDown(controller.dispose);
      Object? today;
      var status = <String, Object>{
        'online': true,
        'posture': 'forward',
        'confidence': 0.99,
      };
      final client = MockClient((request) async {
        final body = switch (request.url.path) {
          '/api/posture/today' => today,
          '/api/chair/status' => status,
          _ => [],
        };
        return http.Response(jsonEncode(body), body == null ? 503 : 200);
      });
      void check(int? score, String risk) {
        expect(controller.postureScore, score);
        expect(
          controller.postureScoreText,
          score == null ? '尚無資料' : '$score 分',
        );
        expect(controller.dailyRisk, risk);
      }

      await http.runWithClient(() async {
        check(null, '尚無資料');
        for (final (minutes, score, risk) in [
          (0, 0, '高風險'),
          (59, 59, '高風險'),
          (60, 60, '中風險'),
          (79, 79, '中風險'),
          (80, 80, '低風險'),
          (100, 100, '低風險'),
          (59.5, 60, '中風險'),
          (79.5, 80, '低風險'),
          (120, 100, '低風險'),
        ]) {
          today = {
            'sitting_minutes': 100,
            'postures': [
              {'posture': 'normal', 'minutes': minutes, 'ratio': 0.1},
            ],
          };
          await controller.refreshFromServer();
          check(score, risk);
        }
        today = {
          'sitting_minutes': 4,
          'postures': [
            {'posture': 'normal', 'minutes': 3},
          ],
        };
        status = {'online': false, 'posture': 'normal'};
        await controller.refreshFromServer();
        check(75, '中風險');
        expect(controller.postureCode, 'empty');
        status = {'online': true, 'occupied': false};
        await controller.refreshFromServer();
        check(75, '中風險');
        controller.resetChairStatus();
        check(null, '尚無資料');
        for (final rows in [
          [],
          [
            {'posture': 'left', 'minutes': 4},
          ],
        ]) {
          today = {'sitting_minutes': 4, 'postures': rows};
          await controller.refreshFromServer();
          check(0, '高風險');
        }
        for (final invalid in [
          null,
          {},
          {'sitting_minutes': 5},
          for (final value in [0, null, -1, 'invalid'])
            {'sitting_minutes': value, 'postures': []},
          for (final value in [null, -1, 'bad'])
            {
              'sitting_minutes': 5,
              'postures': [
                {'posture': 'normal', 'minutes': value},
              ],
            },
        ]) {
          today = invalid;
          await controller.refreshFromServer();
          check(null, '尚無資料');
        }
        today = {
          'sitting_minutes': 2,
          'postures': [
            {'posture': 'normal', 'minutes': 1},
          ],
        };
        await controller.refreshFromServer();
        check(50, '高風險');
        controller.stopSession();
        check(null, '尚無資料');
      }, () => client);
    },
  );

  test('台灣跨日丟棄前一日回應，圖表排除離座、負值與異常比例', () async {
    SharedPreferences.setMockInitialValues({'auth_token': 'test'});
    var now = DateTime.utc(2026, 12, 18, 15, 59);
    final c = ChairSyncController()..clock = () => now;
    addTearDown(c.dispose);
    var calls = 0;
    final client = MockClient((r) async {
      if (!r.url.path.endsWith('/posture/today')) {
        return http.Response(
          r.url.path.endsWith('/chair/status') ? '{"online":false}' : '[]',
          200,
        );
      }
      calls++;
      now = DateTime.utc(2026, 12, 18, 16);
      return http.Response(
        jsonEncode({
          'sitting_minutes': 10,
          'postures': [
            {'posture': 'normal', 'minutes': calls == 1 ? 10 : 4},
            {'posture': 'left', 'minutes': 0, 'ratio': 0.05, 'episodes': 2},
            {'posture': 'right', 'minutes': 1, 'ratio': -1},
            {'posture': 'forward', 'minutes': 1, 'ratio': 2},
            {'posture': 'empty', 'minutes': 50},
          ],
        }),
        200,
      );
    });
    await http.runWithClient(c.refreshFromServer, () => client);
    expect(calls, 2);
    expect(c.postureScore, 40);
    expect(c.todayPostures.map((r) => r['posture']), ['normal', 'left']);
    expect(
      ChairSyncController.durationText(c.todayPostures.last, 10),
      '30秒・2次',
    );
    expect(
      ChairSyncController.durationText({'minutes': 1.5, 'records': 3}, 10),
      '1分30秒・3筆',
    );
    for (final n in [double.nan, double.infinity, -1]) {
      expect(ChairSyncController.durationText({'minutes': n}, 10), '尚無資料');
    }
  });

  test('換椅後忽略舊狀態，登出後清除帳號資料', () async {
    SharedPreferences.setMockInitialValues({
      'auth_token': 'test',
      'last_chair_device_id': 'A',
    });
    final c = ChairSyncController();
    addTearDown(c.dispose);
    final started = Completer<void>();
    final old = Completer<http.Response>();
    final client = MockClient((r) async {
      if (!r.url.path.endsWith('/chair/status')) {
        return http.Response('[]', 200);
      }
      if (r.url.queryParameters['device_id'] == 'A') {
        started.complete();
        return old.future;
      }
      expect(r.url.queryParameters['device_id'], 'B');
      return http.Response(
        '{"online":true,"posture":"right","battery":{"percent":32}}',
        200,
      );
    });
    await http.runWithClient(() async {
      final first = c.refreshFromServer();
      await started.future;
      c.resetChairStatus();
      await ApiService.saveChairId('B');
      await c.refreshFromServer();
      old.complete(http.Response('{"online":true,"posture":"left"}', 200));
      await first;
      expect(c.postureCode, 'right');
      expect(c.chairBattery?.percent, 32);
      c.clearUserData();
      expect(c.chairBattery, isNull);
      expect(c.chairOnline, isFalse);
      expect(c.postureScore, isNull);
    }, () => client);
  });

  test('不同週次保留，查詢失敗保留快取，成功空清單清除快取', () async {
    SharedPreferences.setMockInitialValues({'auth_token': 'test'});
    final c = ChairSyncController();
    addTearDown(c.dispose);
    var state = 0;
    final client = MockClient((r) async {
      if (state == 1) return http.Response('error', 503);
      if (state == 2) return http.Response('[]', 200);
      return http.Response(
        jsonEncode([
          for (final day in [21, 21, 14, 7])
            {
              'kind': 'weekly',
              'id': day,
              'timestamp': DateTime.utc(2026, 12, day).toIso8601String(),
            },
        ]),
        200,
      );
    });
    await http.runWithClient(() async {
      expect((await c.getRecentWeeklyReports()).map((r) => r['id']), [
        '21',
        '14',
        '7',
      ]);
      state = 1;
      expect(await c.getRecentWeeklyReports(), hasLength(3));
      expect(c.weeklyError, isTrue);
      state = 2;
      expect(await c.getRecentWeeklyReports(), isEmpty);
      expect(c.weeklyError, isFalse);
    }, () => client);
  });
}
