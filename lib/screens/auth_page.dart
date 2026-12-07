import 'package:flutter/material.dart';
import '../services/api_service.dart';

/// 指定登入表單目前顯示登入或註冊模式。
enum AuthMode { login, register }

/// 分類後端驗證錯誤，供表單內的提示使用。
enum _LoginErrorKind { unknown, username, password }

/// 收集帳號登入資料，並可讓使用者選擇座椅。
class AuthPage extends StatefulWidget {
  const AuthPage({super.key, required this.initialMode});

  final AuthMode initialMode;

  /// 使用者名稱已存在時，回傳註冊表單要顯示的錯誤。
  static String usernameValidationMessage({
    required bool isRegisterMode,
    required bool usernameExists,
  }) {
    if (isRegisterMode && usernameExists) {
      return '此使用者名稱已存在';
    }
    return '';
  }

  @override
  State<AuthPage> createState() => _AuthPageState();
}

/// 管理登入表單狀態、帳號驗證流程與座椅選擇流程。
class _AuthPageState extends State<AuthPage> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _forgotPasswordEmailController = TextEditingController();
  final _forgotPasswordUsernameController = TextEditingController();
  final _forgotPasswordCodeController = TextEditingController();
  final _forgotPasswordNewPasswordController = TextEditingController();
  final _forgotPasswordConfirmPasswordController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  late AuthMode _mode;
  bool _isSubmitting = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  String _usernameServerError = '';
  String _passwordServerError = '';
  String? _selectedChairId;
  bool _isLoadingChairs = false;

  /// 設定表單模式並還原先前儲存的座椅選擇。
  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _loadSavedChair();
  }

  /// 釋放登入表單持有的所有文字控制器。
  @override
  void dispose() {
    _usernameController.dispose();
    _emailController.dispose();
    _forgotPasswordEmailController.dispose();
    _forgotPasswordUsernameController.dispose();
    _forgotPasswordCodeController.dispose();
    _forgotPasswordNewPasswordController.dispose();
    _forgotPasswordConfirmPasswordController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  String get _title => _mode == AuthMode.login ? '登入' : '註冊';
  String get _headline => _mode == AuthMode.login ? '歡迎回來' : '建立使用者名稱';
  String get _subtitle =>
      _mode == AuthMode.login ? '登入後即可查看你的智慧座椅資料' : '註冊後即可開始使用完整功能';

  /// 還原此裝置上次選取的座椅。
  Future<void> _loadSavedChair() async {
    final chairId = await ApiService.getSavedChairId();
    if (mounted) setState(() => _selectedChairId = chairId);
  }

  /// 提示使用者從提供的線上清單中選取座椅。
  Future<String?> _showChairPicker(List<Map<String, dynamic>> chairs) async {
    var selectedId =
        chairs.any(
          (chair) => chair['device_id']?.toString() == _selectedChairId,
        )
        ? _selectedChairId
        : chairs.first['device_id']?.toString();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('選擇椅子'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: chairs.map((chair) {
                final deviceId = chair['device_id']?.toString() ?? '';
                final inUse = chair['username']?.toString().isNotEmpty ?? false;
                return ListTile(
                  onTap: deviceId.isEmpty
                      ? null
                      : () => setDialogState(() => selectedId = deviceId),
                  leading: Icon(
                    selectedId == deviceId
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                  ),
                  title: Text(deviceId),
                  subtitle: inUse ? const Text('使用中') : null,
                );
              }).toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('稍後再選'),
            ),
            FilledButton(
              onPressed: selectedId == null
                  ? null
                  : () => Navigator.pop(dialogContext, selectedId),
              child: const Text('確認'),
            ),
          ],
        ),
      ),
    );
  }

  /// 載入可用座椅，並在登入或註冊後儲存選擇結果。
  Future<void> _chooseChair({bool promptAfterAuth = false}) async {
    if (_isLoadingChairs) return;
    setState(() => _isLoadingChairs = true);
    try {
      final chairs = await ApiService.getChairs();
      final onlineChairs = chairs
          .where(
            (chair) =>
                chair['online'] == true &&
                (chair['device_id']?.toString().trim().isNotEmpty ?? false),
          )
          .toList();
      if (!mounted) return;
      if (onlineChairs.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              promptAfterAuth ? '目前沒有線上的椅子，可稍後到設定中選擇。' : '目前沒有線上的椅子，請確認椅子已開機。',
            ),
          ),
        );
        return;
      }
      final savedChairId = await ApiService.getSavedChairId();
      if (promptAfterAuth &&
          onlineChairs.any(
            (chair) => chair['device_id']?.toString() == savedChairId,
          )) {
        if (mounted) setState(() => _selectedChairId = savedChairId);
        return;
      }
      if (savedChairId != null && _selectedChairId != savedChairId) {
        _selectedChairId = savedChairId;
      }
      final selectedId = await _showChairPicker(onlineChairs);
      if (!mounted || selectedId == null) return;
      await ApiService.saveChairId(selectedId);
      if (mounted) setState(() => _selectedChairId = selectedId);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('取得椅子清單失敗：$error')));
    } finally {
      if (mounted) setState(() => _isLoadingChairs = false);
    }
  }

  /// 驗證使用者名稱是否可用、送出帳號資料並處理結果。
  Future<void> _submit() async {
    if (_isSubmitting || !_formKey.currentState!.validate()) return;

    final username = _usernameController.text.trim();

    setState(() {
      _isSubmitting = true;
      _usernameServerError = '';
      _passwordServerError = '';
    });

    final usernameExists = await ApiService.usernameExists(username);
    if (!mounted) return;

    if (_mode == AuthMode.login) {
      if (usernameExists == false) {
        setState(() {
          _usernameServerError = '無此使用者名稱，請去註冊';
          _passwordServerError = '';
          _isSubmitting = false;
        });
        return;
      }
    } else {
      if (usernameExists == true) {
        setState(() {
          _usernameServerError = AuthPage.usernameValidationMessage(
            isRegisterMode: true,
            usernameExists: true,
          );
          _passwordServerError = '';
          _isSubmitting = false;
        });
        return;
      }
    }

    final result = _mode == AuthMode.login
        ? await ApiService.login(username, _passwordController.text)
        : await ApiService.register(
            username,
            _emailController.text.trim(),
            _passwordController.text,
          );

    if (!mounted) return;

    setState(() => _isSubmitting = false);

    if (result.success) {
      await _chooseChair(promptAfterAuth: true);
      if (!mounted) return;
      Navigator.of(context).pop(result.email);
    } else {
      if (_mode == AuthMode.login) {
        final errorCode = result.errorCode?.toUpperCase();
        final authError = errorCode == 'USER_NOT_FOUND'
            ? _LoginErrorKind.username
            : errorCode == 'INVALID_PASSWORD'
            ? _LoginErrorKind.password
            : _classifyLoginError(result.message);
        if (authError == _LoginErrorKind.unknown) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(result.message)));
        }
        setState(() {
          _usernameServerError = authError == _LoginErrorKind.username
              ? '無此使用者名稱，請去註冊'
              : '';
          _passwordServerError = authError == _LoginErrorKind.password
              ? '密碼錯誤'
              : '';
        });
      } else if ((result.errorCode?.toUpperCase() ?? '') == 'ACCOUNT_EXISTS') {
        setState(() {
          _usernameServerError = AuthPage.usernameValidationMessage(
            isRegisterMode: true,
            usernameExists: true,
          );
          _passwordServerError = '';
        });
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(result.message)));
      }
    }
  }

  /// 透過對話框執行兩階段電子郵件驗證碼密碼重設流程。
  Future<void> _showForgotPasswordDialog() async {
    _forgotPasswordEmailController.text = _emailController.text.trim();
    _forgotPasswordUsernameController.text = _usernameController.text.trim();
    _forgotPasswordCodeController.clear();
    _forgotPasswordNewPasswordController.clear();
    _forgotPasswordConfirmPasswordController.clear();

    // 第一階段輸入帳號與電子郵件以索取驗證碼；第二階段輸入驗證碼與新密碼完成重設。
    var step = 1;
    var isBusy = false;
    var dialogError = '';

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            Future<void> requestCode() async {
              setDialogState(() {
                isBusy = true;
                dialogError = '';
              });
              final result = await ApiService.requestPasswordResetCode(
                username: _forgotPasswordUsernameController.text,
                email: _forgotPasswordEmailController.text,
              );
              setDialogState(() {
                isBusy = false;
                if (result.success) {
                  step = 2;
                  dialogError = '';
                } else {
                  dialogError = result.message;
                }
              });
            }

            Future<void> verifyAndReset() async {
              if (_forgotPasswordNewPasswordController.text !=
                  _forgotPasswordConfirmPasswordController.text) {
                setDialogState(() => dialogError = '兩次輸入的新密碼不相符');
                return;
              }
              setDialogState(() {
                isBusy = true;
                dialogError = '';
              });
              final result = await ApiService.verifyPasswordReset(
                username: _forgotPasswordUsernameController.text,
                code: _forgotPasswordCodeController.text,
                newPassword: _forgotPasswordNewPasswordController.text,
              );
              if (!mounted || !dialogContext.mounted) return;
              setDialogState(() => isBusy = false);
              if (result.success) {
                Navigator.of(dialogContext).pop();
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(result.message)));
              } else {
                setDialogState(() => dialogError = result.message);
              }
            }

            return AlertDialog(
              title: const Text('忘記密碼'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (step == 1) ...[
                      const Text('請輸入使用者名稱與註冊時使用的電子郵件，我們會寄送 6 碼驗證碼到信箱。'),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _forgotPasswordUsernameController,
                        decoration: const InputDecoration(
                          labelText: '使用者名稱',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _forgotPasswordEmailController,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(
                          labelText: '電子郵件',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ] else ...[
                      Text(
                        '驗證碼已寄到 ${_forgotPasswordEmailController.text}，請於 10 分鐘內完成設定。',
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _forgotPasswordCodeController,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        decoration: const InputDecoration(
                          labelText: '驗證碼（6 碼）',
                          border: OutlineInputBorder(),
                          counterText: '',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _forgotPasswordNewPasswordController,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: '新密碼（至少 6 碼）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _forgotPasswordConfirmPasswordController,
                        obscureText: true,
                        decoration: const InputDecoration(
                          labelText: '確認新密碼',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                    if (dialogError.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        dialogError,
                        style: const TextStyle(
                          color: Colors.red,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isBusy
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: const Text('取消'),
                ),
                if (step == 2)
                  TextButton(
                    onPressed: isBusy
                        ? null
                        : () => setDialogState(() {
                            step = 1;
                            dialogError = '';
                          }),
                    child: const Text('上一步'),
                  ),
                FilledButton(
                  onPressed: isBusy
                      ? null
                      : (step == 1 ? requestCode : verifyAndReset),
                  child: Text(
                    isBusy ? '處理中...' : (step == 1 ? '寄送驗證碼' : '重設密碼'),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// 後端未提供錯誤代碼時，推斷要標示的輸入欄位。
  _LoginErrorKind _classifyLoginError(String message) {
    final normalized = message.toLowerCase();
    if (normalized.contains('無此使用者名稱') ||
        normalized.contains('無此帳戶') ||
        normalized.contains('無此帳號') ||
        normalized.contains('不存在') ||
        normalized.contains('not found') ||
        normalized.contains('no such user') ||
        normalized.contains('user does not exist') ||
        normalized.contains('unknown account')) {
      return _LoginErrorKind.username;
    }

    if (normalized.contains('密碼') ||
        normalized.contains('password') ||
        normalized.contains('帳號或密碼錯誤') ||
        normalized.contains('invalid credentials') ||
        normalized.contains('authentication failed') ||
        normalized.contains('wrong password') ||
        normalized.contains('incorrect password') ||
        normalized.contains('帳號錯誤')) {
      return _LoginErrorKind.password;
    }

    return _LoginErrorKind.unknown;
  }

  /// 依目前驗證模式建立登入或註冊表單。
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _title,
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
        ),
        centerTitle: true,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 標題列
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 44,
                            decoration: BoxDecoration(
                              color: Theme.of(context).primaryColor,
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _title,
                              style: const TextStyle(
                                fontSize: 30,
                                fontWeight: FontWeight.w800,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _headline,
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _subtitle,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.black54,
                        ),
                      ),
                      const SizedBox(height: 16),

                      if (_mode == AuthMode.login) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.only(top: 2),
                                    child: Icon(
                                      Icons.event_seat_rounded,
                                      color: Color(0xFF2563EB),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      _selectedChairId == null
                                          ? '尚未選擇椅子'
                                          : '目前椅子：$_selectedChairId',
                                      softWrap: true,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerRight,
                                child: OutlinedButton.icon(
                                  onPressed: _isSubmitting || _isLoadingChairs
                                      ? null
                                      : () => _chooseChair(),
                                  icon: _isLoadingChairs
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.swap_horiz_rounded),
                                  label: Text(
                                    _isLoadingChairs
                                        ? '載入中'
                                        : _selectedChairId == null
                                        ? '選擇椅子'
                                        : '更換椅子',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],

                      // 使用者名稱（登入 & 註冊都需要）
                      TextFormField(
                        controller: _usernameController,
                        onChanged: (_) {
                          if (_usernameServerError.isNotEmpty) {
                            setState(() => _usernameServerError = '');
                          }
                        },
                        decoration: const InputDecoration(
                          labelText: '使用者名稱',
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) =>
                            (v ?? '').trim().isEmpty ? '請輸入使用者名稱' : null,
                      ),
                      if (_usernameServerError.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Text(
                            _usernameServerError,
                            style: const TextStyle(
                              color: Colors.red,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),

                      // 電子郵件（註冊時選填）。
                      if (_mode == AuthMode.register) ...[
                        TextFormField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(
                            labelText: '電子郵件（選填）',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            final text = (v ?? '').trim();
                            if (text.isEmpty) return null;
                            if (!text.contains('@')) return '請輸入有效電子郵件';
                            return null;
                          },
                        ),
                        const SizedBox(height: 12),
                      ],

                      // 密碼
                      TextFormField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        onChanged: (_) {
                          if (_passwordServerError.isNotEmpty) {
                            setState(() => _passwordServerError = '');
                          }
                        },
                        decoration: InputDecoration(
                          labelText: '密碼',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                            ),
                            onPressed: () => setState(() {
                              _obscurePassword = !_obscurePassword;
                            }),
                          ),
                        ),
                        validator: (v) {
                          final text = v ?? '';
                          if (text.isEmpty) return '請輸入密碼';
                          if (_mode == AuthMode.register && text.length < 6) {
                            return '密碼至少需要 6 碼';
                          }
                          return null;
                        },
                      ),
                      if (_passwordServerError.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Text(
                            '密碼錯誤',
                            style: TextStyle(
                              color: Colors.red,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                      if (_mode == AuthMode.login) ...[
                        const SizedBox(height: 4),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _isSubmitting
                                ? null
                                : _showForgotPasswordDialog,
                            child: const Text('忘記密碼？'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),

                      // 密碼確認（只有註冊需要）
                      if (_mode == AuthMode.register) ...[
                        TextFormField(
                          controller: _confirmPasswordController,
                          obscureText: _obscureConfirmPassword,
                          decoration: InputDecoration(
                            labelText: '確認密碼',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureConfirmPassword
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                              onPressed: () => setState(() {
                                _obscureConfirmPassword =
                                    !_obscureConfirmPassword;
                              }),
                            ),
                          ),
                          validator: (v) {
                            final text = v ?? '';
                            if (text.isEmpty) return '請再次輸入密碼';
                            if (text != _passwordController.text) {
                              return '密碼不相符';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                      ] else
                        const SizedBox(height: 16),

                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: _isSubmitting || _isLoadingChairs
                              ? null
                              : _submit,
                          child: Text(
                            _isSubmitting
                                ? '處理中...'
                                : _isLoadingChairs
                                ? '載入椅子...'
                                : _title,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.center,
                        child: TextButton(
                          onPressed: _isSubmitting
                              ? null
                              : () => setState(() {
                                  _mode = _mode == AuthMode.login
                                      ? AuthMode.register
                                      : AuthMode.login;
                                  _usernameController.clear();
                                  _emailController.clear();
                                  _passwordController.clear();
                                  _confirmPasswordController.clear();
                                  // 註冊表單不再要求填寫身高與體重。
                                  _obscurePassword = true;
                                  _obscureConfirmPassword = true;
                                  _usernameServerError = '';
                                  _passwordServerError = '';
                                }),
                          child: Text(
                            _mode == AuthMode.login
                                ? '沒有使用者名稱？前往註冊'
                                : '已有使用者名稱？前往登入',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
