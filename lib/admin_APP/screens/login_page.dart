import '../../core/api_config.dart';
import '../services/admin_api_client.dart';
import 'package:flutter/material.dart';
import 'dashboard_page.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  bool _obscurePassword = true;
  bool _isLoading = false;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    final email = _usernameController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      _showSnack('請輸入管理員 Email 與密碼', isError: true);
      return;
    }
    setState(() => _isLoading = true);
    try {
      await AdminSession.instance.login(email, password);
      if (!mounted) return;
      Navigator.pushReplacement(
          context, MaterialPageRoute(builder: (_) => const DashboardPage()));
    } catch (e) {
      if (mounted) _showSnack(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String msg, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: isError ? kRed : kGreen,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      duration: const Duration(seconds: 3),
      content: Text(msg,
          style: const TextStyle(
              color: Colors.white, fontWeight: FontWeight.bold)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kSidebarBg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _logo(),
                const SizedBox(height: 28),
                if (AdminSession.instance.authNotice != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(AdminSession.instance.authNotice!,
                          style: const TextStyle(color: Colors.amber))),
                _buildLoginCard(),
                const SizedBox(height: 20),
                const Text('帳號由各地區／社區統一發放，如需帳號請洽系統管理單位',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kSidebarTextSub, fontSize: 13)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Logo（與指揮中心側邊欄相同樣式，置中）────────────────
  Widget _logo() => Column(children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
              color: Colors.white.withOpacity(.15),
              borderRadius: BorderRadius.circular(16)),
          child:
              const Icon(Icons.shield_outlined, color: Colors.white, size: 30),
        ),
        const SizedBox(height: 14),
        const Text('互CARES',
            style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('社區緊急災難管理系統',
            style: TextStyle(
                color: kSidebarTextSub, fontSize: 13, letterSpacing: 1.6)),
      ]);

  // ── 登入卡片（與指揮中心白色卡片相同）────────────────────
  Widget _buildLoginCard() {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
      decoration: BoxDecoration(
        color: kCardBg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
              ApiConfig.staging
                  ? 'Staging 合成測試登入'
                  : ApiConfig.liveReadonly
                      ? '正式 Firebase 唯讀登入'
                      : '管理員登入',
              style: TextStyle(
                  color: kTextMain, fontSize: 24, fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          const Text('ADMIN LOGIN',
              style:
                  TextStyle(color: kTextSub, fontSize: 13, letterSpacing: 1.3)),
          const SizedBox(height: 24),
          _label('帳號'),
          _input(
            controller: _usernameController,
            hint: '請輸入帳號',
            icon: Icons.person_outline_rounded,
          ),
          const SizedBox(height: 16),
          _label('密碼'),
          _input(
            controller: _passwordController,
            hint: '請輸入密碼',
            icon: Icons.lock_outline_rounded,
            obscure: _obscurePassword,
            onSubmitted: (_) {
              if (!_isLoading) _handleLogin();
            },
            suffixIcon: IconButton(
              icon: Icon(
                _obscurePassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                color: kTextSub,
                size: 18,
              ),
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: ElevatedButton(
              onPressed: _isLoading ? null : _handleLogin,
              style: ElevatedButton.styleFrom(
                elevation: 0,
                backgroundColor: kBlue,
                foregroundColor: Colors.white,
                disabledBackgroundColor: kBlue.withOpacity(.5),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              child: _isLoading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2))
                  : const Text('登入',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: const TextStyle(
                color: kTextMain, fontSize: 14, fontWeight: FontWeight.w600)),
      );

  Widget _input({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffixIcon,
    ValueChanged<String>? onSubmitted,
  }) {
    OutlineInputBorder border(Color c) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c),
        );
    return TextField(
      controller: controller,
      obscureText: obscure,
      onSubmitted: onSubmitted,
      style: const TextStyle(color: kTextMain, fontSize: 15),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: kTextSub, fontSize: 15),
        prefixIcon: Icon(icon, color: kTextSub, size: 18),
        suffixIcon: suffixIcon,
        filled: true,
        fillColor: kCardBg2,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        enabledBorder: border(kBorder),
        focusedBorder: border(kBlue),
      ),
    );
  }
}
