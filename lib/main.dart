import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'admin_APP/services/admin_api_client.dart';

import 'admin_APP/screens/login_page.dart';
import 'admin_APP/viewModels/emergency_viewmodel.dart';
import 'admin_APP/viewModels/weather_viewmodel.dart'; // 新增

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final navigator = GlobalKey<NavigatorState>();
  bool previouslySignedIn = false;
  @override
  void initState() {
    super.initState();
    AdminSession.instance.addListener(sessionChanged);
  }

  void sessionChanged() {
    final signed = AdminSession.instance.signedIn;
    if (previouslySignedIn && !signed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted)
          navigator.currentState?.pushAndRemoveUntil(
              MaterialPageRoute(builder: (_) => const LoginPage()),
              (_) => false);
      });
    }
    previouslySignedIn = signed;
  }

  @override
  void dispose() {
    AdminSession.instance.removeListener(sessionChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => EmergencyViewModel()),

        ChangeNotifierProvider(create: (_) => WeatherViewModel()), // 新增
      ],
      child: MaterialApp(
        navigatorKey: navigator,
        title: 'Flutter Disaster App',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          scaffoldBackgroundColor: const Color(0xFFF4F7FB),
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF1E3A5F),
          ),
          useMaterial3: true,
        ),
        // 全站文字統一放大 10%，讓管理員閱讀更清楚
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.1),
          ),
          child: child!,
        ),
        home: const LoginPage(),
      ),
    );
  }
}
