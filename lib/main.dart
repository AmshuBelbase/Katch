import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:home_widget/home_widget.dart';
import 'package:workmanager/workmanager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'firebase_options.dart';
import 'utils/widget_sync_helper.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:alarm/alarm.dart' hide NotificationSettings;
import 'package:alarm/utils/alarm_set.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'screens/auth_screen.dart';
import 'screens/splash_screen.dart';
import 'providers/api_provider.dart';
import 'providers/theme_provider.dart';
import 'theme.dart';
import 'screens/add_screen.dart';
import 'screens/memories_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/reminders_screen.dart';
import 'screens/transactions_screen.dart';
import 'screens/alarm_ring_screen.dart';
import 'screens/terms_and_conditions_screen.dart';
import 'services/alarm_permissions_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:showcaseview/showcaseview.dart';
import 'tutorial_keys.dart';
import 'services/audit_service.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  print("Handling a background message: ${message.messageId}");
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final remindersJson = prefs.getString('saved_reminders') ?? '[]';
      final List<dynamic> reminders = json.decode(remindersJson);

      final txJson = prefs.getString('saved_transactions') ?? '[]';
      final List<dynamic> transactions = json.decode(txJson);

      await WidgetSyncHelper.syncWidgets(reminders, transactions);
    } catch (e) {
      print("Background widget sync error: $e");
    }
    return Future.value(true);
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Alarm package
  await Alarm.init();

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

  Workmanager().initialize(callbackDispatcher, isInDebugMode: false);
  Workmanager().registerPeriodicTask(
    "widget-sync-task",
    "widgetSync",
    frequency: const Duration(minutes: 15),
  );

  await Supabase.initialize(
    url: 'https://kbupfvxvouitjxvnahib.supabase.co',
    anonKey: 'sb_publishable_quJjzs1OVa9vrotBfkwQ9Q_UPepLczW',
  );

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ApiProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: const VoiceMemoryApp(),
    ),
  );
}

class AuthWrapper extends StatefulWidget {
  const AuthWrapper({super.key});

  @override
  State<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends State<AuthWrapper> {
  @override
  void initState() {
    super.initState();
    Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (mounted) {
        if (data.event == AuthChangeEvent.signedIn ||
            data.event == AuthChangeEvent.initialSession) {
          final session = Supabase.instance.client.auth.currentSession;
          if (session != null) {
            final api = Provider.of<ApiProvider>(context, listen: false);
            api.fetchMemories();
            api.fetchReminders();
            api.fetchTransactions();
            api.fetchNotifications();
            api.fetchChatStatus();
            api.fetchUserRole();
            AuditService().logAppLaunch();
          }
        }
        setState(() {});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final session = Supabase.instance.client.auth.currentSession;
    if (session == null) {
      return const AuthScreen();
    }
    if (!TermsAndConditionsScreen.isAccepted(session.user)) {
      return TermsAndConditionsScreen(
        requireAcceptance: true,
        onAccepted: () {
          if (mounted) setState(() {});
        },
      );
    }
    return ShowCaseWidget(
      onFinish: () async {
        if (mounted)
          Provider.of<ApiProvider>(
            context,
            listen: false,
          ).setTutorialActive(false);
        final packageInfo = await PackageInfo.fromPlatform();
        await Supabase.instance.client.auth.updateUser(
          UserAttributes(data: {'last_seen_app_version': packageInfo.version}),
        );
      },
      builder: (context) => DashboardShell(key: TutorialKeys.dashboardShellKey),
    );
  }
}

class VoiceMemoryApp extends StatelessWidget {
  const VoiceMemoryApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<ThemeProvider>(
      builder: (context, themeProvider, child) {
        return MaterialApp(
          title: 'Katch',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: themeProvider.themeMode,
          home: const SplashScreen(),
        );
      },
    );
  }
}

class DashboardShell extends StatefulWidget {
  const DashboardShell({super.key});

