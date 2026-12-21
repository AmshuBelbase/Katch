import 'dart:async';
import 'dart:convert';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/api_provider.dart';
import '../theme.dart';

class AdminAuditScreen extends StatefulWidget {
  const AdminAuditScreen({super.key});

  @override
  State<AdminAuditScreen> createState() => _AdminAuditScreenState();
}

class _AdminAuditScreenState extends State<AdminAuditScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  // Global summary/filter state
  int _selectedDays = 7;
  String? _selectedUserId; // null = all, 'system' = null user_id rows
  bool _isLoadingSummary = true;
  String? _summaryError;
  Map<String, dynamic>? _summary;
  List<Map<String, dynamic>> _usersFilter = [];
  int _usersFilterSpanDays = -1; // Track broadest loaded range (0 = All = highest)

  // Client-side summary cache & background prefetch state
  final Map<String, Map<String, dynamic>> _summaryCache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlightSummaries = {};
  int _prefetchGeneration = 0;

  // Daily chart series toggles
  bool _showTotalSeries = true;
  bool _showClientSeries = false;
  bool _showCrudSeries = false;
  bool _showRemUpdateSeries = true;

  // Logs explorer state
  final ScrollController _logsScrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _selectedLogAction = 'ALL';
  String _selectedSort = 'newest';
  bool _highChurnOnly = false;
  List<Map<String, dynamic>> _logs = [];
  int _totalLogsCount = 0;
  bool _isLoadingLogs = false;
  bool _isLoadingMoreLogs = false;
  String? _logsError;
  bool _logsLoadedOnce = false;

  // Health & errors tab state
  final ScrollController _healthScrollController = ScrollController();
  final TextEditingController _opSearchController = TextEditingController();
  Timer? _opSearchDebounce;
  bool _isLoadingHealth = false;
  bool _healthLoadedOnce = false;
  String? _healthError;
  Map<String, dynamic>? _health;
  String _selectedOpFilter = 'ALL';
  String _selectedOpStatus = 'all'; // all | failed | fallback | success
  List<Map<String, dynamic>> _opLogs = [];
  int _totalOpLogsCount = 0;
  bool _isLoadingOpLogs = false;
  bool _isLoadingMoreOpLogs = false;
  String? _opLogsError;

  static const int _logsPageSize = 40;

  static const List<Map<String, dynamic>> _dayOptions = [
    {'label': '24h', 'days': 1},
    {'label': '7d', 'days': 7},
    {'label': '30d', 'days': 30},
    {'label': '90d', 'days': 90},
    {'label': 'All', 'days': 0},
  ];

  static const List<Map<String, String>> _logActionFilters = [
    {'value': 'ALL', 'label': 'All'},
    {'value': 'CLIENT', 'label': 'Client'},
    {'value': 'CRUD', 'label': 'CRUD'},
    {'value': 'APP_LAUNCH', 'label': 'Launches'},
    {'value': 'SCREEN_SWITCH', 'label': 'Switches'},
    {'value': 'MEMORIES', 'label': 'Memories'},
    {'value': 'REMINDERS', 'label': 'Reminders'},
    {'value': 'UPDATE_REMINDERS', 'label': 'Rem Updates'},
    {'value': 'TRANSACTIONS', 'label': 'Finance'},
    {'value': 'CATEGORIES', 'label': 'Categories'},
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(() {
      if (_tabController.index == 2 && !_logsLoadedOnce && !_isLoadingLogs) {
        _fetchLogs(reset: true);
      } else if (_tabController.index == 3 && !_healthLoadedOnce && !_isLoadingHealth) {
        _fetchHealth();
        _fetchOperationLogs(reset: true);
      }
    });
    _logsScrollController.addListener(_onLogsScroll);
    _healthScrollController.addListener(_onHealthScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final api = Provider.of<ApiProvider>(context, listen: false);
      if (api.isAdmin) {
        _fetchSummary();
      }
    });
  }

  @override
  void dispose() {
    _prefetchGeneration++;
    _searchDebounce?.cancel();
    _opSearchDebounce?.cancel();
    _searchController.dispose();
    _opSearchController.dispose();
    _logsScrollController.removeListener(_onLogsScroll);
    _logsScrollController.dispose();
    _healthScrollController.removeListener(_onHealthScroll);
    _healthScrollController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onHealthScroll() {
    if (_isLoadingOpLogs || _isLoadingMoreOpLogs) return;
    if (!_healthScrollController.hasClients) return;
    if (_healthScrollController.position.pixels >=
        _healthScrollController.position.maxScrollExtent - 250) {
      if (_opLogs.length < _totalOpLogsCount) {
        _fetchOperationLogs(reset: false);
      }
    }
  }

  void _onLogsScroll() {
    if (_isLoadingLogs || _isLoadingMoreLogs) return;
    if (!_logsScrollController.hasClients) return;
    if (_logsScrollController.position.pixels >=
        _logsScrollController.position.maxScrollExtent - 250) {
      if (_logs.length < _totalLogsCount) {
        _fetchLogs(reset: false);
      }
    }
  }

  String _summaryKey(int days, String? userId) => '$days|${userId ?? ''}';

  int _rangeRank(int days) => days == 0 ? 100000 : days;

  void _updateUsersFilterFromData(int days, Map<String, dynamic> data) {
    final rawUsers = _asList(data['users_filter']).map(_asMap).toList();
    if (rawUsers.isEmpty) return;

    final rank = _rangeRank(days);
    if (_usersFilter.isEmpty || rank >= _rangeRank(_usersFilterSpanDays)) {
      _usersFilter = rawUsers;
      _usersFilterSpanDays = days;
      return;
    }

    // Merge any newly discovered users without shrinking the broader list
    final merged = <String, Map<String, dynamic>>{
      for (final u in _usersFilter) u['user_id']?.toString() ?? '': u,
    };
    for (final u in rawUsers) {
      final uid = u['user_id']?.toString() ?? '';
      if (uid.isNotEmpty && !merged.containsKey(uid)) {
        merged[uid] = u;
      }
    }
    _usersFilter = merged.values.toList()
      ..sort((a, b) => _asInt(b['count']).compareTo(_asInt(a['count'])));
  }

  Future<Map<String, dynamic>> _loadSummaryData({
    required int days,
    required String? userId,
    bool refresh = false,
  }) {
    final key = _summaryKey(days, userId);
    if (!refresh) {
      final cached = _summaryCache[key];
      if (cached != null) return Future.value(cached);
      final inFlight = _inFlightSummaries[key];
      if (inFlight != null) return inFlight;
    }

    final api = Provider.of<ApiProvider>(context, listen: false);
    final future = api
        .fetchAdminAuditSummary(
          days: days,
          userId: userId,
          refresh: refresh,
        )
        .then((data) {
      _summaryCache[key] = data;
      return data;
    }).whenComplete(() {
      _inFlightSummaries.remove(key);
    });

    _inFlightSummaries[key] = future;
    return future;
  }

  Future<void> _fetchSummary({
    bool refresh = false,
    bool prefetchOthers = true,
  }) async {
    final targetDays = _selectedDays;
    final targetUser = _selectedUserId;
    final key = _summaryKey(targetDays, targetUser);

    if (refresh) {
      _prefetchGeneration++;
      _summaryCache.removeWhere((k, _) => k.endsWith('|$targetUser') || k.endsWith('|${targetUser ?? ''}'));
    }

    final cached = refresh ? null : _summaryCache[key];
    if (cached != null) {
      setState(() {
        _summary = cached;
        _updateUsersFilterFromData(targetDays, cached);
        _summaryError = null;
        _isLoadingSummary = false;
      });
      if (prefetchOthers) {
        _prefetchOtherRanges(targetUser);
      }
      return;
    }

    final gen = _prefetchGeneration;
    setState(() {
      _isLoadingSummary = true;
      _summaryError = null;
    });
    try {
      final data = await _loadSummaryData(
        days: targetDays,
        userId: targetUser,
        refresh: refresh,
      );
      if (!mounted) return;
      _updateUsersFilterFromData(targetDays, data);
      if (_selectedDays == targetDays && _selectedUserId == targetUser) {
        setState(() {
          _summary = data;
          _isLoadingSummary = false;
        });
      }
      if (prefetchOthers && gen == _prefetchGeneration) {
        _prefetchOtherRanges(targetUser);
      }
    } catch (e) {
      if (!mounted) return;
      if (_selectedDays == targetDays && _selectedUserId == targetUser) {
        setState(() {
          _summaryError = e.toString().replaceFirst('Exception: ', '');
          _isLoadingSummary = false;
        });
      }
    }
  }

  Future<void> _prefetchOtherRanges(String? targetUser) async {
    final gen = ++_prefetchGeneration;
    const prefetchOrder = [30, 90, 0];
    for (final d in prefetchOrder) {
      if (!mounted || gen != _prefetchGeneration || _selectedUserId != targetUser) {
        return;
      }
      final key = _summaryKey(d, targetUser);
      if (_summaryCache.containsKey(key)) continue;
      try {
        final data = await _loadSummaryData(days: d, userId: targetUser);
        if (!mounted || gen != _prefetchGeneration) return;
        setState(() {
          _updateUsersFilterFromData(d, data);
          // If the user switched onto this range while it was loading, render it now
          if (_selectedDays == d && _selectedUserId == targetUser) {
            _summary = data;
            _summaryError = null;
            _isLoadingSummary = false;
          }
        });
      } catch (_) {
        // Silently ignore background prefetch failures; explicit selection will surface errors
      }
    }
  }

  Future<void> _fetchLogs({required bool reset}) async {
    if (reset) {
      setState(() {
        _isLoadingLogs = true;
        _logsError = null;
      });
    } else {
      setState(() {
        _isLoadingMoreLogs = true;
      });
    }

    try {
      final api = Provider.of<ApiProvider>(context, listen: false);
      final data = await api.fetchAdminAuditLogs(
        limit: _logsPageSize,
        offset: reset ? 0 : _logs.length,
        action: _selectedLogAction,
        userId: _selectedUserId,
        days: _selectedDays,
        search: _searchController.text,
        minVersion: _highChurnOnly ? 10 : null,
        sort: _selectedSort,
      );
      if (!mounted) return;
      final fetched = _asList(data['items']).map(_asMap).toList();
      setState(() {
        if (reset) {
          _logs = fetched;
        } else {
          _logs = [..._logs, ...fetched];
        }
        _totalLogsCount = _asInt(data['total_count']);
        _logsLoadedOnce = true;
        _isLoadingLogs = false;
        _isLoadingMoreLogs = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _logsError = e.toString().replaceFirst('Exception: ', '');
        _isLoadingLogs = false;
        _isLoadingMoreLogs = false;
      });
    }
  }

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _fetchLogs(reset: true);
    });
  }

  void _jumpToLogs({String? action, String? search, bool? highChurn}) {
    setState(() {
      if (action != null) _selectedLogAction = action;
      if (search != null) _searchController.text = search;
      if (highChurn != null) _highChurnOnly = highChurn;
    });
    _tabController.animateTo(2);
    _fetchLogs(reset: true);
  }

  void _setDaysFilter(int days) {
    if (_selectedDays == days) return;
    setState(() => _selectedDays = days);
    final cached = _summaryCache[_summaryKey(days, _selectedUserId)];
    if (cached != null) {
      setState(() {
        _summary = cached;
        _updateUsersFilterFromData(days, cached);
        _summaryError = null;
        _isLoadingSummary = false;
      });
    } else {
      _fetchSummary(prefetchOthers: false);
    }
    if (_logsLoadedOnce) _fetchLogs(reset: true);
    if (_healthLoadedOnce) {
      _fetchHealth();
      _fetchOperationLogs(reset: true);
    }
  }

  void _setUserFilter(String? userId) {
    if (_selectedUserId == userId) return;
    _prefetchGeneration++;
    setState(() {
      _selectedUserId = userId;
      _summary = _summaryCache[_summaryKey(_selectedDays, userId)];
    });
    _fetchSummary(prefetchOthers: true);
    if (_logsLoadedOnce) _fetchLogs(reset: true);
    if (_healthLoadedOnce) {
      _fetchHealth();
      _fetchOperationLogs(reset: true);
    }
  }

  void _refreshAll() {
    _fetchSummary(refresh: true, prefetchOthers: true);
    if (_tabController.index == 2 || _logsLoadedOnce) {
      _fetchLogs(reset: true);
    }
    if (_tabController.index == 3 || _healthLoadedOnce) {
      _fetchHealth(refresh: true);
      _fetchOperationLogs(reset: true);
    }
  }

  Future<void> _fetchHealth({bool refresh = false}) async {
    setState(() {
      _isLoadingHealth = true;
      _healthError = null;
    });
    try {
      final api = Provider.of<ApiProvider>(context, listen: false);
      final data = await api.fetchAdminOperationHealth(
        days: _selectedDays,
        userId: _selectedUserId,
        refresh: refresh,
      );
      if (!mounted) return;
      setState(() {
        _health = data;
        _healthLoadedOnce = true;
        _isLoadingHealth = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _healthError = e.toString().replaceFirst('Exception: ', '');
        _isLoadingHealth = false;
      });
    }
  }

  Future<void> _fetchOperationLogs({required bool reset}) async {
    if (reset) {
      setState(() {
        _isLoadingOpLogs = true;
        _opLogsError = null;
      });
    } else {
      setState(() => _isLoadingMoreOpLogs = true);
    }
    try {
      final api = Provider.of<ApiProvider>(context, listen: false);
      final data = await api.fetchAdminOperationLogs(
        limit: _logsPageSize,
        offset: reset ? 0 : _opLogs.length,
        operation: _selectedOpFilter,
        status: _selectedOpStatus,
        userId: _selectedUserId,
        days: _selectedDays,
        search: _opSearchController.text,
      );
      if (!mounted) return;
      final fetched = _asList(data['items']).map(_asMap).toList();
      setState(() {
        _opLogs = reset ? fetched : [..._opLogs, ...fetched];
        _totalOpLogsCount = _asInt(data['total_count']);
        _isLoadingOpLogs = false;
        _isLoadingMoreOpLogs = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _opLogsError = e.toString().replaceFirst('Exception: ', '');
        _isLoadingOpLogs = false;
        _isLoadingMoreOpLogs = false;
      });
    }
  }

  void _onOpSearchChanged(String _) {
    _opSearchDebounce?.cancel();
    _opSearchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _fetchOperationLogs(reset: true);
    });
  }

  // --- Safe JSON helpers ---
  static int _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  static double _asDouble(dynamic v) {
    if (v is double) return v;
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0.0;
  }

  static List<dynamic> _asList(dynamic v) => v is List ? v : const [];

  static Map<String, dynamic> _asMap(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  static String _formatCompact(num n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 10000) return '${(n / 1000).toStringAsFixed(1)}k';
    return NumberFormat.decimalPattern().format(n);
  }

  static DateTime? _parseTs(dynamic raw) {
    if (raw == null) return null;
    try {
      String s = raw.toString().trim();
      if (s.isEmpty) return null;
      if (!s.endsWith('Z') && !s.contains('+') && !RegExp(r'-\d\d:\d\d$').hasMatch(s)) {
        s = '${s}Z';
      }
      return DateTime.parse(s).toLocal();
    } catch (_) {
      return null;
    }
  }

  static String _formatRelative(dynamic raw) {
    final dt = _parseTs(raw);
    if (dt == null) return 'Unknown';
    final diff = DateTime.now().difference(dt);
    if (diff.isNegative) return DateFormat('MMM d, h:mm a').format(dt);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    if (dt.year == DateTime.now().year) {
      return DateFormat('MMM d, h:mm a').format(dt);
    }
    return DateFormat('MMM d, yyyy').format(dt);
  }

  static String _formatExact(dynamic raw) {
    final dt = _parseTs(raw);
    if (dt == null) return raw?.toString() ?? 'N/A';
    return DateFormat('MMM d, yyyy · h:mm:ss a').format(dt);
  }

  Color _actionColor(BuildContext context, String action) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (action == 'APP_LAUNCH') {
      return isDark ? Colors.cyanAccent : const Color(0xFF00838F);
    }
    if (action == 'SCREEN_SWITCH') {
      return isDark ? Colors.lightBlueAccent : const Color(0xFF0284C7);
    }
    if (action.startsWith('CREATE_')) {
      return isDark ? Colors.greenAccent : AppTheme.success;
    }
    if (action.startsWith('UPDATE_')) {
      return isDark ? Colors.orangeAccent : AppTheme.warning;
    }
    if (action.startsWith('DELETE_')) {
      return isDark ? Colors.redAccent : AppTheme.error;
    }
    return Theme.of(context).colorScheme.primary;
  }

  IconData _actionIcon(String action) {
    if (action == 'APP_LAUNCH') return Icons.rocket_launch_rounded;
    if (action == 'SCREEN_SWITCH') return Icons.swap_horiz_rounded;
    if (action.contains('MEMORIES')) return Icons.sticky_note_2_outlined;
    if (action.contains('REMINDERS')) return Icons.alarm_rounded;
    if (action.contains('TRANSACTIONS')) return Icons.account_balance_wallet_outlined;
    if (action.contains('CATEGORIES')) return Icons.category_outlined;
    return Icons.bolt_rounded;
  }

  String _prettyAction(String action) {
    return action
        .toLowerCase()
        .split('_')
        .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }

  List<Color> _chartPalette(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? const [
            Color(0xFF8B5CF6),
            Color(0xFF38BDF8),
            Color(0xFF34D399),
            Color(0xFFF59E0B),
            Color(0xFFFB7185),
            Color(0xFFA78BFA),
            Color(0xFF22D3EE),
            Color(0xFFFBBF24),
          ]
        : const [
            Color(0xFF6750A4),
            Color(0xFF0284C7),
            Color(0xFF2E7D32),
            Color(0xFFED6C02),
            Color(0xFFB3261E),
            Color(0xFF7D5260),
            Color(0xFF00838F),
            Color(0xFF5E35B1),
          ];
  }

  BoxDecoration _cardDecoration(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(
        color: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.07),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final api = Provider.of<ApiProvider>(context);
    if (!api.isAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('Audit & Analytics')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 56,
                  color: AppTheme.errorColor(context),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Admin Access Required',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  'This screen is restricted to administrator accounts.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).hintColor),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Audit Logs & Metrics',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            if (_summary != null)
              Text(
                '${_formatCompact(_asInt(_asMap(_summary!['kpis'])['total_events']))} events'
                ' · ${_selectedDays == 0 ? 'All time' : 'Last ${_selectedDays}d'}',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).hintColor,
                  fontWeight: FontWeight.normal,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _refreshAll,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(98),
          child: Column(
            children: [
              _buildGlobalFilterBar(context),
              TabBar(
                controller: _tabController,
                indicatorColor: Theme.of(context).colorScheme.primary,
                labelColor: Theme.of(context).colorScheme.primary,
                unselectedLabelColor: Theme.of(context).hintColor,
                labelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                tabs: const [
                  Tab(icon: Icon(Icons.insights_rounded, size: 18), text: 'Overview'),
                  Tab(icon: Icon(Icons.analytics_outlined, size: 18), text: 'Insights'),
                  Tab(icon: Icon(Icons.list_alt_rounded, size: 18), text: 'Logs'),
                  Tab(icon: Icon(Icons.health_and_safety_outlined, size: 18), text: 'Health'),
                ],
              ),
            ],
          ),
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildOverviewTab(context),
          _buildInsightsTab(context),
          _buildLogsTab(context),
          _buildHealthTab(context),
        ],
      ),
    );
  }

  Widget _buildGlobalFilterBar(BuildContext context) {
    final selectedUserLabel = _selectedUserId == null
        ? 'All Users'
        : _usersFilter
                .firstWhere(
                  (u) => u['user_id'] == _selectedUserId,
                  orElse: () => {'label': _selectedUserId!},
                )['label']
                ?.toString() ??
            'User';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _dayOptions.map((opt) {
                  final days = opt['days'] as int;
                  final selected = _selectedDays == days;
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(opt['label'] as String),
                      selected: selected,
                      selectedColor: Theme.of(context).colorScheme.primary,
                      checkmarkColor: Theme.of(context).colorScheme.onPrimary,
                      labelStyle: TextStyle(
                        color: selected
                            ? Theme.of(context).colorScheme.onPrimary
                            : Theme.of(context).colorScheme.onSurface,
                        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                      ),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onSelected: (_) => _setDaysFilter(days),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            tooltip: 'Filter by user',
            initialValue: _selectedUserId ?? '__ALL__',
            onSelected: (value) => _setUserFilter(value == '__ALL__' ? null : value),
            itemBuilder: (context) => [
              const PopupMenuItem<String>(
                value: '__ALL__',
                child: Text('All Users'),
              ),
              const PopupMenuDivider(),
              ..._usersFilter.map((u) {
                final uid = u['user_id']?.toString() ?? '';
                final label = u['label']?.toString() ?? uid;
                final count = _asInt(u['count']);
                return PopupMenuItem<String>(
                  value: uid,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _formatCompact(count),
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).hintColor,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: _selectedUserId != null
                    ? Theme.of(context).colorScheme.primary
                    : (Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF1E1E1E)
                        : Colors.black.withValues(alpha: 0.05)),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.person_outline_rounded,
                    size: 16,
                    color: _selectedUserId != null
                        ? Theme.of(context).colorScheme.onPrimary
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 88),
                    child: Text(
                      selectedUserLabel,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: _selectedUserId != null
                            ? FontWeight.bold
                            : FontWeight.w500,
                        color: _selectedUserId != null
                            ? Theme.of(context).colorScheme.onPrimary
                            : Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 16,
                    color: _selectedUserId != null
                        ? Theme.of(context).colorScheme.onPrimary
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== TAB 1: OVERVIEW ====================

  Widget _buildOverviewTab(BuildContext context) {
    if (_isLoadingSummary && _summary == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_summaryError != null && _summary == null) {
      return _buildErrorState(context, _summaryError!, _fetchSummary);
    }
    final data = _summary;
    if (data == null) return const SizedBox.shrink();

    final kpis = _asMap(data['kpis']);
    final observations = _asList(data['observations']).map(_asMap).toList();
    final dailySeries = _asList(data['daily_series']).map(_asMap).toList();
    final actionBreakdown = _asList(data['action_breakdown']).map(_asMap).toList();
    final hourly = _asList(data['hourly_distribution']).map(_asInt).toList();
    final weekday = _asList(data['weekday_distribution']).map(_asInt).toList();
    final tzOffset = _asMap(data['filters'])['timezone_offset']?.toString() ?? 'UTC';

    return RefreshIndicator(
      onRefresh: () => _fetchSummary(refresh: true),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (_isLoadingSummary)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: LinearProgressIndicator(minHeight: 2.5),
            ),
          if (_selectedUserId != null) ...[
            _buildSelectedUserActivityCard(context, kpis),
            const SizedBox(height: 12),
          ],
          _buildKpiGrid(context, kpis),
          const SizedBox(height: 16),
          if (observations.isNotEmpty) ...[
            _buildSectionHeader(context, 'Key Observations', Icons.auto_awesome_rounded),
            const SizedBox(height: 8),
            ...observations.map((o) => _buildObservationCard(context, o)),
            const SizedBox(height: 12),
          ],
          _buildDailyTrendCard(context, dailySeries),
          const SizedBox(height: 16),
          _buildActionDistributionCard(context, actionBreakdown),
          const SizedBox(height: 16),
          _buildHourlyChartCard(context, hourly, tzOffset),
          const SizedBox(height: 16),
          _buildWeekdayChartCard(context, weekday),
          const SizedBox(height: 8),
          _buildMetaFooter(context, kpis),
        ],
      ),
    );
  }

  Map<String, String?> _resolveLastAppActivityForSelectedUser(Map<String, dynamic> kpis) {
    final targetUid = _selectedUserId;
    if (targetUid == null || targetUid == 'system') {
      return const {'timestamp': null, 'action': null};
    }

    // 1. Prefer exact all-time active in-app timestamp returned by backend
    //    (APP_LAUNCH / SCREEN_SWITCH only — excludes system/reminder triggers)
    final fromApi = kpis['last_user_activity_at']?.toString();
    if (fromApi != null && fromApi.isNotEmpty) {
      return {
        'timestamp': fromApi,
        'action': kpis['last_user_activity_action']?.toString(),
      };
    }

    // 2. Fallback strictly to `last_app_active` from broadest cached summary (All > 90d > 30d > 7d)
    for (final d in const [0, 90, 30, 7]) {
      final cachedAll = _summaryCache[_summaryKey(d, null)];
      if (cachedAll == null) continue;
      for (final raw in _asList(cachedAll['user_leaderboard'])) {
        final entry = _asMap(raw);
        if (entry['user_id']?.toString() == targetUid) {
          final lastApp = entry['last_app_active']?.toString();
          if (lastApp != null && lastApp.isNotEmpty) {
            return {
              'timestamp': lastApp,
              'action': entry['last_app_active_action']?.toString(),
            };
          }
        }
      }
    }

    return const {'timestamp': null, 'action': null};
  }

  Widget _buildSelectedUserActivityCard(
    BuildContext context,
    Map<String, dynamic> kpis,
  ) {
    final uid = _selectedUserId!;
    final userInfo = _usersFilter.firstWhere(
      (u) => u['user_id']?.toString() == uid,
      orElse: () => {'label': uid == 'system' ? 'System / Global' : uid, 'email': ''},
    );
    final label = userInfo['label']?.toString() ?? uid;
    final email = userInfo['email']?.toString() ?? '';
    final activity = _resolveLastAppActivityForSelectedUser(kpis);
    final lastTs = activity['timestamp'];
    final lastAction = activity['action'];
    final primary = Theme.of(context).colorScheme.primary;
    final initial = label.isNotEmpty ? label[0].toUpperCase() : '?';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: primary.withValues(
          alpha: Theme.of(context).brightness == Brightness.dark ? 0.14 : 0.08,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: primary.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: primary.withValues(alpha: 0.18),
            child: uid == 'system'
                ? Icon(Icons.dns_rounded, size: 18, color: primary)
                : Text(
                    initial,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: primary,
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                if (email.isNotEmpty)
                  Text(
                    email,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
                  ),
                const SizedBox(height: 5),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(Icons.schedule_rounded, size: 13.5, color: primary),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        uid == 'system'
                            ? 'System-generated trigger events (no app usage)'
                            : (lastTs != null
                                ? 'Last app use: ${_formatRelative(lastTs)} (${_formatExact(lastTs)})'
                                    '${lastAction != null && lastAction.isNotEmpty ? ' · ${_prettyAction(lastAction)}' : ''}'
                                : 'Last app use: No active app usage recorded'),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Clear user filter',
            visualDensity: VisualDensity.compact,
            onPressed: () => _setUserFilter(null),
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(BuildContext context, String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  Widget _buildKpiGrid(BuildContext context, Map<String, dynamic> kpis) {
    final total = _asInt(kpis['total_events']);
    final uniqueUsers = _asInt(kpis['unique_users']);
    final eventsPerDay = _asDouble(kpis['events_per_day']);
    final launches = _asInt(kpis['app_launches']);
    final switches = _asInt(kpis['screen_switches']);
    final maxVersion = _asInt(kpis['max_version']);
    final highVerEvents = _asInt(kpis['high_version_events']);
    final activeDays = _asInt(kpis['active_days']);
    final growthPct = kpis['growth_pct'] == null ? null : _asDouble(kpis['growth_pct']);
    final clientEvents = _asInt(kpis['client_events']);
    final crudEvents = _asInt(kpis['crud_events']);

    final cards = [
      _KpiData(
        label: 'Total Events',
        value: _formatCompact(total),
        subtitle: '${_formatCompact(clientEvents)} client · ${_formatCompact(crudEvents)} CRUD',
        icon: Icons.bolt_rounded,
        color: Theme.of(context).colorScheme.primary,
        badge: growthPct != null
            ? '${growthPct >= 0 ? '+' : ''}${growthPct.toStringAsFixed(1)}%'
            : null,
        badgeColor: growthPct == null
            ? null
            : (growthPct >= 0 ? AppTheme.successColor(context) : AppTheme.errorColor(context)),
      ),
      _KpiData(
        label: 'Active Users',
        value: '$uniqueUsers',
        subtitle: '${_asInt(kpis['null_user_events'])} system rows',
        icon: Icons.group_rounded,
        color: const Color(0xFF0284C7),
      ),
      _KpiData(
        label: 'Events / Day',
        value: eventsPerDay.toStringAsFixed(1),
        subtitle: '$activeDays active day${activeDays == 1 ? '' : 's'}',
        icon: Icons.speed_rounded,
        color: const Color(0xFF7C3AED),
      ),
      _KpiData(
        label: 'App Launches',
        value: _formatCompact(launches),
        subtitle: '${_formatCompact(switches)} screen switches',
        icon: Icons.rocket_launch_rounded,
        color: AppTheme.successColor(context),
      ),
      _KpiData(
        label: 'Avg Version',
        value: _asDouble(kpis['avg_version']).toStringAsFixed(1),
        subtitle: '${_formatCompact(highVerEvents)} rows at v≥10',
        icon: Icons.layers_rounded,
        color: AppTheme.warning,
      ),
      _KpiData(
        label: 'Max Revision',
        value: 'v$maxVersion',
        subtitle: maxVersion >= 20 ? 'Tap to inspect churn' : 'Healthy revision depth',
        icon: Icons.warning_amber_rounded,
        color: maxVersion >= 50 ? AppTheme.errorColor(context) : AppTheme.warning,
        onTap: maxVersion >= 10
            ? () => _jumpToLogs(highChurn: true, action: 'ALL')
            : null,
      ),
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 1.48,
      ),
      itemCount: cards.length,
      itemBuilder: (context, idx) => _buildKpiCard(context, cards[idx]),
    );
  }

  Widget _buildKpiCard(BuildContext context, _KpiData item) {
    return InkWell(
      onTap: item.onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: _cardDecoration(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: item.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(item.icon, size: 16, color: item.color),
                ),
                const Spacer(),
                if (item.badge != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: (item.badgeColor ?? item.color).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      item.badge!,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: item.badgeColor ?? item.color,
                      ),
                    ),
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.value,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  item.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: Theme.of(context).hintColor,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildObservationCard(BuildContext context, Map<String, dynamic> obs) {
    final severity = obs['severity']?.toString() ?? 'info';
    final isDark = Theme.of(context).brightness == Brightness.dark;

    Color accent;
    IconData icon;
    switch (severity) {
      case 'warning':
        accent = isDark ? Colors.orangeAccent : AppTheme.warning;
        icon = Icons.warning_amber_rounded;
        break;
      case 'success':
        accent = AppTheme.successColor(context);
        icon = Icons.trending_up_rounded;
        break;
      default:
        accent = isDark ? Colors.lightBlueAccent : const Color(0xFF0284C7);
        icon = Icons.lightbulb_outline_rounded;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.12 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accent, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        obs['title']?.toString() ?? '',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                    if (obs['metric'] != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          obs['metric'].toString(),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: accent,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  obs['detail']?.toString() ?? '',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDailyTrendCard(BuildContext context, List<Map<String, dynamic>> dailySeries) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final totalColor = Theme.of(context).colorScheme.primary;
    final clientColor = isDark ? Colors.lightBlueAccent : const Color(0xFF0284C7);
    final crudColor = AppTheme.successColor(context);
    final remColor = isDark ? Colors.orangeAccent : AppTheme.warning;

    final bars = <LineChartBarData>[];
    final seriesMeta = <Map<String, dynamic>>[];

    LineChartBarData makeBar(String key, Color color, {bool fill = false}) {
      seriesMeta.add({'key': key, 'color': color});
      return LineChartBarData(
        spots: List.generate(
          dailySeries.length,
          (i) => FlSpot(i.toDouble(), _asDouble(dailySeries[i][key])),
        ),
        isCurved: dailySeries.length > 2,
        preventCurveOverShooting: true,
        color: color,
        barWidth: 2.4,
        isStrokeCapRound: true,
        dotData: FlDotData(show: dailySeries.length <= 14),
        belowBarData: BarAreaData(
          show: fill,
          color: color.withValues(alpha: 0.12),
        ),
      );
    }

    if (_showTotalSeries) bars.add(makeBar('total', totalColor, fill: true));
    if (_showClientSeries) bars.add(makeBar('client', clientColor));
    if (_showCrudSeries) bars.add(makeBar('crud', crudColor));
    if (_showRemUpdateSeries) bars.add(makeBar('reminders_update', remColor));

    double maxY = 10;
    for (final d in dailySeries) {
      for (final m in seriesMeta) {
        final v = _asDouble(d[m['key']]);
        if (v > maxY) maxY = v;
      }
    }
    maxY = (maxY * 1.18).ceilToDouble();

    final labelStep = dailySeries.isEmpty
        ? 1
        : (dailySeries.length / 5).ceil().clamp(1, 30);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Daily Activity Trend',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _seriesToggleChip('Total', totalColor, _showTotalSeries, (v) {
                setState(() => _showTotalSeries = v);
              }),
              _seriesToggleChip('Client', clientColor, _showClientSeries, (v) {
                setState(() => _showClientSeries = v);
              }),
              _seriesToggleChip('CRUD', crudColor, _showCrudSeries, (v) {
                setState(() => _showCrudSeries = v);
              }),
              _seriesToggleChip('Rem Updates', remColor, _showRemUpdateSeries, (v) {
                setState(() => _showRemUpdateSeries = v);
              }),
            ],
          ),
          const SizedBox(height: 16),
          if (dailySeries.isEmpty || bars.isEmpty)
            const SizedBox(
              height: 180,
              child: Center(child: Text('No series data to display.')),
            )
          else
            SizedBox(
              height: 210,
              child: LineChart(
                LineChartData(
                  minY: 0,
                  maxY: maxY,
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    getDrawingHorizontalLine: (value) => FlLine(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.06),
                      strokeWidth: 1,
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                      getTooltipColor: (_) =>
                          isDark ? const Color(0xFF262626) : const Color(0xFF1F1F1F),
                      getTooltipItems: (spots) => spots.map((spot) {
                        final idx = spot.x.toInt();
                        final dateStr = idx >= 0 && idx < dailySeries.length
                            ? dailySeries[idx]['date']?.toString() ?? ''
                            : '';
                        final metaKey = spot.barIndex < seriesMeta.length
                            ? seriesMeta[spot.barIndex]['key']?.toString() ?? ''
                            : '';
                        final label = metaKey == 'reminders_update'
                            ? 'Rem Upd'
                            : metaKey.toUpperCase();
                        return LineTooltipItem(
                          spot.barIndex == 0
                              ? '$dateStr\n$label: ${spot.y.toInt()}'
                              : '$label: ${spot.y.toInt()}',
                          TextStyle(
                            color: spot.bar.color ?? Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 38,
                        getTitlesWidget: (value, meta) {
                          if (value == meta.max) return const SizedBox.shrink();
                          return SideTitleWidget(
                            meta: meta,
                            child: Text(
                              _formatCompact(value.toInt()),
                              style: TextStyle(
                                fontSize: 10,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        interval: 1,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          if (idx < 0 || idx >= dailySeries.length) {
                            return const SizedBox.shrink();
                          }
                          if (idx % labelStep != 0 && idx != dailySeries.length - 1) {
                            return const SizedBox.shrink();
                          }
                          final rawDate = dailySeries[idx]['date']?.toString() ?? '';
                          String label = rawDate;
                          try {
                            label = DateFormat('M/d').format(DateTime.parse(rawDate));
                          } catch (_) {}
                          return SideTitleWidget(
                            meta: meta,
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 10,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  lineBarsData: bars,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _seriesToggleChip(
    String label,
    Color color,
    bool selected,
    ValueChanged<bool> onChanged,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return FilterChip(
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: selected
                  ? Border.all(color: scheme.onPrimary, width: 1.2)
                  : null,
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(fontSize: 11.5)),
        ],
      ),
      selected: selected,
      selectedColor: scheme.primary,
      labelStyle: TextStyle(
        color: selected ? scheme.onPrimary : scheme.onSurface,
        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
      ),
      onSelected: onChanged,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _buildActionDistributionCard(
    BuildContext context,
    List<Map<String, dynamic>> actions,
  ) {
    final palette = _chartPalette(context);
    final topForPie = actions.take(6).toList();
    final otherCount = actions.skip(6).fold<int>(0, (s, a) => s + _asInt(a['count']));
    final pieEntries = [
      ...topForPie.map((a) => {
            'label': a['action']?.toString() ?? 'OTHER',
            'count': _asInt(a['count']),
          }),
      if (otherCount > 0) {'label': 'OTHER', 'count': otherCount},
    ];
    final total = pieEntries.fold<int>(0, (s, e) => s + _asInt(e['count']));

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Action Distribution',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                'Tap row to view logs',
                style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (actions.isEmpty || total == 0)
            const SizedBox(
              height: 140,
              child: Center(child: Text('No events recorded in this period.')),
            )
          else ...[
            SizedBox(
              height: 170,
              child: PieChart(
                PieChartData(
                  sectionsSpace: 2,
                  centerSpaceRadius: 42,
                  sections: List.generate(pieEntries.length, (i) {
                    final cnt = _asInt(pieEntries[i]['count']);
                    final pct = total > 0 ? cnt / total * 100 : 0.0;
                    return PieChartSectionData(
                      value: cnt.toDouble(),
                      color: palette[i % palette.length],
                      radius: 36,
                      title: pct >= 7 ? '${pct.toStringAsFixed(0)}%' : '',
                      titleStyle: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    );
                  }),
                ),
              ),
            ),
            const SizedBox(height: 14),
            ...actions.asMap().entries.map((entry) {
              final idx = entry.key;
              final item = entry.value;
              final act = item['action']?.toString() ?? '';
              final cnt = _asInt(item['count']);
              final pct = _asDouble(item['pct']);
              final color = idx < 6 ? palette[idx % palette.length] : palette.last;
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _jumpToLogs(action: act, highChurn: false),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _prettyAction(act),
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          Text(
                            _formatCompact(cnt),
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 44,
                            child: Text(
                              '${pct.toStringAsFixed(1)}%',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: (pct / 100).clamp(0.0, 1.0),
                          minHeight: 4,
                          backgroundColor: color.withValues(alpha: 0.12),
                          valueColor: AlwaysStoppedAnimation<Color>(color),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildHourlyChartCard(BuildContext context, List<int> hourly, String tzOffset) {
    if (hourly.length != 24) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final peakVal = hourly.fold<int>(0, (m, v) => v > m ? v : m);
    final peakHour = hourly.indexOf(peakVal);
    final primary = Theme.of(context).colorScheme.primary;
    final peakColor = isDark ? Colors.orangeAccent : AppTheme.warning;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Activity by Hour of Day',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                'UTC$tzOffset',
                style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 170,
            child: BarChart(
              BarChartData(
                alignment: BarChartAlignment.spaceAround,
                maxY: (peakVal == 0 ? 10 : peakVal * 1.2),
                borderData: FlBorderData(show: false),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  getDrawingHorizontalLine: (_) => FlLine(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.06),
                    strokeWidth: 1,
                  ),
                ),
                barTouchData: BarTouchData(
                  touchTooltipData: BarTouchTooltipData(
                    getTooltipColor: (_) =>
                        isDark ? const Color(0xFF262626) : const Color(0xFF1F1F1F),
                    getTooltipItem: (group, _, rod, _) {
                      final h = group.x;
                      final hrLabel = '${h.toString().padLeft(2, '0')}:00';
                      return BarTooltipItem(
                        '$hrLabel\n${rod.toY.toInt()} events',
                        const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      );
                    },
                  ),
                ),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 34,
                      getTitlesWidget: (value, meta) {
                        if (value == meta.max) return const SizedBox.shrink();
                        return SideTitleWidget(
                          meta: meta,
                          child: Text(
                            _formatCompact(value.toInt()),
                            style: TextStyle(fontSize: 9.5, color: Theme.of(context).hintColor),
                          ),
                        );
                      },
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 22,
                      getTitlesWidget: (value, meta) {
                        final h = value.toInt();
                        if (h % 4 != 0) return const SizedBox.shrink();
                        return SideTitleWidget(
                          meta: meta,
                          child: Text(
                            '${h}h',
                            style: TextStyle(fontSize: 10, color: Theme.of(context).hintColor),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                barGroups: List.generate(24, (h) {
                  return BarChartGroupData(
                    x: h,
                    barRods: [
                      BarChartRodData(
                        toY: hourly[h].toDouble(),
                        width: 7,
                        color: h == peakHour && peakVal > 0
                            ? peakColor
                            : primary.withValues(alpha: 0.78),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeekdayChartCard(BuildContext context, List<int> weekday) {
    if (weekday.length != 7) return const SizedBox.shrink();
    const labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final peakVal = weekday.fold<int>(0, (m, v) => v > m ? v : m);
    final peakDay = weekday.indexOf(peakVal);
    final color = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final peakColor = AppTheme.successColor(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Activity by Day of Week',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 165,
            child: BarChart(
              BarChartData(
                alignment: BarChartAlignment.spaceAround,
                maxY: (peakVal == 0 ? 10 : peakVal * 1.2),
                borderData: FlBorderData(show: false),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  getDrawingHorizontalLine: (_) => FlLine(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.06),
                    strokeWidth: 1,
                  ),
                ),
                barTouchData: BarTouchData(
                  touchTooltipData: BarTouchTooltipData(
                    getTooltipColor: (_) =>
                        isDark ? const Color(0xFF262626) : const Color(0xFF1F1F1F),
                    getTooltipItem: (group, _, rod, _) => BarTooltipItem(
                      '${labels[group.x]}\n${rod.toY.toInt()} events',
                      const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 34,
                      getTitlesWidget: (value, meta) {
                        if (value == meta.max) return const SizedBox.shrink();
                        return SideTitleWidget(
                          meta: meta,
                          child: Text(
                            _formatCompact(value.toInt()),
                            style: TextStyle(fontSize: 9.5, color: Theme.of(context).hintColor),
                          ),
                        );
                      },
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 22,
                      getTitlesWidget: (value, meta) {
                        final d = value.toInt();
                        if (d < 0 || d >= 7) return const SizedBox.shrink();
                        return SideTitleWidget(
                          meta: meta,
                          child: Text(
                            labels[d],
                            style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                barGroups: List.generate(7, (d) {
                  return BarChartGroupData(
                    x: d,
                    barRods: [
                      BarChartRodData(
                        toY: weekday[d].toDouble(),
                        width: 22,
                        color: d == peakDay && peakVal > 0 ? peakColor : color,
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetaFooter(BuildContext context, Map<String, dynamic> kpis) {
    final range = _asMap(kpis['date_range']);
    final minTs = range['min_ts'];
    final maxTs = range['max_ts'];
    if (minTs == null || maxTs == null) return const SizedBox.shrink();
    final fmt = DateFormat('MMM d, yyyy');
    final minDt = _parseTs(minTs);
    final maxDt = _parseTs(maxTs);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Center(
        child: Text(
          'Data span: ${minDt != null ? fmt.format(minDt) : ''} – ${maxDt != null ? fmt.format(maxDt) : ''}',
          style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
        ),
      ),
    );
  }

  // ==================== TAB 2: INSIGHTS ====================

  Widget _buildInsightsTab(BuildContext context) {
    if (_isLoadingSummary && _summary == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_summaryError != null && _summary == null) {
      return _buildErrorState(context, _summaryError!, _fetchSummary);
    }
    final data = _summary;
    if (data == null) return const SizedBox.shrink();

    final lifecycle = _asMap(data['lifecycle']);
    final nav = _asMap(data['navigation']);
    final remHealth = _asMap(data['reminders_health']);
    final memInsight = _asMap(data['memories_insight']);
    final txInsight = _asMap(data['transactions_insight']);
    final platforms = _asList(data['platforms']).map(_asMap).toList();
    final leaderboard = _asList(data['user_leaderboard']).map(_asMap).toList();

    return RefreshIndicator(
      onRefresh: () => _fetchSummary(refresh: true),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          _buildLifecycleCard(context, lifecycle),
          const SizedBox(height: 16),
          _buildNavigationCard(context, nav),
          const SizedBox(height: 16),
          _buildReminderHealthCard(context, remHealth),
          const SizedBox(height: 16),
          _buildMemoryAndFinanceCard(context, memInsight, txInsight, platforms),
          const SizedBox(height: 16),
          _buildLeaderboardCard(context, leaderboard),
        ],
      ),
    );
  }

  Widget _buildLifecycleCard(BuildContext context, Map<String, dynamic> lifecycle) {
    final entities = [
      {'key': 'memories', 'label': 'Memories', 'icon': Icons.sticky_note_2_outlined},
      {'key': 'reminders', 'label': 'Reminders', 'icon': Icons.alarm_rounded},
      {'key': 'transactions', 'label': 'Transactions', 'icon': Icons.account_balance_wallet_outlined},
      {'key': 'categories', 'label': 'Categories', 'icon': Icons.category_outlined},
    ];
    final createColor = AppTheme.successColor(context);
    final updateColor = Theme.of(context).brightness == Brightness.dark
        ? Colors.orangeAccent
        : AppTheme.warning;
    final deleteColor = AppTheme.errorColor(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Entity CRUD Lifecycle',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _legendDot('Created', createColor),
              const SizedBox(width: 12),
              _legendDot('Updated', updateColor),
              const SizedBox(width: 12),
              _legendDot('Deleted', deleteColor),
            ],
          ),
          const SizedBox(height: 14),
          ...entities.map((e) {
            final row = _asMap(lifecycle[e['key']]);
            final c = _asInt(row['created']);
            final u = _asInt(row['updated']);
            final d = _asInt(row['deleted']);
            final sum = c + u + d;
            final uRatio = _asDouble(row['update_to_create_ratio']);
            final dRatio = _asDouble(row['delete_to_create_ratio']);

            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(e['icon'] as IconData, size: 16, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          e['label'] as String,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                        ),
                      ),
                      Text(
                        'U:C ${uRatio.toStringAsFixed(1)}x  ·  D:C ${(dRatio * 100).toStringAsFixed(0)}%',
                        style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      height: 10,
                      child: sum == 0
                          ? Container(color: Theme.of(context).hintColor.withValues(alpha: 0.15))
                          : Row(
                              children: [
                                if (c > 0) Expanded(flex: c, child: Container(color: createColor)),
                                if (u > 0) Expanded(flex: u, child: Container(color: updateColor)),
                                if (d > 0) Expanded(flex: d, child: Container(color: deleteColor)),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Created: $c   ·   Updated: $u   ·   Deleted: $d',
                    style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _legendDot(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11)),
      ],
    );
  }

  Widget _buildNavigationCard(BuildContext context, Map<String, dynamic> nav) {
    final destinations = _asList(nav['top_destinations']).map(_asMap).toList();
    final transitions = _asList(nav['top_transitions']).map(_asMap).toList();
    final totalDest = destinations.fold<int>(0, (s, d) => s + _asInt(d['count']));
    final palette = _chartPalette(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Screen Navigation Telemetry',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          if (destinations.isEmpty)
            Text('No screen switch logs in this window.', style: TextStyle(color: Theme.of(context).hintColor))
          else ...[
            const Text(
              'Most Visited Destinations',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            ...destinations.asMap().entries.map((entry) {
              final i = entry.key;
              final d = entry.value;
              final cnt = _asInt(d['count']);
              final frac = totalDest > 0 ? cnt / totalDest : 0.0;
              final color = palette[i % palette.length];
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(d['screen']?.toString() ?? '', style: const TextStyle(fontSize: 12.5)),
                        Text(
                          '$cnt (${(frac * 100).toStringAsFixed(1)}%)',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: frac.clamp(0.0, 1.0),
                        minHeight: 6,
                        backgroundColor: color.withValues(alpha: 0.14),
                        valueColor: AlwaysStoppedAnimation<Color>(color),
                      ),
                    ),
                  ],
                ),
              );
            }),
            if (transitions.isNotEmpty) ...[
              const Divider(height: 24),
              const Text(
                'Top Navigation Flows',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: transitions.take(8).map((t) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Text(
                      '${t['transition']}  (${_asInt(t['count'])})',
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
                    ),
                  );
                }).toList(),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildReminderHealthCard(BuildContext context, Map<String, dynamic> remHealth) {
    final sampled = _asInt(remHealth['sampled_updates']);
    final statuses = _asList(remHealth['statuses']).map(_asMap).toList();
    final recurring = _asInt(remHealth['recurring']);
    final oneOff = _asInt(remHealth['one_off']);
    final completed = _asInt(remHealth['completed']);
    final open = _asInt(remHealth['open']);
    final withPush = _asInt(remHealth['with_push_sent']);
    final churned = _asList(remHealth['top_churned_records']).map(_asMap).toList();
    final warnColor = Theme.of(context).brightness == Brightness.dark
        ? Colors.orangeAccent
        : AppTheme.warning;
    final errColor = AppTheme.errorColor(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Reminder Churn & Health',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                '$sampled updates',
                style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (sampled == 0)
            Text('No reminder updates in this period.', style: TextStyle(color: Theme.of(context).hintColor))
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ...statuses.map((s) => _metricPill(
                      context,
                      'Status: ${s['status']}',
                      _formatCompact(_asInt(s['count'])),
                      Theme.of(context).colorScheme.primary,
                    )),
                _metricPill(context, 'Recurring', _formatCompact(recurring), const Color(0xFF0284C7)),
                _metricPill(context, 'One-off', _formatCompact(oneOff), const Color(0xFF7C3AED)),
                _metricPill(context, 'Completed', _formatCompact(completed), AppTheme.successColor(context)),
                _metricPill(context, 'Open', _formatCompact(open), warnColor),
                _metricPill(
                  context,
                  'With Push',
                  '${sampled > 0 ? ((withPush / sampled) * 100).toStringAsFixed(0) : 0}%',
                  warnColor,
                ),
              ],
            ),
            if (churned.isNotEmpty) ...[
              const Divider(height: 24),
              const Text(
                'Top Updated Reminders (Highest Revision)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ...churned.take(5).map((r) {
                final ver = _asInt(r['max_version']);
                final isNoisy = ver >= 50;
                final badgeColor = isNoisy ? errColor : warnColor;
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _jumpToLogs(
                    action: 'UPDATE_REMINDERS',
                    search: r['record_id']?.toString() ?? '',
                    highChurn: false,
                  ),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: badgeColor.withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'v$ver',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: badgeColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                r['task_name']?.toString() ?? 'Untitled',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                              ),
                              Text(
                                '${_asInt(r['update_count'])} updates · ${r['status']}'
                                '${r['is_recurring'] == true ? ' · recurring' : ''}'
                                ' · ${_formatRelative(r['last_updated'])}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded, size: 18),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ],
        ],
      ),
    );
  }

  Widget _metricPill(BuildContext context, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(10),
      ),
      child: RichText(
        text: TextSpan(
          style: DefaultTextStyle.of(context).style.copyWith(fontSize: 11.5),
          children: [
            TextSpan(text: '$label: '),
            TextSpan(
              text: value,
              style: TextStyle(fontWeight: FontWeight.bold, color: color),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMemoryAndFinanceCard(
    BuildContext context,
    Map<String, dynamic> memInsight,
    Map<String, dynamic> txInsight,
    List<Map<String, dynamic>> platforms,
  ) {
    final sources = _asList(memInsight['sources']).map(_asMap).toList();
    final totalMem = sources.fold<int>(0, (s, x) => s + _asInt(x['count']));
    final txTypes = _asList(txInsight['types']).map(_asMap).toList();
    final topCats = _asList(txInsight['top_categories']).map(_asMap).toList();
    final maxCatCnt = topCats.isEmpty ? 1 : _asInt(topCats.first['count']);
    final expenseVol = _asDouble(txInsight['created_expense_volume']);
    final palette = _chartPalette(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Memories, Finance & Platforms',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          // Memory capture source bar
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Memory Input Mode', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              Text(
                '${_asInt(memInsight['starred_count'])} starred',
                style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (totalMem == 0)
            Text('No memories created in this window.', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor))
          else ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 10,
                child: Row(
                  children: sources.asMap().entries.map((e) {
                    return Expanded(
                      flex: _asInt(e.value['count']).clamp(1, 100000),
                      child: Container(color: palette[e.key % palette.length]),
                    );
                  }).toList(),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 10,
              children: sources.asMap().entries.map((e) {
                final cnt = _asInt(e.value['count']);
                final pct = (cnt / totalMem * 100).toStringAsFixed(1);
                return _legendDot(
                  '${e.value['source']}: $cnt ($pct%)',
                  palette[e.key % palette.length],
                );
              }).toList(),
            ),
          ],
          const Divider(height: 24),
          // Transactions breakdown
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Created Transactions', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              if (expenseVol > 0)
                Text(
                  'Logged Exp: ${NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0).format(expenseVol)}',
                  style: TextStyle(fontSize: 11.5, color: AppTheme.errorColor(context), fontWeight: FontWeight.w600),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (txTypes.isEmpty)
            Text('No transactions created in this window.', style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor))
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: txTypes.asMap().entries.map((e) {
                return _metricPill(
                  context,
                  e.value['type'].toString().toUpperCase(),
                  '${_asInt(e.value['count'])}',
                  palette[e.key % palette.length],
                );
              }).toList(),
            ),
          if (topCats.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('Top Logged Expense Categories', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            ...topCats.take(6).map((c) {
              final cnt = _asInt(c['count']);
              final frac = maxCatCnt > 0 ? cnt / maxCatCnt : 0.0;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            c['category']?.toString() ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        Text('$cnt', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      ],
                    ),
                    const SizedBox(height: 2),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: frac.clamp(0.0, 1.0),
                        minHeight: 5,
                        backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (platforms.isNotEmpty) ...[
            const Divider(height: 24),
            const Text('Launch Platforms', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: platforms.map((p) => _metricPill(
                context,
                p['platform'].toString(),
                '${_asInt(p['count'])}',
                const Color(0xFF00838F),
              )).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLeaderboardCard(BuildContext context, List<Map<String, dynamic>> leaderboard) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'User Activity Leaderboard',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                'Tap user to filter',
                style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (leaderboard.isEmpty)
            Text('No user activity found.', style: TextStyle(color: Theme.of(context).hintColor))
          else
            ...leaderboard.asMap().entries.map((entry) {
              final rank = entry.key + 1;
              final u = entry.value;
              final uid = u['user_id']?.toString() ?? '';
              final label = u['label']?.toString() ?? 'User';
              final email = u['email']?.toString() ?? '';
              final cnt = _asInt(u['count']);
              final pct = _asDouble(u['pct']);
              final isSelected = _selectedUserId == uid;
              final initial = label.isNotEmpty ? label[0].toUpperCase() : '?';

              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _setUserFilter(isSelected ? null : uid),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? primary.withValues(alpha: 0.12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected
                          ? primary.withValues(alpha: 0.4)
                          : Theme.of(context).dividerColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          SizedBox(
                            width: 22,
                            child: Text(
                              '#$rank',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                          ),
                          CircleAvatar(
                            radius: 16,
                            backgroundColor: uid == 'system'
                                ? Colors.blueGrey.withValues(alpha: 0.2)
                                : primary.withValues(alpha: 0.16),
                            child: uid == 'system'
                                ? const Icon(Icons.dns_rounded, size: 15)
                                : Text(
                                    initial,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: primary,
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                ),
                                if (email.isNotEmpty)
                                  Text(
                                    email,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
                                  ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                _formatCompact(cnt),
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                              ),
                              Text(
                                '${pct.toStringAsFixed(1)}%',
                                style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: (pct / 100).clamp(0.0, 1.0),
                          minHeight: 4,
                          backgroundColor: primary.withValues(alpha: 0.12),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'L:${_asInt(u['launches'])} · C:${_asInt(u['creates'])} · U:${_asInt(u['updates'])} · D:${_asInt(u['deletes'])}',
                            style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
                          ),
                          Text(
                            _formatRelative(u['last_active']),
                            style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  // ==================== TAB 3: LOGS EXPLORER ====================

  Widget _buildLogsTab(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  onChanged: _onSearchChanged,
                  decoration: InputDecoration(
                    hintText: 'Search task, text, ID, user...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _searchController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              _fetchLogs(reset: true);
                            },
                          )
                        : null,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Sort logs',
                initialValue: _selectedSort,
                onSelected: (v) {
                  setState(() => _selectedSort = v);
                  _fetchLogs(reset: true);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'newest', child: Text('Newest First')),
                  PopupMenuItem(value: 'oldest', child: Text('Oldest First')),
                  PopupMenuItem(value: 'highest_version', child: Text('Highest Version')),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF1E1E1E)
                        : Colors.black.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.sort_rounded,
                    size: 20,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(
                  label: const Text('v≥10 Churn', style: TextStyle(fontSize: 12)),
                  selected: _highChurnOnly,
                  selectedColor: Theme.of(context).colorScheme.primary,
                  checkmarkColor: Theme.of(context).colorScheme.onPrimary,
                  labelStyle: TextStyle(
                    color: _highChurnOnly
                        ? Theme.of(context).colorScheme.onPrimary
                        : Theme.of(context).colorScheme.onSurface,
                    fontWeight: _highChurnOnly ? FontWeight.bold : FontWeight.normal,
                  ),
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) {
                    setState(() => _highChurnOnly = v);
                    _fetchLogs(reset: true);
                  },
                ),
              ),
              ..._logActionFilters.map((f) {
                final val = f['value']!;
                final isSelected = _selectedLogAction == val;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: Text(f['label']!, style: const TextStyle(fontSize: 12)),
                    selected: isSelected,
                    selectedColor: Theme.of(context).colorScheme.primary,
                    checkmarkColor: Theme.of(context).colorScheme.onPrimary,
                    labelStyle: TextStyle(
                      color: isSelected
                          ? Theme.of(context).colorScheme.onPrimary
                          : Theme.of(context).colorScheme.onSurface,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      setState(() => _selectedLogAction = val);
                      _fetchLogs(reset: true);
                    },
                  ),
                );
              }),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _isLoadingLogs
                    ? 'Loading logs...'
                    : 'Showing ${_logs.length} of ${_formatCompact(_totalLogsCount)} matches',
                style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
              ),
              if (_selectedUserId != null || _selectedLogAction != 'ALL' || _highChurnOnly || _searchController.text.isNotEmpty)
                GestureDetector(
                  onTap: () {
                    _searchController.clear();
                    setState(() {
                      _selectedLogAction = 'ALL';
                      _highChurnOnly = false;
                      _selectedUserId = null;
                    });
                    _fetchSummary();
                    _fetchLogs(reset: true);
                  },
                  child: Text(
                    'Clear filters',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(child: _buildLogsList(context)),
      ],
    );
  }

  Widget _buildLogsList(BuildContext context) {
    if (_isLoadingLogs && _logs.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_logsError != null && _logs.isEmpty) {
      return _buildErrorState(context, _logsError!, () => _fetchLogs(reset: true));
    }
    if (_logs.isEmpty) {
      return Center(
        child: Text(
          'No audit logs match the selected filters.',
          style: TextStyle(color: Theme.of(context).hintColor),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _fetchLogs(reset: true),
      child: ListView.builder(
        controller: _logsScrollController,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: _logs.length + (_isLoadingMoreLogs ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= _logs.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          final item = _logs[index];
          return _buildLogCard(context, item);
        },
      ),
    );
  }

  Widget _buildLogCard(BuildContext context, Map<String, dynamic> item) {
    final action = item['action_performed']?.toString() ?? 'UNKNOWN';
    final color = _actionColor(context, action);
    final icon = _actionIcon(action);
    final version = _asInt(item['version']);
    final isHighChurn = version >= 10;
    final summaryLine = item['summary_line']?.toString() ?? action;
    final userLabel = item['user_label']?.toString() ?? 'System';
    final ts = item['timestamp'];

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showLogDetailSheet(context, item),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            action,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: color,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (version > 1)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: (isHighChurn ? AppTheme.errorColor(context) : Colors.grey)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'v$version',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isHighChurn ? AppTheme.errorColor(context) : null,
                              ),
                            ),
                          ),
                        const Spacer(),
                        Text(
                          _formatRelative(ts),
                          style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      summaryLine,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.person_outline_rounded, size: 12, color: Theme.of(context).hintColor),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            userLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                          ),
                        ),
                        if (item['had_embedding'] == true)
                          Text(
                            '768-dim vec omitted',
                            style: TextStyle(
                              fontSize: 10,
                              fontStyle: FontStyle.italic,
                              color: Theme.of(context).hintColor,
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
    );
  }

  void _showLogDetailSheet(BuildContext context, Map<String, dynamic> item) {
    final action = item['action_performed']?.toString() ?? 'UNKNOWN';
    final color = _actionColor(context, action);
    final content = _asMap(item['content']);
    final prettyJson = const JsonEncoder.withIndent('  ').convert(content);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.68,
          maxChildSize: 0.92,
          minChildSize: 0.4,
          builder: (_, scrollCtrl) {
            return ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        action,
                        style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text('v${_asInt(item['version'])}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Copy JSON',
                      icon: const Icon(Icons.copy_rounded, size: 20),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: prettyJson));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Payload JSON copied')),
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _detailMetaRow('Audit ID', item['audit_id']?.toString() ?? 'N/A'),
                _detailMetaRow('Timestamp', _formatExact(item['timestamp'])),
                _detailMetaRow(
                  'User',
                  '${item['user_label']}'
                      '${(item['user_email']?.toString().isNotEmpty ?? false) ? ' (${item['user_email']})' : ''}',
                ),
                _detailMetaRow('User ID', item['user_id']?.toString() ?? 'system'),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.filter_alt_outlined, size: 16),
                      label: const Text('Filter this action'),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        setState(() => _selectedLogAction = action);
                        _fetchLogs(reset: true);
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.person_search_outlined, size: 16),
                      label: const Text('Filter this user'),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        final uid = item['user_id']?.toString();
                        _setUserFilter(uid);
                      },
                    ),
                  ],
                ),
                const Divider(height: 24),
                if (content.isNotEmpty) ...[
                  const Text('Structured Fields', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 8),
                  ...content.entries.map((e) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 124,
                            child: Text(
                              e.key,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                          ),
                          Expanded(
                            child: SelectableText(
                              e.value == null ? 'null' : e.value.toString(),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 24),
                ],
                const Text('Raw JSON Payload', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF1A1A1A)
                        : Colors.black.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    prettyJson,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _detailMetaRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 82,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== TAB 4: HEALTH & ERRORS ====================

  String _formatDuration(dynamic raw) {
    if (raw == null) return '—';
    final ms = _asInt(raw);
    if (ms >= 1000) return '${(ms / 1000).toStringAsFixed(2)}s';
    return '${ms}ms';
  }

  Color _opStatusColor(BuildContext context, String status) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    switch (status.toLowerCase()) {
      case 'success':
        return AppTheme.successColor(context);
      case 'fallback':
        return isDark ? Colors.orangeAccent : AppTheme.warning;
      default:
        return AppTheme.errorColor(context);
    }
  }

  IconData _opStatusIcon(String status) {
    switch (status.toLowerCase()) {
      case 'success':
        return Icons.check_circle_outline_rounded;
      case 'fallback':
        return Icons.sync_problem_rounded;
      default:
        return Icons.error_outline_rounded;
    }
  }

  Widget _buildHealthTab(BuildContext context) {
    if (_isLoadingHealth && _health == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_healthError != null && _health == null) {
      return _buildErrorState(context, _healthError!, () {
        _fetchHealth(refresh: true);
        _fetchOperationLogs(reset: true);
      });
    }
    final data = _health;
    if (data == null) return const SizedBox.shrink();

    if (data['table_missing'] == true) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: _cardDecoration(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.storage_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 12),
                const Text(
                  'operation_logs Table Not Found',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  data['message']?.toString() ??
                      'Run memory_backend/sql/create_operation_logs.sql in the Supabase SQL Editor to start tracking backend successes, failures, fallbacks, and latencies.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Theme.of(context).hintColor),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: () {
                    _fetchHealth(refresh: true);
                    _fetchOperationLogs(reset: true);
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Check Again'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final kpis = _asMap(data['kpis']);
    final perOp = _asList(data['per_operation']).map(_asMap).toList();
    final dailySeries = _asList(data['daily_series']).map(_asMap).toList();
    final topErrors = _asList(data['top_error_types']).map(_asMap).toList();

    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([
          _fetchHealth(refresh: true),
          _fetchOperationLogs(reset: true),
        ]);
      },
      child: ListView(
        controller: _healthScrollController,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (_isLoadingHealth)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: LinearProgressIndicator(minHeight: 2.5),
            ),
          _buildHealthKpiGrid(context, kpis),
          const SizedBox(height: 16),
          _buildHealthDailyChart(context, dailySeries),
          const SizedBox(height: 16),
          _buildPerOperationCard(context, perOp),
          if (topErrors.isNotEmpty) ...[
            const SizedBox(height: 16),
            _buildTopErrorTypesCard(context, topErrors),
          ],
          const SizedBox(height: 16),
          _buildOperationLogsSection(context),
        ],
      ),
    );
  }

  Widget _buildHealthKpiGrid(BuildContext context, Map<String, dynamic> kpis) {
    final total = _asInt(kpis['total']);
    final failed = _asInt(kpis['failed']);
    final fallback = _asInt(kpis['fallback']);
    final rate = _asDouble(kpis['success_rate']);
    final groq429 = _asInt(kpis['groq_429_count']);
    final avgDur = kpis['avg_duration_ms'];
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warnColor = isDark ? Colors.orangeAccent : AppTheme.warning;

    final cards = [
      _KpiData(
        label: 'Reliability Rate',
        value: total == 0 ? '—' : '${rate.toStringAsFixed(1)}%',
        subtitle: '$total total tracked ops',
        icon: Icons.verified_outlined,
        color: failed > 0 && rate < 95 ? warnColor : AppTheme.successColor(context),
      ),
      _KpiData(
        label: 'Failures',
        value: _formatCompact(failed),
        subtitle: total == 0 ? 'No data yet' : '${_asDouble(kpis['failure_rate']).toStringAsFixed(1)}% fail rate',
        icon: Icons.error_outline_rounded,
        color: failed > 0 ? AppTheme.errorColor(context) : AppTheme.successColor(context),
        onTap: failed > 0
            ? () {
                setState(() => _selectedOpStatus = 'failed');
                _fetchOperationLogs(reset: true);
              }
            : null,
      ),
      _KpiData(
        label: 'Fallbacks / 429s',
        value: _formatCompact(fallback),
        subtitle: '$groq429 Groq 429 event${groq429 == 1 ? '' : 's'}',
        icon: Icons.sync_problem_rounded,
        color: warnColor,
        onTap: fallback > 0
            ? () {
                setState(() => _selectedOpStatus = 'fallback');
                _fetchOperationLogs(reset: true);
              }
            : null,
      ),
      _KpiData(
        label: 'Avg Latency',
        value: _formatDuration(avgDur),
        subtitle: 'Across timed ops',
        icon: Icons.timer_outlined,
        color: const Color(0xFF0284C7),
      ),
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 1.5,
      ),
      itemCount: cards.length,
      itemBuilder: (context, idx) => _buildKpiCard(context, cards[idx]),
    );
  }

  Widget _buildHealthDailyChart(BuildContext context, List<Map<String, dynamic>> dailySeries) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final okColor = AppTheme.successColor(context);
    final fbColor = isDark ? Colors.orangeAccent : AppTheme.warning;
    final failColor = AppTheme.errorColor(context);

    double maxY = 5;
    for (final d in dailySeries) {
      final s = _asDouble(d['success']) + _asDouble(d['fallback']) + _asDouble(d['failed']);
      if (s > maxY) maxY = s;
    }
    maxY = (maxY * 1.2).ceilToDouble();
    final step = dailySeries.isEmpty ? 1 : (dailySeries.length / 5).ceil().clamp(1, 30);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Daily Operations Health',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _legendDot('Success', okColor),
              const SizedBox(width: 12),
              _legendDot('Fallback', fbColor),
              const SizedBox(width: 12),
              _legendDot('Failed', failColor),
            ],
          ),
          const SizedBox(height: 16),
          if (dailySeries.isEmpty)
            const SizedBox(height: 150, child: Center(child: Text('No operations logged yet.')))
          else
            SizedBox(
              height: 185,
              child: BarChart(
                BarChartData(
                  maxY: maxY,
                  borderData: FlBorderData(show: false),
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.06),
                      strokeWidth: 1,
                    ),
                  ),
                  barTouchData: BarTouchData(
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipColor: (_) =>
                          isDark ? const Color(0xFF262626) : const Color(0xFF1F1F1F),
                      getTooltipItem: (group, _, _, _) {
                        final idx = group.x;
                        if (idx < 0 || idx >= dailySeries.length) return null;
                        final d = dailySeries[idx];
                        return BarTooltipItem(
                          '${d['date']}\nOK: ${_asInt(d['success'])} · FB: ${_asInt(d['fallback'])} · Fail: ${_asInt(d['failed'])}',
                          const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                        );
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 32,
                        getTitlesWidget: (value, meta) {
                          if (value == meta.max) return const SizedBox.shrink();
                          return SideTitleWidget(
                            meta: meta,
                            child: Text(
                              _formatCompact(value.toInt()),
                              style: TextStyle(fontSize: 9.5, color: Theme.of(context).hintColor),
                            ),
                          );
                        },
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 22,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          if (idx < 0 || idx >= dailySeries.length) return const SizedBox.shrink();
                          if (idx % step != 0 && idx != dailySeries.length - 1) {
                            return const SizedBox.shrink();
                          }
                          String lbl = dailySeries[idx]['date']?.toString() ?? '';
                          try {
                            lbl = DateFormat('M/d').format(DateTime.parse(lbl));
                          } catch (_) {}
                          return SideTitleWidget(
                            meta: meta,
                            child: Text(lbl, style: TextStyle(fontSize: 9.5, color: Theme.of(context).hintColor)),
                          );
                        },
                      ),
                    ),
                  ),
                  barGroups: List.generate(dailySeries.length, (i) {
                    final s = _asDouble(dailySeries[i]['success']);
                    final fb = _asDouble(dailySeries[i]['fallback']);
                    final fl = _asDouble(dailySeries[i]['failed']);
                    return BarChartGroupData(
                      x: i,
                      barRods: [
                        BarChartRodData(
                          toY: s + fb + fl,
                          width: dailySeries.length > 20 ? 6 : 12,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                          rodStackItems: [
                            BarChartRodStackItem(0, s, okColor),
                            BarChartRodStackItem(s, s + fb, fbColor),
                            BarChartRodStackItem(s + fb, s + fb + fl, failColor),
                          ],
                        ),
                      ],
                    );
                  }),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPerOperationCard(BuildContext context, List<Map<String, dynamic>> perOp) {
    final okColor = AppTheme.successColor(context);
    final fbColor = Theme.of(context).brightness == Brightness.dark
        ? Colors.orangeAccent
        : AppTheme.warning;
    final failColor = AppTheme.errorColor(context);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Per-Operation Reliability',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
              Text(
                'Tap to filter',
                style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (perOp.isEmpty)
            Text(
              'No operations recorded yet in this window. Once backend endpoints run, stats will appear here automatically.',
              style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor),
            )
          else
            ...perOp.map((item) {
              final op = item['operation']?.toString() ?? 'unknown';
              final s = _asInt(item['success']);
              final fb = _asInt(item['fallback']);
              final fl = _asInt(item['failed']);
              final sum = s + fb + fl;
              final rate = _asDouble(item['success_rate']);
              final selected = _selectedOpFilter == op;

              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  setState(() => _selectedOpFilter = selected ? 'ALL' : op);
                  _fetchOperationLogs(reset: true);
                },
                child: Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: selected
                        ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.1)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected
                          ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.45)
                          : Theme.of(context).dividerColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _prettyAction(op),
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                            ),
                          ),
                          Text(
                            '${rate.toStringAsFixed(1)}%',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5,
                              color: fl > 0 && rate < 95 ? failColor : okColor,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: SizedBox(
                          height: 7,
                          child: sum == 0
                              ? Container(color: Theme.of(context).hintColor.withValues(alpha: 0.15))
                              : Row(
                                  children: [
                                    if (s > 0) Expanded(flex: s, child: Container(color: okColor)),
                                    if (fb > 0) Expanded(flex: fb, child: Container(color: fbColor)),
                                    if (fl > 0) Expanded(flex: fl, child: Container(color: failColor)),
                                  ],
                                ),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'OK: $s  ·  FB: $fb  ·  Fail: $fl',
                            style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                          ),
                          Text(
                            'Avg ${_formatDuration(item['avg_duration_ms'])}',
                            style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildTopErrorTypesCard(BuildContext context, List<Map<String, dynamic>> topErrors) {
    final errColor = AppTheme.errorColor(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Top Error Types',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: topErrors.map((e) => _metricPill(
                  context,
                  e['error_type']?.toString() ?? 'Error',
                  '${_asInt(e['count'])}',
                  errColor,
                )).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildOperationLogsSection(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final statuses = const [
      {'value': 'all', 'label': 'All'},
      {'value': 'failed', 'label': 'Failed'},
      {'value': 'fallback', 'label': 'Fallback'},
      {'value': 'success', 'label': 'Success'},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Operation & Error Logs',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
              ),
            ),
            if (_selectedOpFilter != 'ALL')
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () {
                  setState(() => _selectedOpFilter = 'ALL');
                  _fetchOperationLogs(reset: true);
                },
                icon: const Icon(Icons.close_rounded, size: 14),
                label: Text(_prettyAction(_selectedOpFilter), style: const TextStyle(fontSize: 11.5)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _opSearchController,
          onChanged: _onOpSearchChanged,
          decoration: InputDecoration(
            hintText: 'Search error message, operation, user...',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: _opSearchController.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () {
                      _opSearchController.clear();
                      _fetchOperationLogs(reset: true);
                    },
                  )
                : null,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: statuses.map((st) {
              final val = st['value']!;
              final isSelected = _selectedOpStatus == val;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(
                  label: Text(st['label']!, style: const TextStyle(fontSize: 12)),
                  selected: isSelected,
                  selectedColor: scheme.primary,
                  checkmarkColor: scheme.onPrimary,
                  labelStyle: TextStyle(
                    color: isSelected ? scheme.onPrimary : scheme.onSurface,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  ),
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    setState(() => _selectedOpStatus = val);
                    _fetchOperationLogs(reset: true);
                  },
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _isLoadingOpLogs
              ? 'Loading operation logs...'
              : 'Showing ${_opLogs.length} of ${_formatCompact(_totalOpLogsCount)} entries',
          style: TextStyle(fontSize: 11.5, color: Theme.of(context).hintColor),
        ),
        const SizedBox(height: 8),
        if (_isLoadingOpLogs && _opLogs.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_opLogsError != null && _opLogs.isEmpty)
          _buildErrorState(context, _opLogsError!, () => _fetchOperationLogs(reset: true))
        else if (_opLogs.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                'No operation logs match the selected filters.',
                style: TextStyle(color: Theme.of(context).hintColor),
              ),
            ),
          )
        else ...[
          ..._opLogs.map((item) => _buildOperationLogCard(context, item)),
          if (_isLoadingMoreOpLogs)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
        ],
      ],
    );
  }

  Widget _buildOperationLogCard(BuildContext context, Map<String, dynamic> item) {
    final status = item['status']?.toString() ?? 'failed';
    final op = item['operation']?.toString() ?? 'unknown';
    final color = _opStatusColor(context, status);
    final errType = item['error_type']?.toString();
    final errMsg = item['error_message']?.toString();
    final userLabel = item['user_label']?.toString() ?? 'System';
    final dur = item['duration_ms'];

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showOperationDetailSheet(context, item),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(_opStatusIcon(status), size: 18, color: color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            status.toUpperCase(),
                            style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold, color: color),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _prettyAction(op),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(
                          _formatRelative(item['timestamp']),
                          style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
                        ),
                      ],
                    ),
                    if (errMsg != null && errMsg.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        '${errType != null ? '$errType: ' : ''}$errMsg',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: color),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.person_outline_rounded, size: 12, color: Theme.of(context).hintColor),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            userLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: Theme.of(context).hintColor),
                          ),
                        ),
                        if (dur != null)
                          Text(
                            _formatDuration(dur),
                            style: TextStyle(fontSize: 10.5, color: Theme.of(context).hintColor),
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
    );
  }

  void _showOperationDetailSheet(BuildContext context, Map<String, dynamic> item) {
    final status = item['status']?.toString() ?? 'failed';
    final color = _opStatusColor(context, status);
    final pretty = const JsonEncoder.withIndent('  ').convert(item['metadata'] ?? {});
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        minChildSize: 0.35,
        builder: (_, ctrl) => ListView(
          controller: ctrl,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    status.toUpperCase(),
                    style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _prettyAction(item['operation']?.toString() ?? ''),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy Details',
                  icon: const Icon(Icons.copy_rounded, size: 20),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(
                      text: '${item['operation']} [${item['status']}]\n${item['error_type'] ?? ''}: ${item['error_message'] ?? ''}\n$pretty',
                    ));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Operation details copied')),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            _detailMetaRow('Timestamp', _formatExact(item['timestamp'])),
            _detailMetaRow('User', '${item['user_label']}'),
            _detailMetaRow('Latency', _formatDuration(item['duration_ms'])),
            if (item['error_type'] != null)
              _detailMetaRow('Error Type', item['error_type'].toString()),
            if (item['error_message'] != null && item['error_message'].toString().isNotEmpty) ...[
              const Divider(height: 22),
              const Text('Error Message', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: color.withValues(alpha: 0.25)),
                ),
                child: SelectableText(
                  item['error_message'].toString(),
                  style: TextStyle(fontSize: 12.5, color: color),
                ),
              ),
            ],
            const Divider(height: 22),
            const Text('Metadata', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF1A1A1A)
                    : Colors.black.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(pretty, style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState(BuildContext context, String message, VoidCallback onRetry) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 48, color: AppTheme.errorColor(context)),
            const SizedBox(height: 12),
            const Text(
              'Failed to load audit data',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiData {
  final String label;
  final String value;
  final String subtitle;
  final IconData icon;
  final Color color;
  final String? badge;
  final Color? badgeColor;
  final VoidCallback? onTap;

  const _KpiData({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.icon,
    required this.color,
    this.badge,
    this.badgeColor,
    this.onTap,
  });
}
