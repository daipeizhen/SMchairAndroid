import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:smart_chair_app/models/wellness_models.dart';
import 'package:smart_chair_app/services/api_service.dart';
import 'package:smart_chair_app/state/wellness_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
          expect(controller.tasks.map((t) => t.exerciseId), [1, 2, 3]);
        },
        () => MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/agent/stretch-plan')) {
            plans++;
            return http.Response(
              jsonEncode({
                'tasks': [
                  for (var i = 1; i <= 3; i++) {'id': i},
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