  @override
  State<DashboardShell> createState() => DashboardShellState();
}

class DashboardShellState extends State<DashboardShell>
    with WidgetsBindingObserver {
  int _currentIndex = 0;
  bool _isTutorialTransitioning = false;
  StreamSubscription<AlarmSet>? _alarmRingingSub;
  int? _activeAlarmScreenId;
  VoidCallback? _refreshAlarmPermDialog;

  @override
  void dispose() {
    _refreshAlarmPermDialog = null;
    _alarmRingingSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Sync alarms and data when app comes to foreground
      final api = Provider.of<ApiProvider>(context, listen: false);
      api.fetchReminders();
      api.fetchMemories();
      api.fetchTransactions();
      api.fetchNotifications();
      _refreshAlarmPermDialog?.call();
    }
  }

  String _getScreenName(int index) {
    switch (index) {
      case 0:
        return 'Add';
      case 1:
        return 'Notes';
      case 2:
        return 'AI Chat';
      case 3:
        return 'Reminders';
      case 4:
        return 'Finance';
      default:
        return 'Unknown';
    }
  }

  void switchTab(int index) {
    if (_currentIndex != index) {
      AuditService().logScreenSwitch(
        _getScreenName(_currentIndex),
        _getScreenName(index),
      );
    }
    setState(() => _currentIndex = index);
  }

  void continueTutorialToNotes() {
    setState(() => _isTutorialTransitioning = true);
    switchTab(1);
    Future.delayed(
      const Duration(milliseconds: 500),
      _startNotesTutorialWhenReady,
    );
  }

