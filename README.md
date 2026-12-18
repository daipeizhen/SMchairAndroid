# 智慧辦公椅 Smart Chair Android

Flutter Android 用戶端透過 REST API 取得座椅、坐姿與健康任務資料。登入時選擇座椅，在健康總覽查看即時姿勢、電量、就座時間、提醒次數和分布圖。底部導覽可切換 AI 建議、健康花園與通知，右上角設定可管理個人資料、頭像、密碼、座椅及校準。

## 開發與啟動

本機驗證環境為 Windows、Flutter 3.41.4 stable、Dart 3.11.1、Android SDK 36.1.0 和 JDK 21。Dart 版本限制見 [pubspec.yaml](pubspec.yaml)。先在 Android Studio 安裝 SDK、Platform Tools 和 Emulator，於專案根目錄執行下列 PowerShell 指令。

```powershell
flutter --version
flutter doctor -v
flutter pub get
flutter devices
```

### 模擬器

確認 Device Manager 已建立對應 AVD。可用 `flutter emulators` 核對名稱。以下使用專案的 [啟動腳本](scripts/start_android.ps1)，若已有其他模擬器請調整裝置編號。

```powershell
powershell -ExecutionPolicy Bypass -File scripts/start_android.ps1 -AvdName Medium_Phone_API_36.1 -DeviceId emulator-5554 -ApiBaseUrl https://sandbar-badass-subfloor.ngrok-free.dev/api
```

腳本會優先使用 `ANDROID_SDK_ROOT`，其次是 `ANDROID_HOME`，兩者皆未設定時使用 `%LOCALAPPDATA%\Android\sdk`。若使用預設 AVD、裝置和 API，也可直接執行下列指令。

```powershell
powershell -ExecutionPolicy Bypass -File scripts/start_android.ps1
```

腳本會等待 Android 開機及套件管理服務連續兩次就緒，核對 AVD 名稱後才執行 `flutter run`。每輪最多等待約 180 秒。若 Flutter 回傳失敗且裝置仍離線或消失，腳本會再試一次。成功啟動後按 `r` 熱重載、`d` 保留 App 並離開偵錯，或按 `q` 結束執行。

### 啟動問題排查

| 現象 | 處理方式 |
| --- | --- |
| 已顯示 Built，隨後出現 `error: closed` 或 `device offline` | 先看下方 ADB 清單。開機初期可能暫時離線，等候腳本重試。若持續離線，在 Device Manager 對該 AVD 執行 Cold Boot，再重新啟動腳本。 |
| 裝置名稱不符 | 用 `flutter emulators` 查 AVD 名稱，搭配 `flutter devices` 確認連線編號。若 5554 已被占用，改用正確的 `-DeviceId`。 |
| API 網址格式錯誤 | PowerShell 直接使用 `https://`，冒號前和網址尾端都不要加反斜線。 |
| 服務協定連線失敗 | 確認裝置已在線後，可在啟動指令末尾加 `-NoDds`。這個選項只停用 Dart Development Service。 |
| 簽章不同或版本碼較低 | 先核對已安裝版本和簽章。請勿直接清除模擬器資料或解除安裝，以免遺失資料。 |

```powershell
$sdk = if ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } elseif ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "$env:LOCALAPPDATA\Android\sdk" }
$adb = Join-Path $sdk 'platform-tools\adb.exe'
& $adb devices -l
& $adb -s emulator-5554 shell getprop sys.boot_completed
& $adb -s emulator-5554 shell pm path android
```

正常情況下，清單中的狀態為 `device`，開機旗標為 `1`，最後一行會回傳以 `package:` 開頭的路徑。若使用其他裝置編號，請一併替換這兩行指令的目標。

### 實體手機

開啟開發人員選項與 USB 偵錯，連接手機並在手機上允許電腦偵錯。從 `flutter devices` 取得裝置 ID，再執行下列指令。

```powershell
$device = Read-Host 'Android 裝置 ID'
flutter run -d $device --dart-define=API_BASE_URL=https://sandbar-badass-subfloor.ngrok-free.dev
```

API 網址可包含結尾的 `/api`。更換後端時須重新啟動或建置，並確認手機能連到該網址。

## 資料與操作

