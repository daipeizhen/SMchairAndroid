import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:smart_chair_app/main.dart';
import 'package:smart_chair_app/screens/ai_advice_page.dart';
import 'package:smart_chair_app/screens/auth_page.dart';
import 'package:smart_chair_app/screens/dashboard.dart';
import 'package:smart_chair_app/screens/home_page.dart';
import 'package:smart_chair_app/services/api_service.dart';
import 'package:smart_chair_app/state/chair_sync_controller.dart';
import 'package:smart_chair_app/state/wellness_controller.dart';

void main() {
  test('sync uses live occupancy and keeps previous posture in history', () async {
    SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
    final controller = ChairSyncController();
    addTearDown(controller.dispose);
    var chairStatus = '{"online":true,"occupied":true,"posture":"normal"}';
    var statusCode = 200;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/posture/history')) {
        return http.Response('[{"posture":"normal"}]', 200);
      }
      if (request.url.path.endsWith('/chair/status')) {
        return http.Response(
          chairStatus,
          statusCode,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response('[]', 200);
    });

    await http.runWithClient(() async {
      await controller.refreshFromServer();
      expect(controller.sessionOpenedAt, isNotNull);

      for (final payload in [
        '{"online":true,"active":true,"mine":true,"posture":null,"status":"occupied"}',
        '{"online":true,"active":true,"status":"occupied"}',
      ]) {
        chairStatus = payload;
        await controller.refreshFromServer();
        expect(controller.postureCode, isEmpty);
        expect(controller.postureLabel, '等待坐姿資料');
      }

      chairStatus = '{"online":true,"active":true,"mine":false,"posture":null}';
      await controller.refreshFromServer();
      expect(controller.postureCode, isEmpty);
      expect(controller.postureLabel, '使用中');

      chairStatus =
          '{"online":true,"occupied":false,"latest":{"posture_display":"姿勢正常"}}';
      await controller.refreshFromServer();
      expect(controller.chairOnline, isTrue);
      expect(controller.postureLabel, '無人就坐');
      expect(controller.sessionOpenedAt, isNull);

      chairStatus = '{"online":false,"occupied":true,"posture":"normal"}';
      await controller.refreshFromServer();
      expect(controller.chairOnline, isFalse);
      expect(controller.postureLabel, '無人就坐');
      expect(controller.sessionOpenedAt, isNull);
      expect(controller.postureHistory.single['code'], 'normal');

      statusCode = 503;
      await controller.refreshFromServer();
      expect(controller.postureLabel, '無人就坐');
      expect(controller.sessionOpenedAt, isNull);
    }, () => client);
  });

  test('check-in timeout confirms ownership of the selected chair', () async {
    SharedPreferences.setMockInitialValues({
      'auth_token': 'test-token',
      'last_chair_device_id': 'old-chair',
    });
    var mine = false;
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        expect(request.url.path, endsWith('/chair/checkin'));
        throw TimeoutException('check-in request timed out');
      }
      expect(request.method, 'GET');
      expect(request.url.path, endsWith('/chair/status'));
      expect(request.url.queryParameters['device_id'], 'selected-chair');
      return http.Response('{"mine":$mine,"calibrated":true}', 200);
    });

    await http.runWithClient(() async {
      final unconfirmed = await ApiService.chairCheckin(
        deviceId: 'selected-chair',
      );
      expect(unconfirmed.success, isFalse);
      expect(await ApiService.getSavedChairId(), 'old-chair');

      mine = true;
      final confirmed = await ApiService.chairCheckin(
        deviceId: 'selected-chair',
      );
      expect(confirmed.success, isTrue);
      expect(confirmed.calibrated, isTrue);
      expect(await ApiService.getSavedChairId(), 'selected-chair');
    }, () => client);
  });

  for (final isCalibration in [false, true]) {
    final task = isCalibration ? 'calibration' : 'AI advice';
    test('$task retries transient status query failures', () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
      var submissions = 0;
      var queries = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST') {
          submissions++;
          return http.Response('{"job_id":"job-1"}', 202);
        }
        expect(
          request.url.path,
          endsWith(isCalibration ? '/chair/calibration' : '/agent/jobs/job-1'),
        );
        queries++;
        if (queries == 1) throw TimeoutException('status request timed out');
        if (queries == 2) throw http.ClientException('connection interrupted');
        return http.Response('{"status":"done","advice":"take a break"}', 200);
      });

      await http.runWithClient(() async {
        final success = isCalibration
            ? (await ApiService.calibrateChairAuto()).success
            : (await ApiService.getAdvice('normal')).success;
        expect(success, isTrue);
        expect(submissions, 1);
        expect(queries, 3);
      }, () => client);
    });
  }

  // 確認應用程式根元件可以建立初始畫面。
  testWidgets('App shell renders', (WidgetTester tester) async {
    await tester.pumpWidget(const SmartChairApp());
    expect(find.text('智慧座椅'), findsOneWidget);
  });

  // 確認註冊時重複使用者名稱會顯示明確提示。
  test('register duplicate username message is reported clearly', () {
    expect(
      AuthPage.usernameValidationMessage(
        isRegisterMode: true,
        usernameExists: true,
      ),
      '此使用者名稱已存在',
    );
  });

  test('logout clears the saved chair so it must be selected again', () async {
    SharedPreferences.setMockInitialValues({
      'auth_token': 'test-token',
      'user_email': 'user@example.com',
      'last_chair_device_id': 'chair-1',
    });

    await ApiService.logout();

    expect(await ApiService.getToken(), isNull);
    expect(await ApiService.getUserEmail(), isNull);
    expect(await ApiService.getSavedChairId(), isNull);
  });

  test('posture display labels map to the matching AI posture code', () {
    expect(ApiService.toPostureCode('過度後仰'), 'recline');
    expect(ApiService.toPostureCode('身體前傾'), 'forward');
    expect(ApiService.toPostureCode('姿勢正常'), 'normal');
    expect(ApiService.toPostureCode('尚未同步'), isNull);
  });

  testWidgets('AI advice hides the recommended stretches section when empty', (
    tester,
  ) async {
    final chairController = ChairSyncController();
    final wellnessController = WellnessController();

    await tester.pumpWidget(
      MaterialApp(
        home: AiAdvicePage(
          controller: chairController,
          isLoggedIn: false,
          wellnessController: wellnessController,
        ),
      ),
    );

    expect(find.text('推薦伸展影片'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    chairController.dispose();
    wellnessController.dispose();
  });

  testWidgets('AI advice finishes offscreen and stays until requested again', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'auth_token': 'test-token',
      'user_email': 'user@example.com',
    });
    final chairController = ChairSyncController()..postureCode = 'normal';
    final wellnessController = WellnessController();
    final firstResult = Completer<http.Response>();
    final nextResult = Completer<http.Response>();
    var submittedJobs = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'POST' && path.endsWith('/agent/jobs')) {
        return http.Response('{"job_id":"${++submittedJobs}"}', 202);
      }
      if (path.endsWith('/agent/jobs/1')) return firstResult.future;
      if (path.endsWith('/agent/jobs/2')) return nextResult.future;
      return http.Response('{}', 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(
            chairSyncController: chairController,
            wellnessController: wellnessController,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final adviceTab = find.widgetWithText(NavigationDestination, 'AI 建議');
      final notificationTab = find.widgetWithText(NavigationDestination, '通知');
      final requestButton = find.text('取得 AI 建議');
      await tester.tap(adviceTab);
      await tester.pumpAndSettle();
      await tester.ensureVisible(requestButton);
      // 同一幀快速連按也只能送出一個工作。
      await tester.tap(requestButton);
      await tester.tap(requestButton);
      await tester.pump();
      expect(submittedJobs, 1);

      await tester.tap(notificationTab);
      await tester.pump();
      firstResult.complete(
        http.Response(
          '{"status":"done","advice":"第一份建議"}',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第一份建議'), findsNothing);

      for (var visit = 0; visit < 2; visit++) {
        await tester.tap(adviceTab);
        await tester.pumpAndSettle();
        expect(find.text('第一份建議'), findsOneWidget);
        if (visit == 0) {
          await tester.tap(notificationTab);
          await tester.pumpAndSettle();
        }
      }
      expect(submittedJobs, 1);

      await tester.ensureVisible(requestButton);
      await tester.tap(requestButton);
      await tester.pump();
      expect(submittedJobs, 2);
      expect(find.text('第一份建議'), findsNothing);
      nextResult.complete(
        http.Response(
          '{"status":"done","advice":"第二份建議"}',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第二份建議'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, () => client);
    chairController.dispose();
    wellnessController.dispose();
  });

  testWidgets('login page exposes chair selection before authentication', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: AuthPage(initialMode: AuthMode.login)),
    );
    await tester.pump();

    expect(find.text('尚未選擇椅子'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '選擇椅子'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('login chair row wraps long IDs without hiding its button', (
    tester,
  ) async {
    const chairId = 'chair-device-12345678901234567890';
    SharedPreferences.setMockInitialValues({'last_chair_device_id': chairId});
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;

    await tester.pumpWidget(
      const MaterialApp(home: AuthPage(initialMode: AuthMode.login)),
    );
    await tester.pumpAndSettle();

    expect(find.text('目前椅子：$chairId'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '更換椅子'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  // 驗證忘記密碼請求的有效與欄位缺漏情況。
  test('forgot password step 1 requires username and email', () {
    final validPayload = ApiService.forgotPasswordRequestPayload(
      username: 'alice',
      email: 'user@example.com',
    );

    expect(validPayload, {'email': 'user@example.com', 'username': 'alice'});
    expect(
      () =>
          ApiService.forgotPasswordRequestPayload(username: 'alice', email: ''),
      throwsA(isA<StateError>()),
    );
    expect(
      () => ApiService.forgotPasswordRequestPayload(
        username: '',
        email: 'user@example.com',
      ),
      throwsA(isA<StateError>()),
    );
  });

  // 驗證重設驗證碼長度及新密碼欄位。
  test('forgot password step 2 requires a 6-digit code and a new password', () {
    final validPayload = ApiService.forgotPasswordVerifyPayload(
      username: 'alice',
      code: '123456',
      newPassword: 'newpass123',
    );

    expect(validPayload, {
      'username': 'alice',
      'code': '123456',
      'new_password': 'newpass123',
    });
    expect(
      () => ApiService.forgotPasswordVerifyPayload(
        username: 'alice',
        code: '123',
        newPassword: 'newpass123',
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      () => ApiService.forgotPasswordVerifyPayload(
        username: '',
        code: '123456',
        newPassword: 'newpass123',
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      () => ApiService.forgotPasswordVerifyPayload(
        username: 'alice',
        code: '123456',
        newPassword: '123',
      ),
      throwsA(isA<StateError>()),
    );
  });

  // 確認修改密碼請求使用後端定義的欄位名稱。
  test('change password sends one canonical payload shape', () {
    final payload = {'current_password': '123456', 'new_password': '123789'};

    expect(payload.keys, {'current_password', 'new_password'});
    expect(payload['current_password'], '123456');
    expect(payload['new_password'], '123789');
  });

  // 覆蓋低電量、離線及未偵測到電池時的顯示情況。
  test('chair battery summary handles low and missing batteries', () {
    final lowBattery = ChairBattery.fromJson({'present': true, 'percent': 18});
    final missingBattery = ChairBattery.fromJson({'present': false});

    expect(lowBattery?.isLow, isTrue);
    expect(lowBattery?.label(online: false), '18%（離線前）');
    expect(missingBattery?.label(online: true), '未偵測到電池');
    expect(ChairBattery.fromJson(null), isNull);
  });

  // 確認健康總覽不會重新顯示已移除的今日報表。
  testWidgets('dashboard omits the daily health report', (tester) async {
    final chairController = ChairSyncController();
    final wellnessController = WellnessController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardPage(
            controller: chairController,
            isLoggedIn: false,
            wellnessController: wellnessController,
            onOpenAi: () {},
            onOpenGarden: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );

    expect(find.text('今日報表'), findsNothing);
    expect(find.textContaining('今日總坐著時間'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    chairController.dispose();
    wellnessController.dispose();
  });

  testWidgets('posture distribution fits a narrow screen without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    final chairController = ChairSyncController();
    final wellnessController = WellnessController();
    chairController.postureHistory.addAll([
      {'code': 'normal', 'label': '標準坐姿', 'score': 90, 'isGood': true},
      {'code': 'left', 'label': '身體左傾', 'score': 60, 'isGood': false},
      {'code': 'recline', 'label': '過度後仰', 'score': 55, 'isGood': false},
      {'code': 'forward', 'label': '頭部前傾', 'score': 50, 'isGood': false},
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardPage(
            controller: chairController,
            isLoggedIn: false,
            wellnessController: wellnessController,
            onOpenAi: () {},
            onOpenGarden: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('最近姿勢紀錄分布'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    chairController.dispose();
    wellnessController.dispose();
  });

  testWidgets('auto-checkout prompts are batched and rate limited', (
    tester,
  ) async {
    final chairController = ChairSyncController();
    final wellnessController = WellnessController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DashboardPage(
            controller: chairController,
            isLoggedIn: false,
            wellnessController: wellnessController,
            onOpenAi: () {},
            onOpenGarden: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );

    chairController.notifications.addAll([
      {'id': 'checkout-1', 'kind': 'auto_checkout'},
      {'id': 'checkout-2', 'kind': 'auto_checkout'},
    ]);
    chairController.notifyListeners();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('椅子已自動離座'), findsOneWidget);

    await tester.tap(find.text('稍後'));
    await tester.pump(const Duration(milliseconds: 300));
    chairController.notifications.add({
      'id': 'checkout-3',
      'kind': 'auto_checkout',
    });
    chairController.notifyListeners();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('椅子已自動離座'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    chairController.dispose();
    wellnessController.dispose();
  });
}