  void _startNotesTutorialWhenReady() {
    if (!mounted) return;
    final api = Provider.of<ApiProvider>(context, listen: false);
    if (api.isLoading) {
      Future.delayed(
        const Duration(milliseconds: 500),
        _startNotesTutorialWhenReady,
      );
    } else {
      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) {
          setState(() => _isTutorialTransitioning = false);
          ShowCaseWidget.of(context).startShowCase([
            TutorialKeys.noteTimeFilterKey,
            TutorialKeys.noteTypeFilterKey,
            TutorialKeys.noteCardKey,
            TutorialKeys.noteChartKey,
          ]);
        }
      });
    }
  }

  void continueTutorialToChat() {
    setState(() => _isTutorialTransitioning = true);
    switchTab(2);
    Future.delayed(
      const Duration(milliseconds: 500),
      _startChatTutorialWhenReady,
    );
  }

  void _startChatTutorialWhenReady() {
    if (!mounted) return;
    final api = Provider.of<ApiProvider>(context, listen: false);
    if (api.isLoading) {
      Future.delayed(
        const Duration(milliseconds: 500),
        _startChatTutorialWhenReady,
      );
    } else {
      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) {
          setState(() => _isTutorialTransitioning = false);
          ShowCaseWidget.of(context).startShowCase([
            TutorialKeys.chatLimitKey,
            TutorialKeys.chatPromptsKey,
            TutorialKeys.chatInputKey,
          ]);
        }
      });
    }
  }

  void continueTutorialToReminders() {
    setState(() => _isTutorialTransitioning = true);
    switchTab(3);
    Future.delayed(
      const Duration(milliseconds: 500),
      _startRemindersTutorialWhenReady,
    );
  }

  void _startRemindersTutorialWhenReady() {
    if (!mounted) return;
    final api = Provider.of<ApiProvider>(context, listen: false);
    if (api.isLoading) {
      Future.delayed(
        const Duration(milliseconds: 500),
        _startRemindersTutorialWhenReady,
      );
    } else {
      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) {
          setState(() => _isTutorialTransitioning = false);
          ShowCaseWidget.of(context).startShowCase([
            TutorialKeys.reminderTabsKey,
            TutorialKeys.reminderCardKey,
            TutorialKeys.reminderCheckboxKey,
            TutorialKeys.reminderAlarmIconKey,
          ]);
        }
      });
    }
  }

  void continueTutorialToFinance() {
    setState(() => _isTutorialTransitioning = true);
    switchTab(4);
    Future.delayed(
      const Duration(milliseconds: 500),
      _startFinanceTutorialWhenReady,
    );
  }

  void _startFinanceTutorialWhenReady() {
    if (!mounted) return;
    final api = Provider.of<ApiProvider>(context, listen: false);
    if (api.isLoading) {
      Future.delayed(
        const Duration(milliseconds: 500),
        _startFinanceTutorialWhenReady,
      );
    } else {
      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) {
          setState(() => _isTutorialTransitioning = false);
          ShowCaseWidget.of(context).startShowCase([
            TutorialKeys.financeCategoryFilterKey,
            TutorialKeys.financeCardKey,
            TutorialKeys.financeChartToggleKey,
            TutorialKeys.financeAddKey,
            TutorialKeys.financeTransactionDeleteKey,
            TutorialKeys.financeSplitwiseTabKey,
            TutorialKeys.splitwiseBalanceKey,
            TutorialKeys.splitwiseChartKey,
            TutorialKeys.splitwiseNoteKey,
          ]);
        }
      });
    }
  }

  final GlobalKey _addKey = GlobalKey();
  final GlobalKey _notesKey = GlobalKey();
  final GlobalKey _chatKey = GlobalKey();
  final GlobalKey _remindersKey = GlobalKey();
  final GlobalKey _financeKey = GlobalKey();

  void _navigateFromMessage(RemoteMessage message) {
    _navigateFromMessageData(message.data);
  }

  void _navigateFromMessageData(Map<String, dynamic> data) {
    if (!mounted) return;
    final screen = data['screen'] ?? data['target_screen'];
    if (screen == 'reminders') {
      setState(() => _currentIndex = 3);
    } else if (screen == 'notes' || screen == 'memories') {
      setState(() => _currentIndex = 1);
    } else if (screen == 'chat') {
      setState(() => _currentIndex = 2);
    } else if (screen == 'finance' || screen == 'transactions' || screen == 'splitwise') {
      setState(() => _currentIndex = 4);
    } else if (screen == 'daily_drop') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showDialog(
          context: context,
          builder: (context) => Dialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  colors: [Colors.deepPurple.shade50, Colors.white],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.wb_sunny,
                    color: Colors.orangeAccent,
                    size: 48,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    data['title']?.toString() ?? 'Daily Drop',
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.deepPurple,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    data['content']?.toString() ?? 'Your day is ready!',
                    style: const TextStyle(
                      fontSize: 16,
                      height: 1.5,
                      color: Colors.black87,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(context),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 12,
                      ),
                    ),
                    child: const Text(
                      "Let's Go!",
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setupFCM();
    _setupAlarmListener();
    _checkOnboarding();

    HomeWidget.setAppGroupId('group.com.katch.widget');
    HomeWidget.widgetClicked.listen((Uri? uri) => _loadFromWidget(uri));
    HomeWidget.initiallyLaunchedFromHomeWidget().then(_loadFromWidget);
  }

  void _loadFromWidget(Uri? uri) {
    if (uri != null) {
      if (uri.host == 'action') {
        if (uri.path == '/record') {
          setState(() => _currentIndex = 0);
        } else if (uri.path == '/reminders') {
          setState(() => _currentIndex = 3);
        } else if (uri.path == '/finance') {
          setState(() => _currentIndex = 4);
        } else if (uri.path == '/splitwise') {
          setState(() => _currentIndex = 4);
        }
      }
    }
  }

  bool _isVersionGreater(String v1, String v2) {
    List<int> p1 = v1.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    List<int> p2 = v2.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (int i = 0; i < 3; i++) {
      int p1Val = i < p1.length ? p1[i] : 0;
      int p2Val = i < p2.length ? p2[i] : 0;
      if (p1Val > p2Val) return true;
      if (p1Val < p2Val) return false;
    }
    return false;
  }

  Future<void> _checkOnboarding() async {
    final user = Supabase.instance.client.auth.currentUser;
    final metadata = user?.userMetadata ?? {};
    final hasSeenInitial = metadata['has_seen_initial_onboarding'] ?? false;
    final lastSeenVersion = metadata['last_seen_app_version'] ?? '0.0.0';

    final packageInfo = await PackageInfo.fromPlatform();
    final currentVersion = packageInfo.version;

    if (!hasSeenInitial) {
      Future.delayed(const Duration(milliseconds: 600), () {
        if (mounted) {
          ShowCaseWidget.of(
            context,
          ).startShowCase([TutorialKeys.addMicKey, TutorialKeys.addTextKey]);
        }
      });
    } else if (_isVersionGreater(currentVersion, lastSeenVersion)) {
      if (_isVersionGreater("1.1.2", lastSeenVersion)) {
        Future.delayed(const Duration(milliseconds: 600), () {
          if (mounted) {
            // ShowCaseWidget.of(context).startShowCase([_financeKey]); // Temporarily disabled
          }
        });
      } else {
        Supabase.instance.client.auth.updateUser(
          UserAttributes(data: {'last_seen_app_version': currentVersion}),
        );
      }
    }
  }

  void _openAlarmRingScreen(AlarmSettings alarmSettings) {
    if (!mounted) return;
    if (_activeAlarmScreenId == alarmSettings.id) return;
    _activeAlarmScreenId = alarmSettings.id;
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => AlarmRingScreen(alarmSettings: alarmSettings),
          ),
        )
        .whenComplete(() {
          if (_activeAlarmScreenId == alarmSettings.id) {
            _activeAlarmScreenId = null;
          }
        });
  }

  bool _hasPromptedAlarmPerm = false;

  void _setupAlarmListener() {
    _alarmRingingSub?.cancel();
    _alarmRingingSub = Alarm.ringing.listen((alarmSet) {
      if (!mounted) return;
      if (alarmSet.alarms.isEmpty) {
        _activeAlarmScreenId = null;
        return;
      }
      final currentAlarm = alarmSet.alarms.first;
      print("Alarm ringing: ${currentAlarm.id}");
      final appState = WidgetsBinding.instance.lifecycleState;
      final isForeground = appState == AppLifecycleState.resumed;
      if (!isForeground) {
        // App is backgrounded or phone is in another app: try launching the native
        // AlarmRingActivity directly (works over other apps if overlay permission is granted,
        // and Android also opens it via ACTION_RING full-screen intent when locked).
        AlarmPermissionsService.canDrawOverlays().then((canOverlay) {
          if (canOverlay) {
            AlarmPermissionsService.launchAlarmRingActivity(currentAlarm);
          }
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _openAlarmRingScreen(currentAlarm);
      });
    });

    _checkFullScreenAlarmPermission();
  }

  Future<void> _checkFullScreenAlarmPermission() async {
    if (_hasPromptedAlarmPerm) return;
    _hasPromptedAlarmPerm = true;
    final fullScreen = await AlarmPermissionsService.canUseFullScreenIntent();
    if (fullScreen || !mounted) return;

    final prefs = await SharedPreferences.getInstance();
    final dismissedAt = prefs.getInt('alarm_perms_prompt_dismissed_at') ?? 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // Re-prompt at most once per day if dismissed while Full-Screen Alarms is still off
    if (nowMs - dismissedAt < const Duration(hours: 24).inMilliseconds) return;

    bool fsAllowed = fullScreen;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: true,
        builder: (dialogCtx) {
          return StatefulBuilder(
            builder: (ctx, setDialogState) {
              _refreshAlarmPermDialog = () async {
                final newFs = await AlarmPermissionsService.canUseFullScreenIntent();
                if (!dialogCtx.mounted) return;
                setDialogState(() {
                  fsAllowed = newFs;
                });
              };

              return AlertDialog(
                title: Row(
                  children: [
                    Icon(
                      fsAllowed ? Icons.check_circle_rounded : Icons.alarm_on_rounded,
                      color: fsAllowed ? AppTheme.success : AppTheme.warning,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('Enable Full-Screen Alarms')),
                  ],
                ),
                content: Text(
                  fsAllowed
                      ? 'Full-Screen Alarms is enabled! Alarms will now wake your locked screen with Stop & Snooze buttons.'
                      : 'Turn on "Full-screen notifications" so Katch alarms wake your locked screen and show Stop & Snooze buttons right away.\n\n'
                        'You can also find optional overlay and battery settings under Settings → Alarms & Lock Screen.',
                  style: const TextStyle(fontSize: 13.5),
                ),
                actions: [
                  if (!fsAllowed)
                    TextButton(
                      onPressed: () async {
                        await prefs.setInt('alarm_perms_prompt_dismissed_at', nowMs);
                        if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                      },
                      child: const Text('Later'),
                    ),
                  ElevatedButton(
                    onPressed: () {
                      if (fsAllowed) {
                        Navigator.pop(dialogCtx);
                      } else {
                        AlarmPermissionsService.openFullScreenIntentSettings();
                      }
                    },
                    child: Text(fsAllowed ? 'Done' : 'Enable'),
                  ),
                ],
              );
            },
          );
        },
      ).whenComplete(() {
        _refreshAlarmPermDialog = null;
      });
    });
  }

  Widget _buildActiveAlarmBanner(BuildContext context) {
    return StreamBuilder<AlarmSet>(
      stream: Alarm.ringing,
      initialData: Alarm.ringing.valueOrNull ?? AlarmSet.empty(),
      builder: (context, snapshot) {
        final alarms = snapshot.data?.alarms ?? const <AlarmSettings>[];
        if (alarms.isEmpty) return const SizedBox.shrink();
        final active = alarms.first;
        final label = active.notificationSettings.body.isNotEmpty
            ? active.notificationSettings.body
            : 'Alarm ringing';
        return Material(
          color: AppTheme.error,
          child: SafeArea(
            bottom: false,
            child: InkWell(
              onTap: () => _openAlarmRingScreen(active),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    const Icon(Icons.alarm_on_rounded, color: Colors.white, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Alarm Ringing · Tap to open',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: () async {
                        await Alarm.stop(active.id);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: AppTheme.error,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.stop_rounded, size: 18),
                      label: const Text(
                        'Stop',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _setupFCM() async {
    // Request permission (iOS + Android 13+)
    FirebaseMessaging messaging = FirebaseMessaging.instance;
    NotificationSettings settings = await messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    // Ensure foreground push notifications are displayed on iOS too
    await messaging.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );

    // Initialize local notifications plugin (required before show() on Android/iOS)
    final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
        FlutterLocalNotificationsPlugin();

    const InitializationSettings initSettings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
    );

    await flutterLocalNotificationsPlugin.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final payload = response.payload;
        if (payload != null && payload.isNotEmpty) {
          try {
            final decoded = jsonDecode(payload);
            if (decoded is Map<String, dynamic>) {
              _navigateFromMessageData(decoded);
            }
          } catch (e) {
            debugPrint('Failed to decode notification payload: $e');
          }
        }
      },
    );

    // Create Notification Channels for Android
    const AndroidNotificationChannel channelFeatures =
        AndroidNotificationChannel(
          'channel_features',
          'Features',
          description:
              'Notifications about new app capabilities and how to use them.',
          importance: Importance.max,
        );

    const AndroidNotificationChannel channelUpdates =
        AndroidNotificationChannel(
          'channel_updates',
          'Updates',
          description: 'General app news, maintenance, and version updates.',
          importance: Importance.high,
        );

    const AndroidNotificationChannel channelReminders =
        AndroidNotificationChannel(
          'channel_reminders',
          'Reminders',
          description: 'Server-side functional alerts and reminders.',
          importance: Importance.high,
        );

    final androidPlugin = flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();

    await androidPlugin?.createNotificationChannel(channelFeatures);
    await androidPlugin?.createNotificationChannel(channelUpdates);
    await androidPlugin?.createNotificationChannel(channelReminders);

    // Subscribe to categorized FCM Topics
    await messaging.subscribeToTopic('topic_features');
    await messaging.subscribeToTopic('topic_updates');
    await messaging.subscribeToTopic('topic_reminders');

    if (settings.authorizationStatus == AuthorizationStatus.authorized) {
      print('User granted permission for notifications');
      // Get the token
      String? token = await messaging.getToken();
      if (token != null) {
        if (mounted) {
          Provider.of<ApiProvider>(
            context,
            listen: false,
          ).registerFcmToken(token);
        }
      }
    }

    // App opened from a notification while in the BACKGROUND
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      _navigateFromMessage(message);
    });

    // Foreground messages (show heads-up banner AND sync app data)
    FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
      print("Received foreground message: ${message.messageId}");

      final title = message.notification?.title ?? message.data['title']?.toString();
      final body = message.notification?.body ?? message.data['body']?.toString() ?? message.data['content']?.toString();

      if (title != null || body != null) {
        final channelId = message.notification?.android?.channelId ??
            (message.data['screen'] == 'reminders'
                ? 'channel_reminders'
                : 'channel_features');
        final channelName = channelId == 'channel_updates'
            ? 'Updates'
            : (channelId == 'channel_reminders' ? 'Reminders' : 'Features');

        try {
          await flutterLocalNotificationsPlugin.show(
            id: message.hashCode & 0x7fffffff,
            title: title,
            body: body,
            notificationDetails: NotificationDetails(
              android: AndroidNotificationDetails(
                channelId,
                channelName,
                icon: '@mipmap/ic_launcher',
                importance: Importance.max,
                priority: Priority.high,
                playSound: true,
                enableVibration: true,
              ),
              iOS: const DarwinNotificationDetails(
                presentAlert: true,
                presentBadge: true,
                presentSound: true,
              ),
            ),
            payload: jsonEncode(message.data),
          );
        } catch (e) {
          debugPrint('Failed to show foreground notification: $e');
        }
      }

      if (mounted) {
        final api = Provider.of<ApiProvider>(context, listen: false);
        api.fetchReminders();
        api.fetchMemories();
        api.fetchTransactions();
        api.fetchNotifications();
      }
    });

    // App opened from a notification while TERMINATED (cold start)
    final RemoteMessage? initialMessage = await FirebaseMessaging.instance
        .getInitialMessage();
    if (initialMessage != null) {
      // Slight delay to ensure the widget tree is ready
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navigateFromMessage(initialMessage);
      });
    }
  }

  final List<Widget> _screens = [
    const AddScreen(),
    const MemoriesScreen(),
    const ChatScreen(),
    const RemindersScreen(),
    const TransactionsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return AbsorbPointer(
      absorbing: _isTutorialTransitioning,
      child: Scaffold(
        body: Column(
          children: [
            _buildActiveAlarmBanner(context),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                switchInCurve: Curves.easeIn,
                switchOutCurve: Curves.easeOut,
                child: _screens[_currentIndex],
              ),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _currentIndex,
          onDestinationSelected: (index) {
            if (_currentIndex != index) {
              AuditService().logScreenSwitch(
                _getScreenName(_currentIndex),
                _getScreenName(index),
              );
            }
            setState(() {
              _currentIndex = index;
            });
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.add_circle_outline),
              selectedIcon: Icon(Icons.add_circle),
              label: 'Add',
            ),
            NavigationDestination(
              icon: Icon(Icons.view_agenda_outlined),
              selectedIcon: Icon(Icons.view_agenda),
              label: 'Notes',
            ),
            NavigationDestination(
              icon: Icon(Icons.auto_awesome_outlined),
              selectedIcon: Icon(Icons.auto_awesome),
              label: 'AI Chat',
            ),
            NavigationDestination(
              icon: Icon(Icons.access_time),
              selectedIcon: Icon(Icons.access_time_filled),
              label: 'Reminders',
            ),
            NavigationDestination(
              icon: Icon(Icons.account_balance_wallet_outlined),
              selectedIcon: Icon(Icons.account_balance_wallet),
              label: 'Finance',
            ),
          ],
        ),
      ),
    );
  }
}
