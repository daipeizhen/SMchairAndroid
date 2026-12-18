import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:smart_chair_app/models/wellness_models.dart';
import 'package:smart_chair_app/screens/health_garden_page.dart';
import 'package:smart_chair_app/services/api_service.dart';
import 'package:smart_chair_app/state/wellness_controller.dart';

class _GardenController extends WellnessController {
  @override
  Future<void> refreshHistory() async {}

  @override
  bool isCompletedToday(String taskId) => taskId == '1';

  @override
  List<WellnessTask> get tasks => [
    for (var i = 1; i <= 3; i++)
      WellnessTask(
        id: '$i',
        exerciseId: i,
        title: '伸展 $i',
        description: '說明',
        postureCode: 'ai',
        durationSeconds: 30,
        points: 10,
        videoUrl: Uri.parse('https://youtu.be/$i'),
      ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('同時更新只查一次花園，切換帳號後忽略舊回應', () async {
    SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
    final controller = WellnessController();
    addTearDown(controller.dispose);
    final started = Completer<void>();
    final old = Completer<http.Response>();
    var calls = 0;
    final client = MockClient((request) async {
      if (!request.url.path.endsWith('/wellness/garden')) {
        return http.Response('[]', 200);
      }
      calls++;
      if (calls == 1) {
        started.complete();
        return old.future;
      }
      return http.Response('{"points":35,"level":1,"streak":2}', 200);
    });
    await http.runWithClient(() async {
      final pending = Future.wait([
        controller.refreshGarden(),
        controller.refreshGarden(),
      ]);
      await started.future;
      await controller.initialize('bob');
      old.complete(http.Response('{"points":125,"level":2,"streak":8}', 200));
      await pending;
      expect(calls, 2);
      expect(controller.points, 35);
      expect(controller.level, 1);
      expect(controller.streak, 2);
      await controller.refreshGarden();
      expect(calls, 3);
    }, () => client);
  });

  // 有無 AI 推薦動作都必須保留後端指定的每日任務和總分。
  for (final hasPosture in [false, true]) {
    test('daily tasks retain server points with posture=$hasPosture', () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
      final controller = WellnessController();
      addTearDown(controller.dispose);
      final submissions = <int>[];
      var points = 0;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/agent/stretch-plan')) {
          return http.Response(
            jsonEncode({
              'recommended_exercises': hasPosture
                  ? [
                      {'id': 99},
                    ]
                  : [],
              'tasks': [
                {'id': 1, 'video_url': 'https://youtu.be/first'},
                {
                  'id': 2,
                  'video_url': '',
                  'youtube_url': 'https://youtu.be/second',
                },
                {'id': 3, 'video_url': 'javascript:invalid'},
              ],
            }),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path.endsWith('/wellness/complete')) {
          submissions.add(jsonDecode(request.body)['exercise_id'] as int);
          points = 20;
          return http.Response(
            jsonEncode({
              'garden': {'points': points},
            }),
            201,
          );
        }
        if (request.url.path.endsWith('/wellness/garden')) {
          return http.Response(
            jsonEncode({
              'points': points,
              'level': 5,
              'level_size': 80,
              'points_in_level': 12,
              'streak': 9,
            }),
            200,
          );
        }
        return http.Response('[]', 200);
      });
      await http.runWithClient(() async {
        await controller.initialize('alice');
        controller.setAiAdviceTasks([
          {'id': 1},
        ]);
        expect(controller.tasks.map((task) => task.exerciseId), [1, 2, 3]);
        expect(controller.tasks.map((task) => task.videoUrl), [
          Uri.parse('https://youtu.be/first'),
          Uri.parse('https://youtu.be/second'),
          null,
        ]);
        expect(await controller.completeTask(controller.tasks.first), isTrue);
        expect(submissions, [1]);
        expect(controller.points, 20);
        expect(controller.records.first.points, 0);
        expect(await controller.completeTask(controller.tasks.first), isFalse);
        expect(submissions, [1]);
        await controller.refreshHistory();
        expect(controller.level, 5);
        expect(controller.pointsInLevel, 12);
        expect(controller.levelSize, 80);
        expect(controller.growthProgress, 0.15);
        expect(controller.streak, 9);
        await controller.refreshGarden();
        expect(controller.points, 20);
      }, () => client);
    });
  }

  test(
    'garden follows first bonus, level change and daily deduplication',
    () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
      final controller = WellnessController();
      addTearDown(controller.dispose);
      var posts = 0;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/agent/stretch-plan')) {
          return http.Response('[{"id":1},{"id":2}]', 200);
        }
        if (request.url.path.endsWith('/wellness/complete')) {
          posts++;
          return http.Response('{}', 201);
        }
        if (request.url.path.endsWith('/wellness/garden')) {
          return http.Response(
            jsonEncode({
              'points': [90, 105, 115][posts],
              'level': [1, 2, 2][posts],
              'points_in_level': [90, 5, 15][posts],
              'level_size': 100,
              'streak': posts == 0 ? 0 : 3,
            }),
            200,
          );
        }
        return http.Response('[]', 200);
      });
      await http.runWithClient(() async {
        await controller.initialize('alice');
        final tasks = controller.tasks;
        expect(
          await Future.wait([
            controller.completeTask(tasks.first),
            controller.completeTask(tasks.first),
          ]),
          [true, false],
        );
        expect(controller.records.first.points, 15);
        expect(controller.level, 2);
        expect(await controller.completeTask(tasks.first), isFalse);
        expect(await controller.completeTask(tasks.last), isTrue);
        expect(controller.records.first.points, 10);
        expect(controller.points, 115);
        expect(controller.pointsInLevel, 15);
        expect(controller.streak, 3);
        expect(posts, 2);
      }, () => client);
    },
  );

  test('garden progress stays scoped to the current account', () async {
    SharedPreferences.setMockInitialValues({'wellness_alice_points': 80});
    final controller = WellnessController();
    addTearDown(controller.dispose);

    await controller.initialize('alice');
    expect(controller.points, 80);
    await controller.initialize('bob');
    expect(controller.points, 0);
    await controller.initialize('alice');
    expect(controller.points, 80);
  });

  testWidgets('推薦卡和三項每日任務均可觀看影片，包含已完成項目', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: HealthGardenPage(
          controller: _GardenController(),
          postureCode: 'ai',
        ),
      ),
    );
    expect(find.text('觀看伸展影片'), findsNWidgets(4));
    expect(find.byTooltip('完成任務'), findsNWidgets(2));
  });

  test('任務清單跳過空陣列及非清單欄位', () async {
    SharedPreferences.setMockInitialValues({'auth_token': 'test'});
    final plan = await http.runWithClient(
      ApiService.getStretchPlan,
      () => MockClient(
        (_) async => http.Response(
          '{"tasks":[],"recommended_exercises":{},"exercises":[{"id":4}],"data":[{"id":5}]}',
          200,
        ),
      ),
    );
    expect(plan.single['id'], 4);
  });

  test('內建任務不會新增本機點數或紀錄', () async {
    final controller = WellnessController();
    expect(await controller.completeTask(controller.tasks.first), isFalse);
    expect(controller.points, 0);
    expect(controller.records, isEmpty);
  });

  for (final hasAdvice in [false, true]) {
    test('每日任務優先，重新載入後保留點數 (有坐姿建議 $hasAdvice)', () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test'});
      var points = 0;
      var posts = 0;
      var plans = 0;
      await http.runWithClient(
        () async {
          final controller = WellnessController();
          await controller.initialize('test');
          expect(controller.tasks.map((t) => t.exerciseId), [1, 2, 3]);
          expect(await controller.completeTask(controller.tasks.first), isTrue);
          expect(posts, 1);
          expect(controller.points, 15);
          await controller.refreshHistory();
          expect(controller.points, 15);
          await controller.initialize('test');
          expect(plans, 1);
          expect(controller.tasks.map((t) => t.videoUrl?.toString()), [
            'https://youtu.be/first',
            'https://www.youtube.com/watch?v=second',
            null,
          ]);
          expect(controller.tasks.map((t) => t.exerciseId), [1, 2, 3]);
        },
        () => MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/agent/stretch-plan')) {
            plans++;
            return http.Response(
              jsonEncode({
                'tasks': [
                  {'id': 1, 'video_url': ' https://youtu.be/first '},
                  {
                    'id': 2,
                    'video_url': '',
                    'youtube_url': 'https://www.youtube.com/watch?v=second',
                  },
                  {'id': 3, 'video_url': 'https://youtube.com.invalid/third'},
                ],
                'recommended_exercises': [
                  if (hasAdvice) {'id': 99},
                ],
              }),
              200,
            );
          }
          if (path.endsWith('/wellness/complete')) {
            expect(request.method, 'POST');
            expect(jsonDecode(request.body)['exercise_id'], 1);
            posts++;
            points = 15;
            return http.Response('{"garden":{"points":15}}', 201);
          }
          if (path.endsWith('/wellness/garden')) {
            return http.Response(jsonEncode({'points': points}), 200);
          }
          return http.Response('[]', 200);
        }),
      );
    });
  }

  // 確認姿勢代碼會選取對應任務，未知代碼則安全地使用預設任務。
  test('posture maps to a concrete intervention task', () {
    final controller = WellnessController();

    expect(controller.taskForPosture('forward').id, 'neck-reset');
    expect(controller.taskForPosture('sedentary').id, 'stand-reset');
    expect(controller.taskForPosture('unknown').id, 'posture-check');
  });

  // 確認健康紀錄轉成 JSON 後仍可正確還原。
  test('wellness records preserve the intervention contract', () {
    final record = WellnessRecord(
      taskId: 'neck-reset',
      dateKey: '2026-10-16',
      completedAt: DateTime.parse('2026-10-16T08:30:00Z'),
      feedback: '肩頸比較放鬆',
      points: 15,
    );

    final restored = WellnessRecord.fromJson(record.toJson());

    expect(restored.taskId, record.taskId);
    expect(restored.dateKey, record.dateKey);
    expect(restored.feedback, record.feedback);
    expect(restored.points, record.points);
  });
}
