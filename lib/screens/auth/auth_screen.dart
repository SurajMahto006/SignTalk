import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/auth/auth_service.dart';
import '../../services/cloud/cloud_database.dart';
import '../../services/privacy/policy_content.dart';
import '../../widgets/google_logo.dart';
import '../../widgets/sign_talk_logo.dart';
import '../settings/trust_center_pages.dart';

enum _AuthView {
  signIn,
  registerStep1,
  registerStep2,
  phoneEntry,
  phoneOtp,
  phoneProfile,
  forgotPassword,
}

class _DialCountry {
  const _DialCountry({
    required this.code,
    required this.dialCode,
    required this.label,
  });

  final String code;
  final String dialCode;
  final String label;
}

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  // Design tokens from Stitch Editorial Accessibility (signtalk_design_system.md).
  static const _primaryBlue = Color(0xFF2563EB);
  static const _primaryHover = Color(0xFF1D4ED8);
  static const _leftPanelBg = Color(0xFFEFF6FF);
  static const _surfaceWhite = Color(0xFFFFFFFF);
  static const _surfaceSubtle = Color(0xFFF8FAFC);
  static const _navyInk = Color(0xFF0F172A);
  static const _mutedInk = Color(0xFF475569);
  static const _outlineInk = Color(0xFF64748B);
  static const _borderColor = Color(0xFFCBD5E1);
  static const _borderSoft = Color(0xFFE2E8F0);
  static const _successInk = Color(0xFF15803D);
  static const _successBg = Color(0xFFDCFCE7);
  static const _successText = Color(0xFF14532D);
  static const _warningInk = Color(0xFFD97706);
  static const _errorInk = Color(0xFFDC2626);
  static const _errorBg = Color(0xFFFEF2F2);
  static const _errorText = Color(0xFF991B1B);

  static const _personStatuses = [
    'Normal person',
    'Hearing',
    'Mute',
    'Deaf',
    'Hard of hearing',
    'Deafblind',
    'Blind',
    'Low vision',
    'Non-speaking',
    'Speech difficulty',
    'Prefer not to say',
  ];

  static const _dialCountries = [
    _DialCountry(code: 'IN', dialCode: '+91', label: 'IN (+91)'),
    _DialCountry(code: 'US', dialCode: '+1', label: 'US (+1)'),
    _DialCountry(code: 'GB', dialCode: '+44', label: 'UK (+44)'),
    _DialCountry(code: 'AE', dialCode: '+971', label: 'AE (+971)'),
    _DialCountry(code: 'OTHER', dialCode: '', label: 'Code (+)'),
  ];

  _AuthView _view = _AuthView.signIn;

  final _signInFormKey = GlobalKey<FormState>();
  final _regStep1FormKey = GlobalKey<FormState>();
  final _regStep2FormKey = GlobalKey<FormState>();
  final _phoneEntryFormKey = GlobalKey<FormState>();
  final _phoneProfileFormKey = GlobalKey<FormState>();
  final _resetFormKey = GlobalKey<FormState>();

  final _loginEmailController = TextEditingController();
  final _loginPasswordController = TextEditingController();

  final _nameController = TextEditingController();
  final _userIdController = TextEditingController();
  final _regEmailController = TextEditingController();
  final _regPasswordController = TextEditingController();
  final _regConfirmPasswordController = TextEditingController();

  final _phoneController = TextEditingController();
  final _otpController = TextEditingController();
  final _otpFocusNode = FocusNode();

  final _resetEmailController = TextEditingController();

  _DialCountry _selectedCountry = _dialCountries.first;
  String _selectedPersonStatus = 'Normal person';
  bool _obscureLoginPassword = true;
  bool _obscureRegPassword = true;
  bool _obscureRegConfirmPassword = true;
  bool _isLoading = false;

  String? _errorMessage;
  String? _infoMessage;
  String? _sentPhoneFormatted;
  String? _userIdStatusMessage;
  bool? _isUserIdAvailable;

  Timer? _resendTimer;
  int _resendSeconds = 0;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _loginEmailController.dispose();
    _loginPasswordController.dispose();
    _nameController.dispose();
    _userIdController.dispose();
    _regEmailController.dispose();
    _regPasswordController.dispose();
    _regConfirmPasswordController.dispose();
    _phoneController.dispose();
    _otpController.dispose();
    _otpFocusNode.dispose();
    _resetEmailController.dispose();
    super.dispose();
  }

  void _switchView(_AuthView next, {bool clearMessages = true}) {
    setState(() {
      _view = next;
      if (clearMessages) {
        _errorMessage = null;
        _infoMessage = null;
      }
    });
  }

  void _startResendCooldown([int seconds = 45]) {
    _resendTimer?.cancel();
    setState(() => _resendSeconds = seconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendSeconds <= 1) {
        timer.cancel();
        setState(() => _resendSeconds = 0);
      } else {
        setState(() => _resendSeconds -= 1);
      }
    });
  }

  void _onUserIdChanged(String value) {
    final cleaned = value.trim().toLowerCase();
    if (cleaned.isEmpty) {
      setState(() {
        _userIdStatusMessage = null;
        _isUserIdAvailable = null;
      });
      return;
    }
    if (!RegExp(r'^[a-z0-9_.]+$').hasMatch(cleaned)) {
      setState(() {
        _userIdStatusMessage =
            'Only lowercase letters, numbers, underscores (_), and dots (.).';
        _isUserIdAvailable = false;
      });
      return;
    }
    if (cleaned.length < 3) {
      setState(() {
        _userIdStatusMessage = 'Must be at least 3 characters.';
        _isUserIdAvailable = false;
      });
      return;
    }
    if (cleaned.length > 32) {
      setState(() {
        _userIdStatusMessage = 'Keep User ID within 32 characters.';
        _isUserIdAvailable = false;
      });
      return;
    }
    if (!AuthService.instance.isUserIdAvailable(cleaned) ||
        cleaned == AuthService.demoUserId ||
        cleaned == 'demo') {
      setState(() {
        _userIdStatusMessage = 'User ID "@$cleaned" is already taken.';
        _isUserIdAvailable = false;
      });
      return;
    }
    setState(() {
      _userIdStatusMessage = 'Handle "@$cleaned" is valid.';
      _isUserIdAvailable = true;
    });
  }

  String _fullPhoneInput() {
    final raw = _phoneController.text.trim();
    if (raw.startsWith('+') || _selectedCountry.dialCode.isEmpty) {
      return raw;
    }
    final digitsOnly = raw.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.isEmpty) return '';
    return '${_selectedCountry.dialCode}$digitsOnly';
  }

  String _formatPhoneForDisplay(String raw) {
    final normalized = CloudDatabase.normalizePhone(raw);
    if (normalized.startsWith('+91') && normalized.length == 13) {
      return '+91 ${normalized.substring(3, 8)} ${normalized.substring(8)}';
    }
    return normalized;
  }

  int _passwordScore(String password) {
    if (password.isEmpty) return 0;
    var score = 0;
    if (password.length >= 6) score++;
    if (password.length >= 8) score++;
    if (RegExp(r'[A-Z]').hasMatch(password) &&
        RegExp(r'[a-z]').hasMatch(password)) {
      score++;
    }
    if (RegExp(r'[0-9!@#\$%^&*(),.?":{}|<>_\-]').hasMatch(password)) {
      score++;
    }
    return score.clamp(1, 4);
  }

  Future<void> _submitSignIn() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
    });

    if (!_signInFormKey.currentState!.validate()) return;

    setState(() => _isLoading = true);
    try {
      final result = await AuthService.instance.login(
        userId: _loginEmailController.text.trim(),
        password: _loginPasswordController.text,
      );
      if (!mounted) return;
      if (!result.success) {
        setState(() {
          _errorMessage = result.message ?? 'Could not sign in. Try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _continueRegistrationStep1() {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
    });
    if (!_regStep1FormKey.currentState!.validate()) return;
    _switchView(_AuthView.registerStep2);
  }

  Future<void> _submitRegistration() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
      _isLoading = true;
    });
    try {
      final result = await AuthService.instance.register(
        userId: _userIdController.text.trim(),
        name: _nameController.text.trim(),
        password: _regPasswordController.text,
        email: _regEmailController.text.trim(),
        role: _selectedPersonStatus,
      );
      if (!mounted) return;
      if (!result.success) {
        setState(() {
          _errorMessage =
              result.message ?? 'Could not create account. Try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleGoogleAuth() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
      _isLoading = true;
    });
    try {
      final result = await AuthService.instance.signInWithGoogle(
        role: _selectedPersonStatus,
      );
      if (!mounted) return;
      if (!result.success) {
        setState(() {
          _errorMessage =
              result.message ?? 'Google sign-in did not complete.';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _sendPhoneOtp({bool isResend = false}) async {
    FocusScope.of(context).unfocus();
    if (!isResend && !_phoneEntryFormKey.currentState!.validate()) {
      return;
    }

    final rawPhone = _fullPhoneInput();
    if (rawPhone.isEmpty) {
      setState(() {
        _errorMessage = 'Enter your mobile number first.';
      });
      return;
    }

    setState(() {
      _errorMessage = null;
      _infoMessage = null;
      _isLoading = true;
    });
    try {
      final result = await AuthService.instance.sendPhoneCode(rawPhone);
      if (!mounted) return;
      if (result.success) {
        _otpController.clear();
        _sentPhoneFormatted = _formatPhoneForDisplay(rawPhone);
        _view = _AuthView.phoneOtp;
        _infoMessage = isResend
            ? 'A fresh 6-digit verification code was sent.'
            : (result.message ?? 'Verification code sent.');
        _startResendCooldown(45);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _otpFocusNode.requestFocus();
        });
      } else {
        setState(() {
          _errorMessage =
              result.message ?? 'Could not send verification SMS.';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _verifyPhoneOtp() async {
    FocusScope.of(context).unfocus();
    final digits = _otpController.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length != 6) {
      setState(() {
        _errorMessage = 'Enter the full 6-digit verification code.';
      });
      return;
    }

    setState(() {
      _errorMessage = null;
      _infoMessage = null;
      _isLoading = true;
    });
    try {
      final result = await AuthService.instance.confirmPhoneCode(digits);
      if (!mounted) return;
      if (!result.success) {
        setState(() {
          _errorMessage =
              result.message ?? 'Verification failed. Check the code.';
        });
        return;
      }
      if (result.user == null) {
        _resendTimer?.cancel();
        setState(() {
          _view = _AuthView.phoneProfile;
          _infoMessage =
              result.message ?? 'Phone verified. Choose a name and @handle.';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _finishPhoneProfile() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
    });
    if (!_phoneProfileFormKey.currentState!.validate()) return;

    setState(() => _isLoading = true);
    try {
      final result = await AuthService.instance.finishPhoneAccount(
        userId: _userIdController.text.trim(),
        name: _nameController.text.trim(),
        role: _selectedPersonStatus,
      );
      if (!mounted) return;
      if (!result.success) {
        setState(() {
          _errorMessage =
              result.message ?? 'Could not save your SignTalk profile.';
        });
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _sendPasswordReset() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
    });
    if (!_resetFormKey.currentState!.validate()) return;

    setState(() => _isLoading = true);
    try {
      final result = await AuthService.instance.sendPasswordReset(
        _resetEmailController.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        if (result.success) {
          _infoMessage =
              result.message ??
              'Reset link sent. Check your inbox and follow the instructions.';
        } else {
          _errorMessage =
              result.message ?? 'Could not send password reset email.';
        }
      });
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _fillDemoUser() {
    setState(() {
      _view = _AuthView.signIn;
      _loginEmailController.text = AuthService.demoUserId;
      _loginPasswordController.text = AuthService.demoPassword;
      _errorMessage = null;
      _infoMessage =
          'Demo credentials filled (@demo_user). Tap Sign In to preview offline mode.';
    });
  }

  InputDecoration _inputDecoration({
    required String hintText,
    IconData? prefixIcon,
    String? prefixText,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 15),
      prefixText: prefixText,
      prefixStyle: const TextStyle(
        color: _outlineInk,
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
      prefixIcon: prefixIcon != null
          ? Icon(prefixIcon, size: 20, color: _outlineInk)
          : null,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: _surfaceWhite,
      isDense: false,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _borderColor),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _borderColor),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _primaryBlue, width: 1.8),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _errorInk, width: 1.2),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _errorInk, width: 1.8),
      ),
    );
  }

  ButtonStyle _primaryButtonStyle() {
    return ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return _primaryBlue.withValues(alpha: 0.55);
        }
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.pressed)) {
          return _primaryHover;
        }
        return _primaryBlue;
      }),
      foregroundColor: WidgetStateProperty.all(_surfaceWhite),
      elevation: WidgetStateProperty.all(0),
      minimumSize: WidgetStateProperty.all(const Size.fromHeight(48)),
      padding: WidgetStateProperty.all(
        const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
      shape: WidgetStateProperty.all(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      textStyle: WidgetStateProperty.all(
        const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    );
  }

  ButtonStyle _outlinedButtonStyle() {
    return OutlinedButton.styleFrom(
      backgroundColor: _surfaceWhite,
      foregroundColor: _navyInk,
      minimumSize: const Size.fromHeight(48),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      side: const BorderSide(color: _borderColor),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 900;
        return Scaffold(
          backgroundColor: _surfaceWhite,
          resizeToAvoidBottomInset: true,
          body: SafeArea(
            child: isDesktop
                ? Row(
                    children: [
                      Expanded(
                        child: _buildDesktopBrandPanel(constraints.maxHeight),
                      ),
                      Expanded(
                        child: Container(
                          color: _surfaceWhite,
                          alignment: Alignment.center,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 36,
                              vertical: 32,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 420),
                              child: _buildActiveView(isDesktop: true),
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 440),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildMobileHeader(),
                            const SizedBox(height: 14),
                            _buildActiveView(isDesktop: false),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _buildBrandMark({double size = 40}) {
    return SignTalkLogo(
      size: size,
      borderRadius: size * 0.26,
      padding: 2,
    );
  }

  Widget _buildDesktopBrandPanel(double viewportHeight) {
    final compactHeight = viewportHeight < 740;
    return Container(
      decoration: const BoxDecoration(
        color: _leftPanelBg,
        border: Border(right: BorderSide(color: _borderSoft)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: 40,
          vertical: compactHeight ? 24 : 36,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (viewportHeight - (compactHeight ? 48 : 72)).clamp(
              420,
              double.infinity,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildBrandMark(size: 40),
                  const SizedBox(width: 12),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SignTalk',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: _navyInk,
                          letterSpacing: -0.2,
                        ),
                      ),
                      Text(
                        'Indian Sign Language & Speech',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: _mutedInk,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsets.symmetric(
                  vertical: compactHeight ? 20 : 32,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: _surfaceWhite,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: _surfaceWhite,
                          width: 4,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x140F172A),
                            blurRadius: 24,
                            offset: Offset(0, 10),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: Image.asset(
                          'assets/images/signtalk-auth-hero.png',
                          fit: BoxFit.cover,
                          semanticLabel:
                              'Two SignTalk users communicating with Indian Sign Language and speech captions',
                        ),
                      ),
                    ),
                    SizedBox(height: compactHeight ? 20 : 28),
                    const Text(
                      'Communication\nwithout barriers.',
                      style: TextStyle(
                        fontSize: 34,
                        fontWeight: FontWeight.w700,
                        color: _navyInk,
                        height: 1.16,
                        letterSpacing: -0.7,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Connect through sign language, speech and text.',
                      style: TextStyle(
                        fontSize: 16,
                        color: _mutedInk,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
              const Row(
                children: [
                  Icon(
                    Icons.verified_user_outlined,
                    size: 18,
                    color: _primaryBlue,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'WCAG AA Accessible  •  Real-time ISL, Speech & Video',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: _mutedInk,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileHeader() {
    if (_view == _AuthView.phoneEntry ||
        _view == _AuthView.phoneOtp ||
        _view == _AuthView.phoneProfile ||
        _view == _AuthView.forgotPassword) {
      final backLabel = _view == _AuthView.phoneOtp
          ? 'Change number'
          : 'Back to Sign In';
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _buildBackLink(
            label: backLabel,
            onPressed: _isLoading
                ? null
                : () {
                    if (_view == _AuthView.phoneOtp) {
                      _resendTimer?.cancel();
                      _switchView(_AuthView.phoneEntry);
                    } else {
                      _switchView(_AuthView.signIn);
                    }
                  },
          ),
          _buildBrandMark(size: 32),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          _buildBrandMark(size: 38),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SignTalk',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: _navyInk,
                    letterSpacing: -0.2,
                  ),
                ),
                Text(
                  'Bridging ISL & Speech',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: _mutedInk,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveView({required bool isDesktop}) {
    return switch (_view) {
      _AuthView.signIn => _buildSignInView(),
      _AuthView.registerStep1 => _buildRegisterStep1View(),
      _AuthView.registerStep2 => _buildRegisterStep2View(),
      _AuthView.phoneEntry => _buildPhoneEntryView(isDesktop: isDesktop),
      _AuthView.phoneOtp => _buildPhoneOtpView(isDesktop: isDesktop),
      _AuthView.phoneProfile => _buildPhoneProfileView(),
      _AuthView.forgotPassword => _buildForgotPasswordView(isDesktop: isDesktop),
    };
  }

  Widget _buildFieldLabel(String text, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              text,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: _navyInk,
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  Widget _buildBackLink({
    required String label,
    required VoidCallback? onPressed,
  }) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: _mutedInk,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          minimumSize: const Size(0, 44),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        icon: const Icon(Icons.arrow_back_rounded, size: 18),
        label: Text(
          label,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }

  Widget _buildBanners() {
    if (_errorMessage == null && _infoMessage == null) {
      return const SizedBox.shrink();
    }
    final isError = _errorMessage != null;
    final message = _errorMessage ?? _infoMessage!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isError ? _errorBg : _successBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isError
                ? const Color(0xFFFECACA)
                : const Color(0xFF86EFAC),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              isError
                  ? Icons.error_outline_rounded
                  : Icons.check_circle_outline_rounded,
              size: 20,
              color: isError ? _errorInk : _successInk,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  fontWeight: FontWeight.w500,
                  color: isError ? _errorText : _successText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDivider(String text) {
    return Row(
      children: [
        const Expanded(child: Divider(color: _borderSoft, height: 1)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: _outlineInk,
            ),
          ),
        ),
        const Expanded(child: Divider(color: _borderSoft, height: 1)),
      ],
    );
  }

  Widget _buildStepHeader({required int step, required String stepLabel}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _leftPanelBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Step $step of 2',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _primaryBlue,
                  ),
                ),
              ),
              Text(
                stepLabel,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: _mutedInk,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: _primaryBlue,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: step >= 2 ? _primaryBlue : _borderSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSignInView() {
    return Form(
      key: _signInFormKey,
      child: AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Welcome back',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: _navyInk,
                letterSpacing: -0.5,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Sign in to continue your conversations on SignTalk.',
              style: TextStyle(
                fontSize: 14.5,
                color: _mutedInk,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 18),
            _buildBanners(),
            _buildFieldLabel('Email address'),
            TextFormField(
              controller: _loginEmailController,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.email],
              decoration: _inputDecoration(
                hintText: 'you@domain.com',
                prefixIcon: Icons.mail_outline_rounded,
              ),
              validator: (value) {
                final v = (value ?? '').trim().toLowerCase();
                if (v.isEmpty) return 'Please enter your email address.';
                if (v == AuthService.demoUserId || v == 'demo') return null;
                if (!v.contains('@') || !v.contains('.')) {
                  return 'Enter a valid email address.';
                }
                return null;
              },
            ),
            const SizedBox(height: 16),
            _buildFieldLabel(
              'Password',
              trailing: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: _isLoading
                    ? null
                    : () {
                        final email = _loginEmailController.text.trim();
                        if (email.contains('@')) {
                          _resetEmailController.text = email;
                        }
                        _switchView(_AuthView.forgotPassword);
                      },
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    'Forgot password?',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _primaryBlue,
                    ),
                  ),
                ),
              ),
            ),
            TextFormField(
              controller: _loginPasswordController,
              obscureText: _obscureLoginPassword,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.password],
              onFieldSubmitted: (_) => _isLoading ? null : _submitSignIn(),
              decoration: _inputDecoration(
                hintText: 'Enter your password',
                prefixIcon: Icons.lock_outline_rounded,
                suffixIcon: IconButton(
                  tooltip: _obscureLoginPassword
                      ? 'Show password'
                      : 'Hide password',
                  onPressed: () => setState(
                    () => _obscureLoginPassword = !_obscureLoginPassword,
                  ),
                  icon: Icon(
                    _obscureLoginPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 20,
                    color: _outlineInk,
                  ),
                ),
              ),
              validator: (value) {
                if ((value ?? '').isEmpty) {
                  return 'Please enter your password.';
                }
                return null;
              },
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _isLoading ? null : _submitSignIn,
              style: _primaryButtonStyle(),
              child: _isLoading
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: _surfaceWhite,
                      ),
                    )
                  : const Text('Sign In'),
            ),
            const SizedBox(height: 16),
            _buildDivider('or continue with'),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: _isLoading ? null : _handleGoogleAuth,
              style: _outlinedButtonStyle(),
              icon: const GoogleLogo(size: 20),
              label: const Text('Continue with Google'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _isLoading
                  ? null
                  : () => _switchView(_AuthView.phoneEntry),
              style: _outlinedButtonStyle(),
              icon: const Icon(
                Icons.phone_outlined,
                size: 20,
                color: _outlineInk,
              ),
              label: const Text('Continue with Phone'),
            ),
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  'New to SignTalk? ',
                  style: TextStyle(fontSize: 13.5, color: _mutedInk),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _isLoading
                      ? null
                      : () => _switchView(_AuthView.registerStep1),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                    child: Text(
                      'Create an account',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _primaryBlue,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: _isLoading ? null : _fillDemoUser,
                style: TextButton.styleFrom(
                  foregroundColor: _outlineInk,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                child: const Text('Fill Demo Account (@demo_user)'),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 2,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: _mutedInk,
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PolicyViewerScreen(
                        document: SignTalkPolicies.privacyPolicy,
                      ),
                    ),
                  ),
                  child: const Text('Privacy Policy'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: _mutedInk,
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PolicyViewerScreen(
                        document: SignTalkPolicies.termsOfService,
                      ),
                    ),
                  ),
                  child: const Text('Terms'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: _mutedInk,
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const TrustHubScreen(),
                    ),
                  ),
                  child: const Text('Safety, Security & AI'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRegisterStep1View() {
    final pwd = _regPasswordController.text;
    final score = _passwordScore(pwd);
    final strengthText = switch (score) {
      0 => 'Minimum 6 characters (8+ with mixed characters recommended)',
      1 => 'Weak password',
      2 => 'Fair password — add uppercase or a number',
      3 => 'Good password',
      _ => 'Strong password',
    };
    final strengthColor = switch (score) {
      0 => _mutedInk,
      1 => _errorInk,
      2 => _warningInk,
      _ => _successInk,
    };

    return Form(
      key: _regStep1FormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Create your account',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: _navyInk,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Join SignTalk in two quick steps.',
            style: TextStyle(fontSize: 14.5, color: _mutedInk),
          ),
          const SizedBox(height: 16),
          _buildStepHeader(step: 1, stepLabel: 'Account details'),
          const SizedBox(height: 20),
          _buildBanners(),
          LayoutBuilder(
            builder: (context, inner) {
              final sideBySide = inner.maxWidth >= 370;
              final nameField = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildFieldLabel('Full name'),
                  TextFormField(
                    controller: _nameController,
                    textInputAction: TextInputAction.next,
                    textCapitalization: TextCapitalization.words,
                    decoration: _inputDecoration(hintText: 'Aarav Sharma'),
                    validator: (value) {
                      if ((value ?? '').trim().isEmpty) {
                        return 'Enter your full name.';
                      }
                      return null;
                    },
                  ),
                ],
              );

              final handleField = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildFieldLabel('Username'),
                  TextFormField(
                    controller: _userIdController,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    onChanged: _onUserIdChanged,
                    decoration: _inputDecoration(
                      hintText: 'aarav_isl',
                      prefixText: '@ ',
                    ),
                    validator: (value) {
                      final cleaned = (value ?? '').trim().toLowerCase();
                      if (cleaned.length < 3 || cleaned.length > 32) {
                        return '3-32 characters required.';
                      }
                      if (!RegExp(r'^[a-z0-9_.]+$').hasMatch(cleaned)) {
                        return 'Use a-z, 0-9, _, . only.';
                      }
                      if (!AuthService.instance.isUserIdAvailable(cleaned) ||
                          cleaned == AuthService.demoUserId ||
                          cleaned == 'demo') {
                        return 'Already taken.';
                      }
                      return null;
                    },
                  ),
                ],
              );

              if (sideBySide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: nameField),
                    const SizedBox(width: 12),
                    Expanded(child: handleField),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  nameField,
                  const SizedBox(height: 14),
                  handleField,
                ],
              );
            },
          ),
          const SizedBox(height: 6),
          Text(
            _userIdStatusMessage ??
                'Your unique @handle identifies you for video calls and messaging.',
            style: TextStyle(
              fontSize: 12,
              color: _userIdStatusMessage == null
                  ? _mutedInk
                  : (_isUserIdAvailable == true ? _successInk : _errorInk),
            ),
          ),
          const SizedBox(height: 14),
          _buildFieldLabel('Email address'),
          TextFormField(
            controller: _regEmailController,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            decoration: _inputDecoration(
              hintText: 'aarav@domain.com',
              prefixIcon: Icons.mail_outline_rounded,
            ),
            validator: (value) {
              final email = (value ?? '').trim();
              if (email.isEmpty || !email.contains('@') || !email.contains('.')) {
                return 'Enter a valid email address.';
              }
              return null;
            },
          ),
          const SizedBox(height: 14),
          _buildFieldLabel('Password'),
          TextFormField(
            controller: _regPasswordController,
            obscureText: _obscureRegPassword,
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
            decoration: _inputDecoration(
              hintText: 'Minimum 8 characters',
              prefixIcon: Icons.lock_outline_rounded,
              suffixIcon: IconButton(
                tooltip: _obscureRegPassword
                    ? 'Show password'
                    : 'Hide password',
                onPressed: () => setState(
                  () => _obscureRegPassword = !_obscureRegPassword,
                ),
                icon: Icon(
                  _obscureRegPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                  color: _outlineInk,
                ),
              ),
            ),
            validator: (value) {
              if ((value ?? '').length < 6) {
                return 'Password must be at least 6 characters.';
              }
              return null;
            },
          ),
          const SizedBox(height: 8),
          Row(
            children: List.generate(4, (index) {
              final filled = index < score;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: index == 3 ? 0 : 6),
                  child: Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: filled ? strengthColor : _borderSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              if (score >= 3)
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: Icon(
                    Icons.check_circle_outline_rounded,
                    size: 14,
                    color: strengthColor,
                  ),
                ),
              Expanded(
                child: Text(
                  strengthText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: strengthColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildFieldLabel('Confirm password'),
          TextFormField(
            controller: _regConfirmPasswordController,
            obscureText: _obscureRegConfirmPassword,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _continueRegistrationStep1(),
            decoration: _inputDecoration(
              hintText: 'Re-enter your password',
              prefixIcon: Icons.lock_outline_rounded,
              suffixIcon: IconButton(
                tooltip: _obscureRegConfirmPassword
                    ? 'Show password'
                    : 'Hide password',
                onPressed: () => setState(
                  () => _obscureRegConfirmPassword = !_obscureRegConfirmPassword,
                ),
                icon: Icon(
                  _obscureRegConfirmPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                  color: _outlineInk,
                ),
              ),
            ),
            validator: (value) {
              if (value != _regPasswordController.text) {
                return 'Passwords do not match.';
              }
              return null;
            },
          ),
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: _isLoading ? null : _continueRegistrationStep1,
            style: _primaryButtonStyle(),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    'Continue to Profile',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: 8),
                Icon(Icons.arrow_forward_rounded, size: 18),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Already have an account? ',
                style: TextStyle(fontSize: 13.5, color: _mutedInk),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: _isLoading ? null : () => _switchView(_AuthView.signIn),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Text(
                    'Sign In',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: _primaryBlue,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRegisterStep2View() {
    final handlePreview = _userIdController.text.trim().toLowerCase();
    return Form(
      key: _regStep2FormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildBackLink(
            label: 'Back to account details',
            onPressed: _isLoading
                ? null
                : () => _switchView(_AuthView.registerStep1),
          ),
          const SizedBox(height: 4),
          const Text(
            'Profile & preferences',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: _navyInk,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Personalize your communication experience on SignTalk.',
            style: TextStyle(fontSize: 14.5, color: _mutedInk),
          ),
          const SizedBox(height: 16),
          _buildStepHeader(step: 2, stepLabel: 'Profile & preferences'),
          const SizedBox(height: 18),
          _buildBanners(),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _borderSoft),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: _leftPanelBg,
                  child: Text(
                    _nameController.text.trim().isNotEmpty
                        ? _nameController.text.trim()[0].toUpperCase()
                        : 'S',
                    style: const TextStyle(
                      color: _primaryBlue,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _nameController.text.trim(),
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: _navyInk,
                        ),
                      ),
                      Text(
                        '@$handlePreview • ${_regEmailController.text.trim()}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: _mutedInk,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _buildFieldLabel('Person status'),
          DropdownButtonFormField<String>(
            initialValue: _selectedPersonStatus,
            isExpanded: true,
            decoration: _inputDecoration(
              hintText: 'Select status',
              prefixIcon: Icons.accessibility_new_rounded,
            ),
            items: _personStatuses
                .map(
                  (status) => DropdownMenuItem<String>(
                    value: status,
                    child: Text(status, style: const TextStyle(fontSize: 15)),
                  ),
                )
                .toList(),
            onChanged: _isLoading
                ? null
                : (value) {
                    if (value != null) {
                      setState(() => _selectedPersonStatus = value);
                    }
                  },
          ),
          const SizedBox(height: 8),
          const Text(
            'Visible on your profile so conversation partners know your preferred way to connect.',
            style: TextStyle(fontSize: 12.5, color: _mutedInk, height: 1.4),
          ),
          const SizedBox(height: 22),
          ElevatedButton(
            onPressed: _isLoading ? null : _submitRegistration,
            style: _primaryButtonStyle(),
            child: _isLoading
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: _surfaceWhite,
                    ),
                  )
                : const Text('Create Account'),
          ),
          const SizedBox(height: 16),
          _buildDivider('or register faster'),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: _isLoading ? null : _handleGoogleAuth,
            style: _outlinedButtonStyle(),
            icon: const GoogleLogo(size: 20),
            label: const Text('Register with Google'),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Already have an account? ',
                style: TextStyle(fontSize: 13.5, color: _mutedInk),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: _isLoading ? null : () => _switchView(_AuthView.signIn),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Text(
                    'Sign In',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: _primaryBlue,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPhoneEntryView({required bool isDesktop}) {
    return Form(
      key: _phoneEntryFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isDesktop) ...[
            _buildBackLink(
              label: 'Back to Sign In',
              onPressed: _isLoading
                  ? null
                  : () => _switchView(_AuthView.signIn),
            ),
            const SizedBox(height: 8),
          ],
          const Text(
            'Sign in with phone',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: _navyInk,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Enter your mobile number to receive a one-time verification code via SMS.',
            style: TextStyle(fontSize: 14.5, color: _mutedInk, height: 1.45),
          ),
          const SizedBox(height: 22),
          _buildBanners(),
          _buildFieldLabel('Phone number'),
          LayoutBuilder(
            builder: (context, phoneConstraints) {
              final narrowPhone = phoneConstraints.maxWidth < 340;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: narrowPhone ? 104 : 118,
                    child: DropdownButtonFormField<_DialCountry>(
                      initialValue: _selectedCountry,
                      isExpanded: true,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: _surfaceWhite,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 14,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: _borderColor),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: _borderColor),
                        ),
                      ),
                      items: _dialCountries
                          .map(
                            (country) => DropdownMenuItem<_DialCountry>(
                              value: country,
                              child: Text(
                                country.label,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: _navyInk,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: _isLoading
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _selectedCountry = value);
                              }
                            },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextFormField(
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      textInputAction: TextInputAction.done,
                      autofillHints: const [AutofillHints.telephoneNumber],
                      onFieldSubmitted: (_) =>
                          _isLoading ? null : _sendPhoneOtp(),
                      decoration: _inputDecoration(hintText: '98765 43210'),
                      validator: (value) {
                        final full = _fullPhoneInput();
                        final normalized = CloudDatabase.normalizePhone(full);
                        if (!normalized.startsWith('+') ||
                            normalized.length < 8) {
                          return 'Enter a valid mobile number.';
                        }
                        return null;
                      },
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          const Text(
            'Enter your 10-digit mobile number. Standard SMS rates may apply.',
            style: TextStyle(fontSize: 12.5, color: _mutedInk),
          ),
          const SizedBox(height: 22),
          ElevatedButton(
            onPressed: _isLoading ? null : () => _sendPhoneOtp(),
            style: _primaryButtonStyle(),
            child: _isLoading
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: _surfaceWhite,
                    ),
                  )
                : const Text('Send OTP'),
          ),
          const SizedBox(height: 20),
          const Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Icon(Icons.lock_outline_rounded, size: 14, color: _outlineInk),
              Text(
                'Protected by Firebase Authentication',
                style: TextStyle(fontSize: 12.5, color: _outlineInk),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPhoneOtpView({required bool isDesktop}) {
    final targetDisplay =
        _sentPhoneFormatted ?? _formatPhoneForDisplay(_fullPhoneInput());
    final digits = _otpController.text.replaceAll(RegExp(r'\D'), '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isDesktop) ...[
          _buildBackLink(
            label: 'Change phone number',
            onPressed: _isLoading
                ? null
                : () {
                    _resendTimer?.cancel();
                    _switchView(_AuthView.phoneEntry);
                  },
          ),
          const SizedBox(height: 8),
        ],
        const Text(
          'Verify your phone',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            color: _navyInk,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Enter the 6-digit code sent via SMS to $targetDisplay.',
          style: const TextStyle(fontSize: 14.5, color: _mutedInk, height: 1.45),
        ),
        const SizedBox(height: 22),
        _buildBanners(),
        _buildFieldLabel('Verification code'),
        LayoutBuilder(
          builder: (context, otpConstraints) {
            final gap = otpConstraints.maxWidth < 310 ? 6.0 : 8.0;
            final totalGap = gap * 5;
            final boxWidth = ((otpConstraints.maxWidth - totalGap) / 6).clamp(
              34.0,
              58.0,
            );
            return Stack(
              alignment: Alignment.center,
              children: [
                IgnorePointer(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: List.generate(6, (index) {
                      final hasChar = index < digits.length;
                      final isActive =
                          _otpFocusNode.hasFocus &&
                          (index == digits.length ||
                              (digits.length == 6 && index == 5));
                      return Container(
                        width: boxWidth,
                        height: 54,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isActive ? _leftPanelBg : _surfaceSubtle,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isActive
                                ? _primaryBlue
                                : (hasChar ? _outlineInk : _borderColor),
                            width: isActive ? 2 : 1.2,
                          ),
                        ),
                        child: Text(
                          hasChar ? digits[index] : '•',
                          style: TextStyle(
                            fontSize: hasChar ? 21 : 18,
                            fontWeight: hasChar
                                ? FontWeight.w700
                                : FontWeight.w500,
                            fontFamily: 'monospace',
                            color: hasChar ? _navyInk : const Color(0xFF94A3B8),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                Positioned.fill(
                  child: TextField(
                    key: const Key('otp_code_input'),
                    controller: _otpController,
                    focusNode: _otpFocusNode,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    autofillHints: const [AutofillHints.oneTimeCode],
                    maxLength: 6,
                    showCursor: false,
                    enableInteractiveSelection: false,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    style: const TextStyle(
                      color: Colors.transparent,
                      fontSize: 20,
                    ),
                    cursorColor: Colors.transparent,
                    decoration: const InputDecoration(
                      counterText: '',
                      border: InputBorder.none,
                      filled: false,
                      contentPadding: EdgeInsets.zero,
                    ),
                    onChanged: (_) => setState(() {}),
                    onTap: () => setState(() {}),
                    onSubmitted: (_) => _isLoading ? null : _verifyPhoneOtp(),
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 22),
        ElevatedButton(
          onPressed: _isLoading ? null : _verifyPhoneOtp,
          style: _primaryButtonStyle(),
          child: _isLoading
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: _surfaceWhite,
                  ),
                )
              : const Text('Verify and Continue'),
        ),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              const Text(
                "Didn't receive the code?",
                style: TextStyle(fontSize: 13.5, color: _mutedInk),
              ),
              if (_resendSeconds > 0)
                Text(
                  'Resend OTP in 0:${_resendSeconds.toString().padLeft(2, '0')}',
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: _outlineInk,
                  ),
                )
              else
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap:
                      _isLoading ? null : () => _sendPhoneOtp(isResend: true),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                    child: Text(
                      'Resend OTP',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _primaryBlue,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPhoneProfileView() {
    return Form(
      key: _phoneProfileFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Complete your profile',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: _navyInk,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Your phone number is verified. Set your name and @handle to finish.',
            style: TextStyle(fontSize: 14.5, color: _mutedInk, height: 1.45),
          ),
          const SizedBox(height: 20),
          _buildBanners(),
          _buildFieldLabel('Full name'),
          TextFormField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            decoration: _inputDecoration(hintText: 'Aarav Sharma'),
            validator: (value) {
              if ((value ?? '').trim().isEmpty) {
                return 'Please enter your full name.';
              }
              return null;
            },
          ),
          const SizedBox(height: 14),
          _buildFieldLabel('Username'),
          TextFormField(
            controller: _userIdController,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            onChanged: _onUserIdChanged,
            decoration: _inputDecoration(
              hintText: 'aarav_isl',
              prefixText: '@ ',
            ),
            validator: (value) {
              final cleaned = (value ?? '').trim().toLowerCase();
              if (!RegExp(r'^[a-z0-9_.]{3,32}$').hasMatch(cleaned)) {
                return 'Use 3-32 characters (a-z, 0-9, _, .).';
              }
              return null;
            },
          ),
          if (_userIdStatusMessage != null) ...[
            const SizedBox(height: 5),
            Text(
              _userIdStatusMessage!,
              style: TextStyle(
                fontSize: 12,
                color: _isUserIdAvailable == true ? _successInk : _errorInk,
              ),
            ),
          ],
          const SizedBox(height: 14),
          _buildFieldLabel('Person status'),
          DropdownButtonFormField<String>(
            initialValue: _selectedPersonStatus,
            isExpanded: true,
            decoration: _inputDecoration(
              hintText: 'Select status',
              prefixIcon: Icons.accessibility_new_rounded,
            ),
            items: _personStatuses
                .map(
                  (status) => DropdownMenuItem<String>(
                    value: status,
                    child: Text(status, style: const TextStyle(fontSize: 15)),
                  ),
                )
                .toList(),
            onChanged: _isLoading
                ? null
                : (value) {
                    if (value != null) {
                      setState(() => _selectedPersonStatus = value);
                    }
                  },
          ),
          const SizedBox(height: 22),
          ElevatedButton(
            onPressed: _isLoading ? null : _finishPhoneProfile,
            style: _primaryButtonStyle(),
            child: _isLoading
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: _surfaceWhite,
                    ),
                  )
                : const Text('Save and Continue'),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: _isLoading ? null : () => _switchView(_AuthView.signIn),
            child: const Text('Cancel and return to Sign In'),
          ),
        ],
      ),
    );
  }

  Widget _buildForgotPasswordView({required bool isDesktop}) {
    return Form(
      key: _resetFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isDesktop) ...[
            _buildBackLink(
              label: 'Back to Sign In',
              onPressed: _isLoading
                  ? null
                  : () => _switchView(_AuthView.signIn),
            ),
            const SizedBox(height: 8),
          ],
          const Text(
            'Reset your password',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: _navyInk,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Enter the email address associated with your SignTalk account and we will send a reset link.',
            style: TextStyle(fontSize: 14.5, color: _mutedInk, height: 1.45),
          ),
          const SizedBox(height: 22),
          _buildFieldLabel('Email address'),
          TextFormField(
            controller: _resetEmailController,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _isLoading ? null : _sendPasswordReset(),
            decoration: _inputDecoration(
              hintText: 'aarav@domain.com',
              prefixIcon: Icons.mail_outline_rounded,
            ),
            validator: (value) {
              final email = (value ?? '').trim();
              if (email.isEmpty || !email.contains('@') || !email.contains('.')) {
                return 'Enter a valid email address.';
              }
              return null;
            },
          ),
          if (_infoMessage != null || _errorMessage != null) ...[
            const SizedBox(height: 16),
            _buildBanners(),
          ] else
            const SizedBox(height: 20),
          ElevatedButton(
            onPressed: _isLoading ? null : _sendPasswordReset,
            style: _primaryButtonStyle(),
            child: _isLoading
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: _surfaceWhite,
                    ),
                  )
                : const Text('Send Reset Link'),
          ),
        ],
      ),
    );
  }
}
