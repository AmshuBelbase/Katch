import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/api_provider.dart';
import '../theme.dart';
import '../tutorial_keys.dart';
import '../utils/undo_helper.dart';

class NotificationHistoryScreen extends StatefulWidget {
  const NotificationHistoryScreen({super.key});

  @override
  State<NotificationHistoryScreen> createState() =>
      _NotificationHistoryScreenState();
}

class _NotificationHistoryScreenState extends State<NotificationHistoryScreen> {
  String _selectedCategory = 'all';
  bool _isLoadingMore = false;
  final ScrollController _scrollController = ScrollController();

  static const List<Map<String, String>> _filters = [
    {'key': 'all', 'label': 'All'},
    {'key': 'reminder', 'label': 'Reminders'},
    {'key': 'daily_drop', 'label': 'Daily Drop'},
    {'key': 'feature', 'label': 'Features'},
    {'key': 'update', 'label': 'Updates'},
  ];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Provider.of<ApiProvider>(context, listen: false).fetchNotifications();
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_isLoadingMore) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      final api = Provider.of<ApiProvider>(context, listen: false);
      if (api.notifications.length < api.totalNotificationsCount) {
        _loadMore(api);
      }
    }
  }

  Future<void> _loadMore(ApiProvider api) async {
    setState(() => _isLoadingMore = true);
    await api.fetchNotifications(
      limit: 50,
      offset: api.notifications.length,
      append: true,
    );
    if (mounted) {
      setState(() => _isLoadingMore = false);
    }
  }

  DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    try {
      DateTime dt = DateTime.parse(raw.toString());
      if (!dt.isUtc && !raw.toString().contains('+') && !raw.toString().endsWith('Z')) {
        dt = DateTime.parse('${raw.toString()}Z');
      }
      return dt.toLocal();
    } catch (_) {
      return null;
    }
  }

  String _formatTimestamp(dynamic raw) {
    final dt = _parseTimestamp(raw);
    if (dt == null) return '';

    final now = DateTime.now();
    final diff = now.difference(dt);

    if (diff.inSeconds < 60 && !diff.isNegative) {
      return 'Just now';
    } else if (diff.inMinutes < 60 && !diff.isNegative) {
      return '${diff.inMinutes}m ago';
    } else if (diff.inHours < 24 && !diff.isNegative) {
      return '${diff.inHours}h ago';
    } else if (diff.inDays == 1) {
      return 'Yesterday, ${DateFormat('h:mm a').format(dt)}';
    } else if (dt.year == now.year) {
      return DateFormat('MMM d, h:mm a').format(dt);
    }
    return DateFormat('MMM d, yyyy').format(dt);
  }

  String _categoryLabel(String category) {
    switch (category) {
      case 'reminder':
        return 'Reminder';
      case 'daily_drop':
        return 'Daily Drop';
      case 'feature':
        return 'Feature';
      case 'update':
        return 'Update';
      default:
        return 'Notification';
    }
  }

  IconData _categoryIcon(String category) {
    switch (category) {
      case 'reminder':
        return Icons.access_time_filled;
      case 'daily_drop':
        return Icons.wb_sunny_rounded;
      case 'feature':
        return Icons.auto_awesome;
      case 'update':
        return Icons.system_update_rounded;
      default:
        return Icons.notifications;
    }
  }

  Color _categoryColor(BuildContext context, String category) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    switch (category) {
      case 'reminder':
        return isDark ? Colors.orangeAccent : AppTheme.warning;
      case 'daily_drop':
        return isDark ? Colors.amberAccent : const Color(0xFFD97706);
      case 'feature':
        return isDark ? const Color(0xFFB69DF8) : AppTheme.primary;
      case 'update':
        return isDark ? Colors.lightBlueAccent : const Color(0xFF0284C7);
      default:
        return Theme.of(context).colorScheme.primary;
    }
  }

  int? _tabIndexForScreen(String? screen) {
    if (screen == null) return null;
    switch (screen.toLowerCase()) {
      case 'add':
        return 0;
      case 'notes':
      case 'memories':
        return 1;
      case 'chat':
        return 2;
      case 'reminders':
        return 3;
      case 'finance':
      case 'transactions':
      case 'splitwise':
        return 4;
      default:
        return null;
    }
  }

  Future<void> _onTapNotification(
    BuildContext context,
    ApiProvider api,
    Map<String, dynamic> notif,
  ) async {
    final id = notif['id'].toString();
    if (notif['is_read'] != true) {
      await api.markNotificationRead(id);
    }

    if (!context.mounted) return;

    final category = (notif['category'] ?? 'general').toString();
    final targetScreen = notif['target_screen']?.toString();
    final title = (notif['title'] ?? 'Notification').toString();
    final body = (notif['body'] ?? '').toString();
    final timestamp = _formatTimestamp(notif['created_at']);

    if (category == 'daily_drop' || targetScreen == 'daily_drop') {
      showDialog(
        context: context,
        builder: (dialogContext) => Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              color: Theme.of(dialogContext).colorScheme.surface,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.wb_sunny_rounded,
                  color: Colors.orangeAccent,
                  size: 44,
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(dialogContext).colorScheme.onSurface,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (timestamp.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    timestamp,
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
                const SizedBox(height: 16),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.5,
                    color: Theme.of(dialogContext)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.85),
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                ElevatedButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 28,
                      vertical: 10,
                    ),
                  ),
                  child: const Text('Close'),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }

    final tabIndex = _tabIndexForScreen(targetScreen);
    if (tabIndex != null) {
      Navigator.pop(context);
      TutorialKeys.dashboardShellKey.currentState?.switchTab(tabIndex);
      return;
    }

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (timestamp.isNotEmpty) ...[
              Text(
                timestamp,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 12),
            ],
            Text(body.isNotEmpty ? body : 'No additional details.'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClearAll(BuildContext context, ApiProvider api) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        title: const Text('Clear Notification History'),
        content: const Text(
          'This will permanently delete all notifications from your history. Continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Clear All'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final ok = await api.clearAllNotifications();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok
                  ? 'Notification history cleared.'
                  : 'Failed to clear notification history.',
            ),
            backgroundColor: ok ? AppTheme.success : AppTheme.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<ApiProvider>(
      builder: (context, api, child) {
        final filtered = _selectedCategory == 'all'
            ? api.notifications
            : api.notifications
                .where((n) => (n['category'] ?? 'general') == _selectedCategory)
                .toList();

        return Scaffold(
          appBar: AppBar(
            title: const Text('Notification History'),
            actions: [
              if (api.unreadNotificationsCount > 0)
                IconButton(
                  tooltip: 'Mark all as read',
                  icon: const Icon(Icons.done_all),
                  onPressed: () async {
                    final ok = await api.markAllNotificationsRead();
                    if (context.mounted && !ok) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Failed to mark all as read.'),
                          backgroundColor: AppTheme.error,
                        ),
                      );
                    }
                  },
                ),
              if (api.notifications.isNotEmpty)
                IconButton(
                  tooltip: 'Clear all',
                  icon: const Icon(Icons.delete_sweep_outlined),
                  onPressed: () => _confirmClearAll(context, api),
                ),
            ],
          ),
          body: Column(
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: _filters.map((filter) {
                    final isSelected = _selectedCategory == filter['key'];
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(filter['label']!),
                        selected: isSelected,
                        selectedColor: Theme.of(context).colorScheme.primary,
                        checkmarkColor: Theme.of(context).colorScheme.onPrimary,
                        labelStyle: TextStyle(
                          color: isSelected
                              ? Theme.of(context).colorScheme.onPrimary
                              : Theme.of(context).colorScheme.onSurface,
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                        onSelected: (_) {
                          setState(() {
                            _selectedCategory = filter['key']!;
                          });
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => api.fetchNotifications(),
                  child: _buildBody(context, api, filtered),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBody(
    BuildContext context,
    ApiProvider api,
    List<dynamic> filtered,
  ) {
    if (api.isLoadingNotifications && api.notifications.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (api.notificationsError != null && api.notifications.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.55,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 56,
                      color: Colors.grey.shade500,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Unable to load notifications',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      api.notificationsError!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 13, color: Colors.grey),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: () => api.fetchNotifications(),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (filtered.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.55,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.notifications_none_rounded,
                      size: 64,
                      color: Colors.grey.shade500,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _selectedCategory == 'all'
                          ? 'No notifications yet'
                          : 'No ${_categoryLabel(_selectedCategory).toLowerCase()} notifications',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Your reminder alerts, daily drops, and app updates will appear here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 24, top: 4),
      itemCount: filtered.length + (_isLoadingMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == filtered.length) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }

        final notif = Map<String, dynamic>.from(filtered[index] as Map);
        final id = notif['id'].toString();
        final isRead = notif['is_read'] == true;
        final category = (notif['category'] ?? 'general').toString();
        final accent = _categoryColor(context, category);
        final isDark = Theme.of(context).brightness == Brightness.dark;

        return Dismissible(
          key: ValueKey('notif_$id'),
          direction: DismissDirection.endToStart,
          background: Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            padding: const EdgeInsets.only(right: 20),
            alignment: Alignment.centerRight,
            decoration: BoxDecoration(
              color: AppTheme.error,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(Icons.delete_outline, color: Colors.white),
          ),
          confirmDismiss: (_) => UndoHelper.confirmDelete(
            context,
            itemName: 'Notification',
            detail: 'Remove this notification from your history?',
          ),
          onDismissed: (_) {
            api.deleteNotification(id);
          },
          child: Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            color: isRead
                ? Theme.of(context).cardTheme.color
                : (isDark
                    ? AppTheme.primary.withValues(alpha: 0.14)
                    : AppTheme.primary.withValues(alpha: 0.06)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: isRead
                    ? (isDark
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.black.withValues(alpha: 0.05))
                    : AppTheme.primary.withValues(alpha: isDark ? 0.35 : 0.25),
              ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _onTapNotification(context, api, notif),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        _categoryIcon(category),
                        color: accent,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  (notif['title'] ?? 'Notification').toString(),
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: isRead
                                        ? FontWeight.w500
                                        : FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (!isRead)
                                Container(
                                  width: 8,
                                  height: 8,
                                  margin: const EdgeInsets.only(left: 8),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.primary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                            ],
                          ),
                          if ((notif['body'] ?? '').toString().isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              notif['body'].toString(),
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.35,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withValues(alpha: 0.78),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _categoryLabel(category),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: accent,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _formatTimestamp(notif['created_at']),
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ],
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
}