- **即時監測**　進入同步流程立即查詢，預設每 5 秒更新座椅、歷史與通知，每 45 秒更新當日統計。座椅支援 normal、left、right、forward、recline、sedentary、empty。離線時清除即時姿勢，線上缺少姿勢時等待下次同步。切換座椅會使前一次輪詢失效。
- **每日姿勢評分**　後端按台灣日期統計。將 `postures` 中 normal 的 `minutes` 加總，除以 `sitting_minutes` 再乘 100，四捨五入並限制於 0 至 100 分。有效就坐但沒有 normal 得 0 分。分母無效、缺資料或查詢失敗顯示「尚無資料」。離線或暫時離座仍可查看當天的統計。
- **風險等級**　80 至 100 分為低風險，60 至 79 分為中風險，0 至 59 分為高風險。健康總覽與 AI 頁面共用同一分級。此為專題自訂指標，不代表醫療診斷。
- **分布圖**　排除離座，依當日比例顯示，分鐘為零時用比例與就坐時間換算秒數。缺少可用比例與時長時顯示最近姿勢紀錄的次數分布。Android 沿用總覽圖表，沒有獨立的今日報表頁。
- **通知**　今日提醒按裝置日期計算最近 50 筆通知，排除週報及重複紀錄。週報去重後不足三份會補查最近 200 筆，最多顯示三份。查詢失敗保留上次結果。通知或 MQTT 指令送出紀錄無法證明實體馬達已震動。
- **AI 個人化建議**　登入並取得有效姿勢後，輸入需求，例如調整提醒設定。送出工作後以工作 ID 輪詢，查詢重試沿用原工作。依後端回覆顯示建議、參考資料、拒答或設定結果。有推薦動作時可開啟教學影片。取得建議後更新花園任務，新請求失敗時還原先前建議。
- **健康養成花園**　每個動作每日首次完成加 10 點，當天第一個動作再加 5 點，每 100 點升一級。完成後優先讀取回應的 `garden`，缺欄位再查花園。點數、等級、級內進度與連續天數由後端決定。同一帳號同時更新花園時共用查詢，切換帳號後忽略舊回應。任務及完成紀錄依帳號快取，內建備用動作無法取得本機獎勵。

## API 對照

下表使用共同前綴 `/api`，實作見 [ApiService](lib/services/api_service.dart)。

| 用途 | 方法與路徑 |
| --- | --- |
| 帳號 | GET `/users/exists?username=…`、POST `/login`、POST `/register` |
| 密碼 | POST `/auth/forgot-password/request`、POST `/auth/forgot-password/verify`、POST `/auth/change-password` |
| 個人資料 | GET `/me`、PATCH `/me/update`、POST `/me/avatar/upload`、POST `/me/delete` |
| 座椅 | GET `/chairs`、GET `/chair/status?device_id=…`、POST `/chair/checkin`、POST `/chair/checkout` |
| 校準 | POST、GET `/chair/calibration` |
| 坐姿 | GET `/posture/today`、GET `/posture/history?limit=100` |
| 通知 | GET `/notification/history?limit=50`、GET `/notification/history?kind=weekly&limit=3`，補查使用 `limit=200` |
| AI | POST `/agent/jobs`、GET `/agent/jobs/{jobId}`、GET `/agent/stretch-plan` |
| 花園 | GET `/wellness/garden`、POST `/wellness/complete`、GET `/wellness/history?days=30` |

## 專案結構與驗證

[程式入口](lib/main.dart) 建立共用控制器。[畫面](lib/screens/) 負責互動與呈現，[狀態管理](lib/state/) 協調同步和快取，[資料模型](lib/models/) 定義任務與紀錄，[服務層](lib/services/) 處理 API。[Android 專案](android/) 保存平台與簽署配置，[資源](assets/) 包含字型，[測試](test/) 使用模擬回應驗證主要流程。

```powershell
flutter analyze
flutter test
git diff --check
git status --short
```

## 正式 APK 與下載

本機建置需要原有的 `android/key.properties`、正式 Keystore 和正確的簽署參數。缺少任何一項時先停止建置，勿提交金鑰或密碼。

```powershell
flutter build apk --release --dart-define=API_BASE_URL=https://sandbar-badass-subfloor.ngrok-free.dev
```

輸出為 `build/app/outputs/flutter-apk/app-release.apk`。本機預設沿用 pubspec 版本。[GitHub Actions](.github/workflows/android-build.yml) 在推送到 `zhen` 或手動執行時還原正式金鑰，以 `1.1.執行編號` 和 `100000 + 執行編號` 覆寫版本，驗證簽署憑證、保存 APK 並建立或更新 GitHub Release。推送前先在本機跑完分析與測試。

從 [最新 Android Release](https://github.com/daipeizhen/SMchairAndroid/releases/latest) 的 Assets 下載 `app-release.apk`，開啟後依手機提示允許該來源安裝。安裝完成可關閉該權限。若已安裝較高版本碼，請使用版本碼更新且簽章相同的發行檔，避免移除既有資料。

## 展示前確認

確認 ngrok、後端、AI 服務及座椅在線。以展示帳號確認入座、坐正校準、離座再連線、切椅、任務完成後重新登入、提醒與不同週報。實測 AI 拒答、自然語言調整提醒與影片連結。手機網路、座椅感測與實體震動需要現場驗證。當日提醒若超過查詢上限，畫面僅統計已取得的紀錄。
