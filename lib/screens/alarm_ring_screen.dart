import 'dart:async';
import 'package:alarm/alarm.dart';
import 'package:alarm/utils/alarm_set.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/api_provider.dart';
import '../theme.dart';

class AlarmRingScreen extends StatefulWidget {
  final AlarmSettings alarmSettings;

  const AlarmRingScreen({super.key, required this.alarmSettings});

  @override
  State<AlarmRingScreen> createState() => _AlarmRingScreenState();
}

class _AlarmRingScreenState extends State<AlarmRingScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Timer _clockTimer;
  DateTime _now = DateTime.now();
  StreamSubscription<AlarmSet>? _ringingSub;
  bool _isActing = false;
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);

    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });

    // Auto-close cleanly if stopped from the native notification button or swipe
    _ringingSub = Alarm.ringing.listen((alarmSet) {
      final stillRinging =
          alarmSet.alarms.any((a) => a.id == widget.alarmSettings.id);
      if (!stillRinging && !_isActing && !_isClosing && mounted) {
        _isClosing = true;
        Navigator.of(context).maybePop();
      }
    });
  }

  @override
  void dispose() {
    _ringingSub?.cancel();
    _clockTimer.cancel();
    _pulseController.dispose();
    super.dispose();
  }

  Future<void> _stopAlarm({
    required bool markCompleted,
    required Map<String, dynamic>? matchedReminder,
  }) async {
    if (_isActing) return;
    setState(() => _isActing = true);
    try {
      await Alarm.stop(widget.alarmSettings.id);
      if (markCompleted && matchedReminder != null && mounted) {
        final api = Provider.of<ApiProvider>(context, listen: false);
        await api.updateReminderSettings(
          matchedReminder['id'],
          true,
          matchedReminder['status'] ?? 'phone',
        );
      }
    } finally {
      if (mounted && !_isClosing) {
        _isClosing = true;
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _snooze({
    required Duration duration,
    required bool isQuickSnooze,
    required Map<String, dynamic>? matchedReminder,
  }) async {
    if (_isActing) return;
    setState(() => _isActing = true);
    try {
      await Alarm.stop(widget.alarmSettings.id);
      if (!mounted) return;
      final api = Provider.of<ApiProvider>(context, listen: false);
      if (matchedReminder != null) {
        await api.snoozeAlarm(
          matchedReminder,
          duration: isQuickSnooze ? duration : null,
        );
      } else {
        await Alarm.set(
          alarmSettings: widget.alarmSettings.copyWith(
            dateTime: DateTime.now().add(duration),
          ),
        );
      }
    } finally {
      if (mounted && !_isClosing) {
        _isClosing = true;
        Navigator.of(context).pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = Provider.of<ApiProvider>(context, listen: false);
    final matchedReminder = api.findReminderForAlarmId(widget.alarmSettings.id);
    final isNonRecurring =
        matchedReminder != null && matchedReminder['recurrence_rule'] == null;
    final titleText = widget.alarmSettings.notificationSettings.title.isNotEmpty
        ? widget.alarmSettings.notificationSettings.title
        : 'Katch Reminder';
    final isOverdue = titleText.toLowerCase().contains('overdue');
    final bodyText = widget.alarmSettings.notificationSettings.body.isNotEmpty
        ? widget.alarmSettings.notificationSettings.body
        : (matchedReminder?['task_name']?.toString() ?? 'A scheduled reminder is due!');

    final accent = isOverdue ? AppTheme.error : AppTheme.primary;
    final bgTop = isOverdue
        ? const Color(0xFF2B0F10)
        : const Color(0xFF1A1429);
    final bgBottom = Colors.black;

    return Scaffold(
      backgroundColor: bgBottom,
      body: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [bgTop, bgBottom],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: accent.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isOverdue ? Icons.priority_high_rounded : Icons.alarm_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            isOverdue ? 'OVERDUE ALARM' : 'ALARM RINGING',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.0,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        if (!_isClosing) {
                          _isClosing = true;
                          Navigator.of(context).pop();
                        }
                      },
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white70),
                      label: const Text(
                        'Minimize',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                AnimatedBuilder(
                  animation: _pulseController,
                  builder: (context, child) {
                    final scale = 1.0 + (_pulseController.value * 0.14);
                    return Container(
                      width: 132,
                      height: 132,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accent.withValues(alpha: 0.16 + (_pulseController.value * 0.14)),
                      ),
                      child: Center(
                        child: Transform.scale(
                          scale: scale,
                          child: Container(
                            width: 88,
                            height: 88,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: accent,
                              boxShadow: [
                                BoxShadow(
                                  color: accent.withValues(alpha: 0.55),
                                  blurRadius: 24,
                                  spreadRadius: 4,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.alarm_on_rounded,
                              color: Colors.white,
                              size: 46,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 28),
                Text(
                  DateFormat('h:mm').format(_now),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 64,
                    fontWeight: FontWeight.w700,
                    height: 1.0,
                    letterSpacing: -1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  DateFormat('a · EEEE, MMM d').format(_now),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  bodyText,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
                const Spacer(),
                SizedBox(
                  width: double.infinity,
                  height: 60,
                  child: ElevatedButton.icon(
                    onPressed: _isActing
                        ? null
                        : () => _stopAlarm(
                              markCompleted: isNonRecurring,
                              matchedReminder: matchedReminder,
                            ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(30),
                      ),
                    ),
                    icon: _isActing
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : const Icon(Icons.stop_circle_rounded, size: 28),
                    label: Text(
                      isNonRecurring ? 'Stop & Mark Done' : 'Stop Alarm',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 50,
                        child: OutlinedButton.icon(
                          onPressed: _isActing
                              ? null
                              : () => _snooze(
                                    duration: ApiProvider.quickSnoozeDuration,
                                    isQuickSnooze: true,
                                    matchedReminder: matchedReminder,
                                  ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(25),
                            ),
                          ),
                          icon: const Icon(Icons.snooze_rounded, size: 20),
                          label: const Text(
                            'Snooze 10m',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                    if (isNonRecurring) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: SizedBox(
                          height: 50,
                          child: OutlinedButton.icon(
                            onPressed: _isActing
                                ? null
                                : () => _snooze(
                                      duration: ApiProvider.overdueAlarmInterval,
                                      isQuickSnooze: false,
                                      matchedReminder: matchedReminder,
                                    ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(25),
                              ),
                            ),
                            icon: const Icon(Icons.schedule_rounded, size: 20),
                            label: const Text(
                              'Snooze 6h',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (isNonRecurring) ...[
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _isActing
                        ? null
                        : () => _stopAlarm(
                              markCompleted: false,
                              matchedReminder: matchedReminder,
                            ),
                    child: Text(
                      'Silence without marking done',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.65),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
