# 設定模擬器、目標裝置、API 網址及是否停用 DDS。
param(
  [string]$AvdName = "Medium_Phone_API_36.1",
  [string]$DeviceId = "emulator-5554",
  [string]$ApiBaseUrl = "https://sandbar-badass-subfloor.ngrok-free.dev/api",
  [switch]$NoDds
)

# PowerShell 網址不需要反斜線跳脫，避免將錯誤位址編入 App。
$apiUri = $null
if ($ApiBaseUrl.Contains('\') -or
    -not [Uri]::TryCreate($ApiBaseUrl, [UriKind]::Absolute, [ref]$apiUri) -or
    $apiUri.Scheme -notin @('http', 'https') -or !$apiUri.Host) {
  throw 'API 網址格式錯誤，請使用 https://主機名稱/api，勿加入反斜線。'
}

# 優先使用 Android Studio 設定的 SDK 路徑，否則改用標準安裝位置。
$sdk = if ($env:ANDROID_SDK_ROOT) {
  $env:ANDROID_SDK_ROOT
} elseif ($env:ANDROID_HOME) {
  $env:ANDROID_HOME
} else {
  "$env:LOCALAPPDATA\Android\sdk"
}

$adb = Join-Path $sdk "platform-tools\adb.exe"
$emulator = Join-Path $sdk "emulator\emulator.exe"

# 找不到必要的 Android SDK 工具時，立即以明確訊息停止執行。
if (-not (Test-Path $adb) -or -not (Test-Path $emulator)) {
  throw "找不到 Android SDK。請確認 Android Studio 與 Android SDK 已安裝。"
}

# 僅檢查指定裝置，避免重新啟動整個 ADB 服務而中斷其他連線。
function Get-ChairDeviceState {
  foreach ($line in (& $adb devices)) {
    if ($line -match ('^{0}\s+(\S+)' -f [regex]::Escape($DeviceId))) {
      return $Matches[1]
    }
  }
  return ''
}

function Wait-ChairAndroid {
  & $adb start-server | Out-Null
  if ($LASTEXITCODE -ne 0) { throw '無法啟動 ADB 服務，請檢查 Android SDK。' }
  $deadline = (Get-Date).AddSeconds(180)
  $started = $false
  $stable = 0
  $offlineChecks = 0
  while ((Get-Date) -lt $deadline) {
    $state = Get-ChairDeviceState
    if ($state -ne 'offline') { $offlineChecks = 0 }
    if ($state -eq 'device') {
      # 開機旗標可能早於套件管理服務就緒，連續確認兩次才能安裝 APK。
      $boot = & $adb -s $DeviceId shell getprop sys.boot_completed 2>$null
      if ($boot -eq '1') {
        $package = & $adb -s $DeviceId shell pm path android 2>$null
        if ($LASTEXITCODE -eq 0 -and $package -match '^package:') {
          $stable++
          if ($stable -ge 2) {
            # 相同埠號可能已被其他 AVD 使用，確認名稱後才進行安裝。
            if ($DeviceId -match '^emulator-\d+$') {
              $name = & $adb -s $DeviceId emu avd name 2>$null | Select-Object -First 1
              if ($name -and $name.Trim() -ne $AvdName) {
                throw "$DeviceId 正在執行 $name，請確認 -AvdName 與 -DeviceId。"
              }
              if (!$name) { $stable = 0; Start-Sleep -Seconds 2; continue }
            }
            return
          }
          Start-Sleep -Seconds 2
          continue
        }
      }
    } elseif ($state -eq 'offline') {
      # 開機初期短暫離線屬正常現象，持續離線才嘗試重新連線。
      $offlineChecks++
      if ($offlineChecks -eq 10) {
        & $adb -s $DeviceId reconnect 2>$null | Out-Null
      }
    } elseif (!$state -and !$started -and $DeviceId -match '^emulator-(\d+)$') {
      $port = $Matches[1]
      if (-not (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) {
        Write-Host "啟動 Android 模擬器 $AvdName ($DeviceId)..."
        Start-Process -WindowStyle Hidden -FilePath $emulator -ArgumentList "-avd", $AvdName, "-port", $port, "-no-snapshot", "-no-boot-anim", "-gpu", "auto", "-netdelay", "none", "-netspeed", "full"
        $started = $true
      }
    }
    $stable = 0
    Start-Sleep -Seconds 2
  }
  throw "Android 裝置 $DeviceId 未在 180 秒內就緒，最後 ADB 狀態為 '$state'。"
}

# 將裝置與 API 網址傳給 Flutter；也可依需求停用 DDS。
$flutterArgs = @(
  "run",
  "-d", $DeviceId,
  "--device-timeout", "120",
  "--dart-define=API_BASE_URL=$ApiBaseUrl"
)
if ($NoDds) {
  $flutterArgs += "--no-dds"
  Write-Host "已停用 Dart Development Service（僅建議用於服務協定連線失敗時）。"
}
# 只有執行失敗且裝置已離線或消失時才重試，保留其他錯誤的結束碼。
for ($attempt = 1; $attempt -le 2; $attempt++) {
  Wait-ChairAndroid
  Write-Host "啟動 Flutter Android 應用程式..."
  flutter @flutterArgs
  $runExit = $LASTEXITCODE
  if ($runExit -eq 0 -or $attempt -eq 2) { exit $runExit }
  if ((Get-ChairDeviceState) -notin @('offline', '')) { exit $runExit }
  Write-Host "Android 連線中斷，等待 $DeviceId 恢復後重試一次..."
}
