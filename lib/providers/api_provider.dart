import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:alarm/alarm.dart';
import 'package:home_widget/home_widget.dart';
import '../utils/widget_sync_helper.dart';

class ApiProvider extends ChangeNotifier {
  Future<String?>? _refreshTokenFuture;

  Map<String, String> _buildHeaders(String? token) {
    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
      'X-Timezone-Offset': _getTimezoneOffset(),
    };
  }

  Future<String?> _refreshAccessToken() {
    final inFlight = _refreshTokenFuture;
    if (inFlight != null) return inFlight;

    final future = () async {
      try {
        final response = await Supabase.instance.client.auth.refreshSession();
        return response.session?.accessToken ??
            Supabase.instance.client.auth.currentSession?.accessToken;
      } catch (e) {
        debugPrint('Failed to refresh Supabase session: $e');
        return Supabase.instance.client.auth.currentSession?.accessToken;
      } finally {
        _refreshTokenFuture = null;
      }
    }();

    _refreshTokenFuture = future;
    return future;
  }

  Future<String?> _ensureValidAccessToken() async {
    final session = Supabase.instance.client.auth.currentSession;
    if (session == null) return null;
    if (session.isExpired) {
      return await _refreshAccessToken();
    }
    return session.accessToken;
  }

  Future<String?> _resolveRefreshedToken(String? usedToken) async {
    final currentSession = Supabase.instance.client.auth.currentSession;
    if (currentSession == null) return null;
    if (currentSession.accessToken != usedToken && !currentSession.isExpired) {
      return currentSession.accessToken;
    }
    return await _refreshAccessToken();
  }

  Future<http.Response> _authorizedRequest(
    Future<http.Response> Function(Map<String, String> headers) sendRequest,
  ) async {
    final token = await _ensureValidAccessToken();
    var response = await sendRequest(_buildHeaders(token));
    if (response.statusCode == 401 &&
        Supabase.instance.client.auth.currentSession != null) {
      final freshToken = await _resolveRefreshedToken(token);
      if (freshToken != null && freshToken != token) {
        response = await sendRequest(_buildHeaders(freshToken));
      }
    }
    return response;
  }

  String? get currentSessionToken => Supabase.instance.client.auth.currentSession?.accessToken;

  Future<http.StreamedResponse> _authorizedMultipartUpload(
    Uri uri,
    String filePath,
  ) async {
    Future<http.StreamedResponse> sendOnce(String? token) async {
      final request = http.MultipartRequest('POST', uri);
      if (token != null) {
        request.headers['Authorization'] = 'Bearer $token';
      }
      request.files.add(await http.MultipartFile.fromPath('file', filePath));
      request.fields['timezone_offset'] = _getTimezoneOffset();
      return request.send().timeout(const Duration(seconds: 30));
    }

    final token = await _ensureValidAccessToken();
    var response = await sendOnce(token);
    if (response.statusCode == 401 &&
        Supabase.instance.client.auth.currentSession != null) {
      await response.stream.drain();
      final freshToken = await _resolveRefreshedToken(token);
      if (freshToken != null && freshToken != token) {
        response = await sendOnce(freshToken);
      }
    }
    return response;
  }

  // Use 10.0.2.2 for Android emulators, otherwise 127.0.0.1
  String get _localUrl {
    try {
      if (Platform.isAndroid) return "http://10.0.2.2:8000/api";
    } catch (_) {}
    return "http://127.0.0.1:8000/api";
  }
  
  final String _cloudUrl = "https://memappbackend.onrender.com/api";
  
  late String baseUrl = _localUrl; // Default to local backend

  bool isLoading = false;
  String? error;

  List<dynamic> memories = [];
  int totalMemoriesCount = 0;
  bool isSyncingOlderMemories = false;
  List<dynamic> reminders = [];
  List<dynamic> transactions = [];
  List<dynamic> chatHistory = [];
  List<dynamic> expenseCategories = [];
  List<dynamic> notifications = [];
  int totalNotificationsCount = 0;
  int unreadNotificationsCount = 0;
  bool isLoadingNotifications = false;
  String? notificationsError;
  Future<void>? initFuture;
  String connectionStatus = "Initializing Katch...";
  static const int dailyChatLimit = 5;
  int remainingChats = dailyChatLimit;
  bool isSendingChat = false;

  String _getTimezoneOffset() {
    final offset = DateTime.now().timeZoneOffset;
    final hours = offset.inHours.abs().toString().padLeft(2, '0');
    final minutes = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
    final sign = offset.isNegative ? '-' : '+';
    return '$sign$hours:$minutes';
  }

  ApiProvider() {
    initFuture = _initializeConnectivity();
  }

  bool isTutorialActive = false;
  bool showTimezonePrompt = false;
  String newTimezoneOffset = "";
  bool isAdmin = false;

  void setTutorialActive(bool active) {
    isTutorialActive = active;
    notifyListeners();
  }

  Future<void> _initializeConnectivity() async {
    _setLoading(true);
    error = null;
    connectionStatus = "Checking server connectivity...";
    
    final prefs = await SharedPreferences.getInstance();
    final currentTz = _getTimezoneOffset();
    final savedTz = prefs.getString('last_known_timezone');
    if (savedTz != null && savedTz != currentTz) {
      showTimezonePrompt = true;
      newTimezoneOffset = currentTz;
    } else if (savedTz == null) {
      await prefs.setString('last_known_timezone', currentTz);
    }
    
    final user = Supabase.instance.client.auth.currentUser;
    final metadata = user?.userMetadata ?? {};
    isTutorialActive = !(metadata['has_seen_initial_onboarding'] == true);
    
    notifyListeners();
    
    Future<bool> checkHealth(String url, {int timeoutMs = 5000}) async {
      try {
        final response = await http.get(Uri.parse('$url/health')).timeout(Duration(milliseconds: timeoutMs));
        return response.statusCode == 200;
      } catch (_) {
        return false;
      }
    }

    // Ping cloud first
    bool isCloudAlive = await checkHealth(_cloudUrl, timeoutMs: 5000);
    
    if (isCloudAlive) {
      baseUrl = _cloudUrl;
      connectionStatus = "Connected to cloud server!";
      print("Connected to CLOUD server at $baseUrl");
    } else {
      // If cloud fails, try local
      bool isLocalAlive = await checkHealth(_localUrl, timeoutMs: 800);
      if (isLocalAlive) {
        baseUrl = _localUrl;
        connectionStatus = "Connected to local server!";
        print("Connected to LOCAL server at $baseUrl");
      } else {
        connectionStatus = "Server unreachable.";
        error = "Cannot access server. Please check your internet connection.";
        _setLoading(false);
        notifyListeners();
        throw Exception(error); // Bubble up so dependent API calls stop
      }
    }
    notifyListeners();
    
    // Only fetch data if we have an active auth session (refreshing expired token first)
    final token = await _ensureValidAccessToken();
    if (token != null) {
      connectionStatus = "Syncing your memory vault...";
      notifyListeners();
      await Future.wait([
        _fetchMemoriesInternal(),
        _fetchRemindersInternal(),
        _fetchTransactionsInternal(),
        _fetchExpenseCategoriesInternal(),
        _fetchNotificationsInternal(),
        fetchChatStatus(),
        fetchUserRole(),
      ]);
    }
    _setLoading(false);
  }

  Future<void> fetchUserRole() async {
    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) {
        isAdmin = false;
        notifyListeners();
        return;
      }
      
      final response = await Supabase.instance.client
          .from('user_roles')
          .select('role')
          .eq('user_id', userId)
          .maybeSingle();
          
      if (response != null && response['role'] == 'admin') {
        isAdmin = true;
      } else {
        isAdmin = false;
      }
      notifyListeners();
    } catch (e) {
      print('Error fetching user role: $e');
      isAdmin = false;
      notifyListeners();
    }
  }

  Future<void> syncRecurringRemindersTimezone() async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/reminders/bulk-update-timezone'),
          headers: headers,
          body: json.encode({'new_timezone_offset': newTimezoneOffset}),
        ),
      );
      if (response.statusCode == 200) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('last_known_timezone', newTimezoneOffset);
        showTimezonePrompt = false;
        notifyListeners();
        await fetchReminders();
      }
    } catch (e) {
      print('Error syncing timezone: $e');
    } finally {
      _setLoading(false);
    }
  }

  Future<void> dismissTimezonePrompt() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('last_known_timezone', newTimezoneOffset);
    showTimezonePrompt = false;
    notifyListeners();
  }

  void clearData() {
    memories.clear();
    totalMemoriesCount = 0;
    isSyncingOlderMemories = false;
    reminders.clear();
    transactions.clear();
    chatHistory.clear();
    expenseCategories.clear();
    notifications.clear();
    totalNotificationsCount = 0;
    unreadNotificationsCount = 0;
    isLoadingNotifications = false;
    notificationsError = null;
    remainingChats = dailyChatLimit;
    isSendingChat = false;
    isAdmin = false;
    Alarm.stopAll();
    notifyListeners();
  }

  Future<String?> createAudioMemory(String filePath) async {
    await initFuture;
    _setLoading(true);
    Future<String?> attemptUpload() async {
      var response = await _authorizedMultipartUpload(
        Uri.parse('$baseUrl/memory'),
        filePath,
      );
      if (response.statusCode == 200) {
        var responseData = await response.stream.bytesToString();
        var jsonResponse = json.decode(responseData);
        
        if (jsonResponse['memory'] != null) memories.insert(0, jsonResponse['memory']);
        if (jsonResponse['reminders'] != null) reminders.addAll(jsonResponse['reminders']);
        if (jsonResponse['transactions'] != null) transactions.addAll(jsonResponse['transactions']);
        
        _syncAlarms();
        notifyListeners();
        return jsonResponse['saved_text'] ?? jsonResponse['transcription'];
      }
      error = "Failed to upload audio (HTTP ${response.statusCode})";
      return null;
    }

    try {
      String? result = await attemptUpload();
      if (result != null) return result;
    } catch (e) {
      if (baseUrl == _localUrl) {
        print('Local audio upload failed, falling back to cloud: $e');
        baseUrl = _cloudUrl;
        try {
          return await attemptUpload();
        } catch (e2) {
          error = e2.toString();
          return null;
        }
      }
      error = e.toString();
      return null;
    } finally {
      _setLoading(false);
    }
  }

  // --- MEMORIES ---
  Future<void> fetchMemories() async {
    await initFuture;
    _setLoading(true);
    await _fetchMemoriesInternal();
    _setLoading(false);
  }

  Future<void> _fetchExpenseCategoriesInternal() async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.get(Uri.parse('$baseUrl/expense_categories'), headers: headers),
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        expenseCategories = data['categories'] ?? [];
        notifyListeners();
      }
    } catch (e) {
      print('Failed to fetch expense categories: $e');
    }
  }

  Future<Map<String, dynamic>> addExpenseCategory(String name) async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/expense_categories'),
          headers: headers,
          body: json.encode({'name': name}),
        ),
      );
      final data = json.decode(response.body);
      if (response.statusCode == 200) {
        expenseCategories.add(data['category']);
        notifyListeners();
        return {'status': 'success'};
      } else {
        return {'status': 'error', 'message': data['detail'] ?? 'Failed to add category'};
      }
    } catch (e) {
      print('Failed to add expense category: $e');
      return {'status': 'error', 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> deleteExpenseCategory(String name) async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(
          Uri.parse('$baseUrl/expense_categories/$name'),
          headers: headers,
        ),
      );
      final data = json.decode(response.body);
      if (response.statusCode == 200) {
        expenseCategories.removeWhere((c) => c['name'] == name);
        notifyListeners();
        return {'status': 'success'};
      } else {
        return {'status': 'error', 'message': data['detail'] ?? 'Failed to delete category'};
      }
    } catch (e) {
      return {'status': 'error', 'message': e.toString()};
    }
  }

  Future<void> _fetchMemoriesInternal() async {
    try {
      // Stage 1: Fetch recent 40 memories for fast startup / first paint
      final response = await _authorizedRequest(
        (headers) => http.get(
          Uri.parse('$baseUrl/memories?limit=40&offset=0'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        memories = data['results'] ?? [];
        totalMemoriesCount = data['total_count'] ?? memories.length;
        notifyListeners();

        // Stage 2: If there are more historical memories, fetch them silently in the background
        if (memories.length < totalMemoriesCount) {
          _fetchRemainingMemoriesSilently(offset: memories.length);
        }
      } else {
        error = "Failed to load memories";
      }
    } catch (e) {
      error = e.toString();
    }
  }

  Future<void> _fetchRemainingMemoriesSilently({required int offset}) async {
    if (isSyncingOlderMemories) return;
    isSyncingOlderMemories = true;
    notifyListeners();

    try {
      final response = await _authorizedRequest(
        (headers) => http.get(
          Uri.parse('$baseUrl/memories?offset=$offset'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final List<dynamic> olderMemories = data['results'] ?? [];

        final existingIds = memories.map((m) => m['id'].toString()).toSet();
        for (var item in olderMemories) {
          if (!existingIds.contains(item['id'].toString())) {
            memories.add(item);
            existingIds.add(item['id'].toString());
          }
        }
        totalMemoriesCount = memories.length;
        notifyListeners();
      }
    } catch (e) {
      print("Silent background sync failed: $e");
    } finally {
      isSyncingOlderMemories = false;
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>> forceExtractReminder(String memoryId) async {
    await initFuture;
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/memories/$memoryId/extract-reminder'),
          headers: headers,
          body: json.encode({'timezone_offset': _getTimezoneOffset()}),
        ),
      );
      final data = json.decode(response.body);
      if (response.statusCode == 200 && data['status'] == 'success') {
        if (data['reminders'] != null) {
          reminders.addAll(data['reminders']);
          _syncAlarms();
        }
        notifyListeners();
      }
      return data;
    } catch (e) {
      return {'status': 'error', 'message': e.toString()};
    }
  }

  Future<Map<String, dynamic>> forceExtractFinance(String memoryId) async {
    await initFuture;
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/memories/$memoryId/extract-finance'),
          headers: headers,
        ),
      );
      final data = json.decode(response.body);
      if (response.statusCode == 200 && data['status'] == 'success') {
        if (data['transactions'] != null) transactions.addAll(data['transactions']);
        notifyListeners();
      }
      return data;
    } catch (e) {
      return {'status': 'error', 'message': e.toString()};
    }
  }


  Future<void> registerFcmToken(String token) async {
    await initFuture;
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/fcm-token'),
          headers: headers,
          body: json.encode({'token': token, 'timezone_offset': _getTimezoneOffset()}),
        ),
      );
      if (response.statusCode != 200) {
        print('Failed to register FCM token: ${response.body}');
      }
    } catch (e) {
      print('Error registering FCM token: $e');
    }
  }

  Future<void> removeFcmToken(String token) async {
    await initFuture;
    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(
          Uri.parse('$baseUrl/fcm-token'),
          headers: headers,
          body: json.encode({'token': token, 'timezone_offset': _getTimezoneOffset()}),
        ),
      );
      if (response.statusCode != 200) {
        print('Failed to remove FCM token: ${response.body}');
      }
    } catch (e) {
      print('Error removing FCM token: $e');
    }
  }

  Future<String?> transcribeAudio(String filePath) async {
    await initFuture;
    _setLoading(true);
    Future<String?> attemptUpload() async {
      var response = await _authorizedMultipartUpload(
        Uri.parse('$baseUrl/transcribe'),
        filePath,
      );
      if (response.statusCode == 200) {
        var responseData = await response.stream.bytesToString();
        var jsonResponse = json.decode(responseData);
        return jsonResponse['transcription'];
      }
      error = "Failed to transcribe audio (HTTP ${response.statusCode})";
      return null;
    }

    try {
      String? result = await attemptUpload();
      if (result != null) return result;
    } catch (e) {
      if (baseUrl == _localUrl) {
        print('Local transcription failed, falling back to cloud: $e');
        baseUrl = _cloudUrl;
        try {
          return await attemptUpload();
        } catch (e2) {
          error = e2.toString();
          return null;
        }
      }
      error = e.toString();
      return null;
    } finally {
      _setLoading(false);
    }
    return null;
  }

  String _extractErrorDetail(http.Response response, String fallback) {
    try {
      final decoded = json.decode(response.body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {}
    return '$fallback (HTTP ${response.statusCode})';
  }

  Future<String?> createTextMemory(String text, {String source = 'text'}) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/memory/text'),
          headers: headers,
          body: json.encode({
            'text': text,
            'source': source,
            'timezone_offset': _getTimezoneOffset()
          }),
        ),
      );
      if (response.statusCode == 200) {
        var jsonResponse = json.decode(response.body);
        
        if (jsonResponse['memory'] != null) memories.insert(0, jsonResponse['memory']);
        if (jsonResponse['reminders'] != null) reminders.addAll(jsonResponse['reminders']);
        if (jsonResponse['transactions'] != null) transactions.addAll(jsonResponse['transactions']);
        
        _syncAlarms();
        notifyListeners();
        return jsonResponse['database_id']?.toString();
      }
      error = _extractErrorDetail(response, 'Failed to save memory');
      debugPrint('createTextMemory failed: $error');
      return null;
    } catch (e) {
      error = e.toString();
      notifyListeners();
      return null;
    } finally {
      _setLoading(false);
    }
  }

  Future<void> requestOTP(String name, String email, String password) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/auth/request-otp'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'name': name, 'email': email, 'password': password}),
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        throw Exception(jsonDecode(response.body)['detail'] ?? 'Failed to request OTP');
      }
    } catch (e) {
      throw Exception(e.toString());
    } finally {
      _setLoading(false);
    }
  }

  Future<void> verifyOTP(String email, String otp) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/auth/verify-otp'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email, 'otp': otp}),
      );
      if (response.statusCode != 200) {
        throw Exception(jsonDecode(response.body)['detail'] ?? 'Failed to verify OTP');
      }
    } catch (e) {
      throw Exception(e.toString());
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> updateMemory(String id, String newText) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.put(
          Uri.parse('$baseUrl/memory/$id'),
          headers: headers,
          body: json.encode({
            'text': newText,
            'timezone_offset': _getTimezoneOffset()
          }),
        ),
      );
      if (response.statusCode == 200) {
        // Just update the text locally to avoid fetching all memories
        int index = memories.indexWhere((m) => m['id'].toString() == id);
        if (index != -1) memories[index]['raw_text'] = newText;
        notifyListeners();
        return true;
      }
      error = _extractErrorDetail(response, 'Failed to update memory');
      debugPrint('updateMemory failed: $error');
      return false;
    } catch (e) {
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> deleteMemory(String id) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(Uri.parse('$baseUrl/memory/$id'), headers: headers),
      );
      if (response.statusCode == 200) {
        // The optimistic update already deleted it locally, no need to fetch
        return true;
      }
      return false;
    } catch (e) {
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> deleteMultipleMemories(List<String> ids) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(
          Uri.parse('$baseUrl/memories'),
          headers: headers,
          body: json.encode({'ids': ids}),
        ),
      );
      if (response.statusCode == 200) {
        return true;
      }
      return false;
    } catch (e) {
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> toggleStarMemory(String id, bool isStarred) async {
    await initFuture;
    
    // Optimistic UI update
    int index = memories.indexWhere((m) => m['id'].toString() == id);
    if (index != -1) {
      memories[index]['is_starred'] = isStarred;
      notifyListeners();
    }

    try {
      final response = await _authorizedRequest(
        (headers) => http.put(
          Uri.parse('$baseUrl/memory/$id/star'),
          headers: headers,
          body: json.encode({'is_starred': isStarred}),
        ),
      );
      
      if (response.statusCode == 200) {
        return true;
      } else {
        // Revert on failure
        if (index != -1) {
          memories[index]['is_starred'] = !isStarred;
          notifyListeners();
        }
        return false;
      }
    } catch (e) {
      error = e.toString();
      // Revert on failure
      if (index != -1) {
        memories[index]['is_starred'] = !isStarred;
        notifyListeners();
      }
      return false;
    }
  }

  // --- REMINDERS ---
  Future<void> fetchReminders() async {
    await initFuture;
    _setLoading(true);
    await _fetchRemindersInternal();
    _setLoading(false);
  }

  Future<void> _fetchRemindersInternal() async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.get(Uri.parse('$baseUrl/reminders'), headers: headers),
      );
      if (response.statusCode == 200) {
        reminders = json.decode(response.body);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('saved_reminders', response.body);
        _syncAlarms();
        _syncWidgetData();
      }
    } catch (e) {
      error = e.toString();
    }
  }

  Future<bool> updateReminderSettings(String id, bool isCompleted, String status) async {
    await initFuture;
    
    // Optimistic UI update
    final index = reminders.indexWhere((r) => r['id'].toString() == id);
    bool previousCompleted = false;
    String previousStatus = 'pending';
    
    if (index != -1) {
      previousCompleted = reminders[index]['is_completed'] ?? false;
      previousStatus = reminders[index]['status'] ?? 'pending';
      
      reminders[index]['is_completed'] = isCompleted;
      reminders[index]['status'] = status;
      _syncAlarms();
      notifyListeners();
    }
    
    try {
      final response = await _authorizedRequest(
        (headers) => http.put(
          Uri.parse('$baseUrl/reminders/$id'),
          headers: headers,
          body: json.encode({
            'is_completed': isCompleted,
            'status': status,
            'timezone_offset': _getTimezoneOffset()
          }),
        ),
      );
      if (response.statusCode == 200) {
        if (isCompleted && reminders[index]['recurrence_rule'] != null) {
          await _fetchRemindersInternal();
          notifyListeners();
        }
        return true;
      } else {
        // Revert on failure
        if (index != -1) {
          reminders[index]['is_completed'] = previousCompleted;
          reminders[index]['status'] = previousStatus;
          _syncAlarms();
          notifyListeners();
        }
        return false;
      }
    } catch (e) {
      // Revert on failure
      if (index != -1) {
        reminders[index]['is_completed'] = previousCompleted;
        reminders[index]['status'] = previousStatus;
        _syncAlarms();
        notifyListeners();
      }
      return false;
    }
  }

  // --- TRANSACTIONS ---
  Future<void> fetchTransactions() async {
    await initFuture;
    _setLoading(true);
    await _fetchTransactionsInternal();
    _setLoading(false);
  }

  Future<void> _fetchTransactionsInternal() async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.get(Uri.parse('$baseUrl/transactions'), headers: headers),
      );
      if (response.statusCode == 200) {
        transactions = json.decode(response.body);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('saved_transactions', response.body);
        _syncWidgetData();
      }
    } catch (e) {
      error = e.toString();
    }
  }

  Future<void> _syncWidgetData() async {
    await WidgetSyncHelper.syncWidgets(reminders, transactions);
  }

  // --- CHAT ---
  void clearChatSession() {
    chatHistory.clear();
    isSendingChat = false;
    notifyListeners();
  }

  Future<void> fetchChatStatus() async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.get(Uri.parse('$baseUrl/chat/status'), headers: headers),
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        remainingChats = data['remaining_chats'] ?? dailyChatLimit;
        notifyListeners();
      }
    } catch (e) {
      print('Error fetching chat status: $e');
    }
  }

  Future<void> sendChatMessage(String message) async {
    final trimmed = message.trim();
    if (trimmed.isEmpty || isSendingChat) return;

    await initFuture;

    // Build session history BEFORE appending the current turn, skipping local errors
    final historyPayload = chatHistory
        .where((m) => m['isError'] != true)
        .map((m) => {
              'role': m['sender'] == 'user' ? 'user' : 'assistant',
              'content': (m['text'] ?? '').toString(),
            })
        .where((m) => (m['content'] ?? '').trim().isNotEmpty)
        .toList();

    final boundedHistory = <Map<String, String>>[];
    int totalHistoryChars = 0;
    const int maxHistoryTotalChars = 10000;
    for (int i = historyPayload.length - 1; i >= 0; i--) {
      final msg = historyPayload[i];
      final msgLen = (msg['content'] ?? '').length;
      if (totalHistoryChars + msgLen > maxHistoryTotalChars) {
        break;
      }
      boundedHistory.add(msg);
      totalHistoryChars += msgLen;
    }
    final orderedHistory = boundedHistory.reversed.toList();

    chatHistory.add({"sender": "user", "text": trimmed});
    isSendingChat = true;
    notifyListeners();

    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/chat'),
          headers: headers,
          body: json.encode({
            'q': trimmed,
            'timezone_offset': _getTimezoneOffset(),
            'history': orderedHistory,
          }),
        ),
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        chatHistory.add({"sender": "ai", "text": data['answer']});
        if (data['remaining_chats'] != null) {
          remainingChats = data['remaining_chats'];
        }
      } else {
        chatHistory.add({
          "sender": "ai",
          "text": "Sorry, I couldn't process that request.",
          "isError": true,
        });
      }
    } catch (e) {
      chatHistory.add({
        "sender": "ai",
        "text": "Error: Could not reach the server.",
        "isError": true,
      });
    } finally {
      isSendingChat = false;
      notifyListeners();
    }
  }

  Future<bool> deleteReminder(String id) async {
    await initFuture;
    _setLoading(true);

    // Optimistically remove from list
    final index = reminders.indexWhere((r) => r['id'].toString() == id);
    Map<String, dynamic>? backup;
    if (index != -1) {
      backup = reminders[index];
      reminders.removeAt(index);
      _syncAlarms();
      notifyListeners();
    }

    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(Uri.parse('$baseUrl/reminders/$id'), headers: headers),
      );
      if (response.statusCode == 200) {
        // success
        return true;
      }
      // Revert on failure
      if (backup != null) {
        reminders.insert(index, backup);
        _syncAlarms();
        notifyListeners();
      }
      return false;
    } catch (e) {
      if (backup != null) {
        reminders.insert(index, backup);
        _syncAlarms();
        notifyListeners();
      }
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> deleteTransaction(String id) async {
    await initFuture;
    _setLoading(true);

    // Optimistically remove from list
    final index = transactions.indexWhere((t) => t['id'].toString() == id);
    Map<String, dynamic>? backup;
    if (index != -1) {
      backup = transactions[index];
      transactions.removeAt(index);
      notifyListeners();
    }

    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(Uri.parse('$baseUrl/transactions/$id'), headers: headers),
      );
      if (response.statusCode == 200) {
        // success
        return true;
      }
      if (backup != null) {
        transactions.insert(index, backup);
        notifyListeners();
      }
      return false;
    } catch (e) {
      if (backup != null) {
        transactions.insert(index, backup);
        notifyListeners();
      }
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> addManualReminder(Map<String, dynamic> data) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/reminders/manual'),
          headers: headers,
          body: json.encode(data),
        ),
      );
      if (response.statusCode == 200) {
        await fetchReminders();
        return true;
      }
      return false;
    } catch (e) {
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> addManualTransaction(Map<String, dynamic> data) async {
    await initFuture;
    _setLoading(true);
    try {
      final response = await _authorizedRequest(
        (headers) => http.post(
          Uri.parse('$baseUrl/transactions/manual'),
          headers: headers,
          body: json.encode(data),
        ),
      );
      if (response.statusCode == 200) {
        await fetchTransactions();
        return true;
      }
      return false;
    } catch (e) {
      error = e.toString();
      return false;
    } finally {
      _setLoading(false);
    }
  }

  // --- NOTIFICATION HISTORY ---
  Future<void> fetchNotifications({int limit = 50, int offset = 0, bool append = false}) async {
    await initFuture;
    if (!append) {
      isLoadingNotifications = true;
      notificationsError = null;
      notifyListeners();
    }
    await _fetchNotificationsInternal(limit: limit, offset: offset, append: append);
    isLoadingNotifications = false;
    notifyListeners();
  }

  Future<void> _fetchNotificationsInternal({int limit = 50, int offset = 0, bool append = false}) async {
    try {
      final response = await _authorizedRequest(
        (headers) => http.get(
          Uri.parse('$baseUrl/notifications?limit=$limit&offset=$offset'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final List<dynamic> fetched = data['results'] ?? [];
        if (append) {
          final existingIds = notifications.map((n) => n['id'].toString()).toSet();
          for (final item in fetched) {
            if (!existingIds.contains(item['id'].toString())) {
              notifications.add(item);
              existingIds.add(item['id'].toString());
            }
          }
        } else {
          notifications = fetched;
        }
        totalNotificationsCount = data['total_count'] ?? notifications.length;
        unreadNotificationsCount = data['unread_count'] ??
            notifications.where((n) => n['is_read'] != true).length;
        notificationsError = null;
        notifyListeners();
      } else {
        notificationsError = _extractErrorDetail(response, 'Failed to load notification history');
        debugPrint('Failed to fetch notifications: $notificationsError');
      }
    } catch (e) {
      notificationsError = 'Could not load notifications: $e';
      debugPrint('Error fetching notifications: $e');
    }
  }

  Future<bool> markNotificationRead(String id) async {
    await initFuture;
    final index = notifications.indexWhere((n) => n['id'].toString() == id);
    if (index != -1 && notifications[index]['is_read'] == true) {
      return true;
    }

    if (index != -1) {
      notifications[index]['is_read'] = true;
      if (unreadNotificationsCount > 0) unreadNotificationsCount--;
      notifyListeners();
    }

    try {
      final response = await _authorizedRequest(
        (headers) => http.put(
          Uri.parse('$baseUrl/notifications/$id/read'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        return true;
      }
      if (index != -1) {
        notifications[index]['is_read'] = false;
        unreadNotificationsCount++;
        notifyListeners();
      }
      return false;
    } catch (e) {
      if (index != -1) {
        notifications[index]['is_read'] = false;
        unreadNotificationsCount++;
        notifyListeners();
      }
      return false;
    }
  }

  Future<bool> markAllNotificationsRead() async {
    await initFuture;
    final previousUnreadIds = notifications
        .where((n) => n['is_read'] != true)
        .map((n) => n['id'].toString())
        .toSet();
    final previousUnreadCount = unreadNotificationsCount;

    if (previousUnreadIds.isEmpty && unreadNotificationsCount == 0) {
      return true;
    }

    for (final n in notifications) {
      n['is_read'] = true;
    }
    unreadNotificationsCount = 0;
    notifyListeners();

    try {
      final response = await _authorizedRequest(
        (headers) => http.put(
          Uri.parse('$baseUrl/notifications/read-all'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        return true;
      }
      for (final n in notifications) {
        if (previousUnreadIds.contains(n['id'].toString())) {
          n['is_read'] = false;
        }
      }
      unreadNotificationsCount = previousUnreadCount;
      notifyListeners();
      return false;
    } catch (e) {
      for (final n in notifications) {
        if (previousUnreadIds.contains(n['id'].toString())) {
          n['is_read'] = false;
        }
      }
      unreadNotificationsCount = previousUnreadCount;
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteNotification(String id) async {
    await initFuture;
    final index = notifications.indexWhere((n) => n['id'].toString() == id);
    Map<String, dynamic>? backup;
    bool wasUnread = false;
    if (index != -1) {
      backup = Map<String, dynamic>.from(notifications[index]);
      wasUnread = backup['is_read'] != true;
      notifications.removeAt(index);
      if (totalNotificationsCount > 0) totalNotificationsCount--;
      if (wasUnread && unreadNotificationsCount > 0) unreadNotificationsCount--;
      notifyListeners();
    }

    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(
          Uri.parse('$baseUrl/notifications/$id'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        return true;
      }
      if (backup != null) {
        notifications.insert(index, backup);
        totalNotificationsCount++;
        if (wasUnread) unreadNotificationsCount++;
        notifyListeners();
      }
      return false;
    } catch (e) {
      if (backup != null) {
        notifications.insert(index, backup);
        totalNotificationsCount++;
        if (wasUnread) unreadNotificationsCount++;
        notifyListeners();
      }
      return false;
    }
  }

  Future<bool> clearAllNotifications() async {
    await initFuture;
    final backupList = List<dynamic>.from(notifications);
    final backupTotal = totalNotificationsCount;
    final backupUnread = unreadNotificationsCount;

    notifications.clear();
    totalNotificationsCount = 0;
    unreadNotificationsCount = 0;
    notifyListeners();

    try {
      final response = await _authorizedRequest(
        (headers) => http.delete(
          Uri.parse('$baseUrl/notifications'),
          headers: headers,
        ),
      );
      if (response.statusCode == 200) {
        return true;
      }
      notifications = backupList;
      totalNotificationsCount = backupTotal;
      unreadNotificationsCount = backupUnread;
      notifyListeners();
      return false;
    } catch (e) {
      notifications = backupList;
      totalNotificationsCount = backupTotal;
      unreadNotificationsCount = backupUnread;
      notifyListeners();
      return false;
    }
  }

  // --- HELPER ---
  void hideMemoryOptimistically(String memoryId) {
    memories.removeWhere((m) => m['id'].toString() == memoryId);
    reminders.removeWhere((r) => r['memory_id'].toString() == memoryId);
    transactions.removeWhere((t) => t['memory_id'].toString() == memoryId);
    notifyListeners();
  }

  void hideMultipleMemoriesOptimistically(List<String> memoryIds) {
    memories.removeWhere((m) => memoryIds.contains(m['id'].toString()));
    reminders.removeWhere((r) => memoryIds.contains(r['memory_id'].toString()));
    transactions.removeWhere((t) => memoryIds.contains(t['memory_id'].toString()));
    notifyListeners();
  }

  void hideReminderOptimistically(String id) {
    reminders.removeWhere((r) => r['id'].toString() == id);
    notifyListeners();
  }

  void hideTransactionOptimistically(String id) {
    transactions.removeWhere((t) => t['id'].toString() == id);
    notifyListeners();
  }

  void _setLoading(bool val) {
    isLoading = val;
    notifyListeners();
  }

  static const Duration overdueAlarmGraceWindow = Duration(minutes: 60);
  static const Duration overdueAlarmInterval = Duration(hours: 6);
  static const Duration overdueAlarmMaxAge = Duration(days: 7);

  static const Duration quickSnoozeDuration = Duration(minutes: 10);

  int alarmIdForReminder(dynamic reminderId) =>
      reminderId.toString().hashCode.abs() % 100000;

  int _alarmIdForReminder(dynamic reminderId) => alarmIdForReminder(reminderId);

  Map<String, dynamic>? findReminderForAlarmId(int alarmId) {
    for (final r in reminders) {
      if (alarmIdForReminder(r['id']) == alarmId) {
        return Map<String, dynamic>.from(r);
      }
    }
    return null;
  }

  DateTime? _parseDueLocal(dynamic dueRaw) {
    if (dueRaw == null) return null;
    try {
      DateTime dueUtc = DateTime.parse(dueRaw.toString());
      if (!dueUtc.isUtc) dueUtc = DateTime.parse('${dueRaw.toString()}Z');
      return dueUtc.toLocal();
    } catch (_) {
      return null;
    }
  }

  Future<void> syncAlarms() => _syncAlarms();

  Future<void> snoozeAlarm(
    Map<String, dynamic> reminder, {
    Duration? duration,
  }) async {
    if (reminder['is_completed'] == true) return;
    final status = reminder['status'];
    if (status != 'phone' && status != 'both') return;
    final isQuickSnooze = duration != null;
    if (!isQuickSnooze && reminder['recurrence_rule'] != null) return;

    final now = DateTime.now();
    final DateTime nextAlarmTime;
    final bool isOverdue;

    if (isQuickSnooze) {
      nextAlarmTime = now.add(duration);
      isOverdue = false;
    } else {
      final dueLocal = _parseDueLocal(reminder['due_datetime']);
      if (dueLocal == null || dueLocal.year >= 2099) return;
      final overdueCutoff = dueLocal.add(overdueAlarmMaxAge);
      nextAlarmTime = now.add(overdueAlarmInterval);
      if (!nextAlarmTime.isBefore(overdueCutoff)) return;
      isOverdue = true;
    }

    final id = _alarmIdForReminder(reminder['id']);
    await Alarm.set(
      alarmSettings: AlarmSettings(
        id: id,
        dateTime: nextAlarmTime,
        assetAudioPath: 'assets/alarm.mp3',
        loopAudio: true,
        vibrate: true,
        volumeSettings: VolumeSettings.fade(
          volume: 0.8,
          fadeDuration: const Duration(seconds: 3),
        ),
        androidSnoozeDuration: quickSnoozeDuration,
        notificationSettings: NotificationSettings(
          title: isOverdue ? 'Katch Overdue Reminder' : 'Katch Reminder',
          body: isOverdue
              ? '${reminder['task_name'] ?? 'Task overdue!'} (Overdue)'
              : (reminder['task_name'] ?? 'Task due!'),
          stopButton: 'Stop',
          androidSnoozeButton: 'Snooze 10m',
          androidStopAlarmOnDismiss: true,
        ),
        warningNotificationOnKill: Platform.isIOS,
      ),
    );
  }

  Future<void> _syncAlarms() async {
    final activeAlarms = await Alarm.getAlarms();
    final activeAlarmsById = {for (final a in activeAlarms) a.id: a};
    final validAlarmIds = <int>{};
    final now = DateTime.now();
    
    for (var r in reminders) {
      if (r['is_completed'] == true) continue;
      
      if (r['status'] == 'phone' || r['status'] == 'both') {
        final dueLocal = _parseDueLocal(r['due_datetime']);
        if (dueLocal == null || dueLocal.year >= 2099) continue;

        DateTime? targetAlarmTime;
        bool isOverdueAlarm = false;

        if (dueLocal.isAfter(now)) {
          targetAlarmTime = dueLocal;
        } else if (r['recurrence_rule'] == null) {
          // Non-recurring overdue task: start 6h recurring alarms after the 60m push window,
          // and stop completely once 7 days overdue.
          final overdueStart = dueLocal.add(overdueAlarmGraceWindow);
          final overdueCutoff = dueLocal.add(overdueAlarmMaxAge);

          if (now.isBefore(overdueCutoff)) {
            DateTime nextAlarmTime;
            if (now.isBefore(overdueStart)) {
              nextAlarmTime = overdueStart;
            } else {
              final minutesSinceStart = now.difference(overdueStart).inMinutes;
              final cyclesElapsed =
                  (minutesSinceStart ~/ overdueAlarmInterval.inMinutes) + 1;
              nextAlarmTime = overdueStart.add(
                Duration(minutes: cyclesElapsed * overdueAlarmInterval.inMinutes),
              );
            }

            if (nextAlarmTime.isBefore(overdueCutoff)) {
              targetAlarmTime = nextAlarmTime;
              isOverdueAlarm = true;
            }
          }
        }
        
        if (targetAlarmTime != null) {
          int id = _alarmIdForReminder(r['id']);
          validAlarmIds.add(id);

          final existing = activeAlarmsById[id];
          final hasValidFutureAlarm =
              existing != null && existing.dateTime.isAfter(now);
          
          if (!hasValidFutureAlarm) {
            final alarmSettings = AlarmSettings(
              id: id,
              dateTime: targetAlarmTime,
              assetAudioPath: 'assets/alarm.mp3',
              loopAudio: true,
              vibrate: true,
              volumeSettings: VolumeSettings.fade(
                volume: 0.8,
                fadeDuration: const Duration(seconds: 3),
              ),
              androidSnoozeDuration: quickSnoozeDuration,
              notificationSettings: NotificationSettings(
                title: isOverdueAlarm ? 'Katch Overdue Reminder' : 'Katch Reminder',
                body: isOverdueAlarm
                    ? '${r['task_name'] ?? 'Task overdue!'} (Overdue)'
                    : (r['task_name'] ?? 'Task due!'),
                stopButton: 'Stop',
                androidSnoozeButton: 'Snooze 10m',
                androidStopAlarmOnDismiss: true,
              ),
              warningNotificationOnKill: Platform.isIOS,
            );
            await Alarm.set(alarmSettings: alarmSettings);
          }
        }
      }
    }
    
    for (var alarmId in activeAlarmsById.keys) {
      if (!validAlarmIds.contains(alarmId)) {
        await Alarm.stop(alarmId);
      }
    }
  }

  Future<Map<String, dynamic>> fetchAdminAuditSummary({
    int days = 30,
    String? userId,
    bool refresh = false,
  }) async {
    await initFuture;
    final queryParams = <String, String>{
      'days': days.toString(),
      if (userId != null && userId.isNotEmpty) 'user_id': userId,
      if (refresh) 'refresh': 'true',
    };
    final uri = Uri.parse('$baseUrl/admin/audit/summary').replace(
      queryParameters: queryParams,
    );
    final response = await _authorizedRequest(
      (headers) => http.get(uri, headers: headers).timeout(const Duration(seconds: 30)),
    );
    if (response.statusCode == 200) {
      return json.decode(response.body) as Map<String, dynamic>;
    }
    String detail = 'HTTP ${response.statusCode}';
    try {
      final decoded = json.decode(response.body);
      if (decoded is Map && decoded['detail'] != null) {
        detail = decoded['detail'].toString();
      }
    } catch (_) {}
    throw Exception(detail);
  }

  Future<Map<String, dynamic>> fetchAdminAuditLogs({
    int limit = 40,
    int offset = 0,
    String? action,
    String? userId,
    int days = 0,
    String? search,
    int? minVersion,
    String sort = 'newest',
  }) async {
    await initFuture;
    final queryParams = <String, String>{
      'limit': limit.toString(),
      'offset': offset.toString(),
      'days': days.toString(),
      'sort': sort,
      if (action != null && action.isNotEmpty && action != 'ALL') 'action': action,
      if (userId != null && userId.isNotEmpty) 'user_id': userId,
      if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      if (minVersion != null) 'min_version': minVersion.toString(),
    };
    final uri = Uri.parse('$baseUrl/admin/audit/logs').replace(
      queryParameters: queryParams,
    );
    final response = await _authorizedRequest(
      (headers) => http.get(uri, headers: headers).timeout(const Duration(seconds: 30)),
    );
    if (response.statusCode == 200) {
      return json.decode(response.body) as Map<String, dynamic>;
    }
    String detail = 'HTTP ${response.statusCode}';
    try {
      final decoded = json.decode(response.body);
      if (decoded is Map && decoded['detail'] != null) {
        detail = decoded['detail'].toString();
      }
    } catch (_) {}
    throw Exception(detail);
  }

  Future<Map<String, dynamic>> fetchAdminOperationHealth({
    int days = 7,
    String? userId,
    bool refresh = false,
  }) async {
    await initFuture;
    final queryParams = <String, String>{
      'days': days.toString(),
      if (userId != null && userId.isNotEmpty) 'user_id': userId,
      if (refresh) 'refresh': 'true',
    };
    final uri = Uri.parse('$baseUrl/admin/audit/health').replace(
      queryParameters: queryParams,
    );
    final response = await _authorizedRequest(
      (headers) => http.get(uri, headers: headers).timeout(const Duration(seconds: 30)),
    );
    if (response.statusCode == 200) {
      return json.decode(response.body) as Map<String, dynamic>;
    }
    String detail = 'HTTP ${response.statusCode}';
    try {
      final decoded = json.decode(response.body);
      if (decoded is Map && decoded['detail'] != null) {
        detail = decoded['detail'].toString();
      }
    } catch (_) {}
    throw Exception(detail);
  }

  Future<Map<String, dynamic>> fetchAdminOperationLogs({
    int limit = 40,
    int offset = 0,
    String? operation,
    String? status,
    String? userId,
    int days = 7,
    String? search,
  }) async {
    await initFuture;
    final queryParams = <String, String>{
      'limit': limit.toString(),
      'offset': offset.toString(),
      'days': days.toString(),
      if (operation != null && operation.isNotEmpty && operation != 'ALL')
        'operation': operation,
      if (status != null && status.isNotEmpty && status != 'all')
        'status': status,
      if (userId != null && userId.isNotEmpty) 'user_id': userId,
      if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
    };
    final uri = Uri.parse('$baseUrl/admin/audit/operation-logs').replace(
      queryParameters: queryParams,
    );
    final response = await _authorizedRequest(
      (headers) => http.get(uri, headers: headers).timeout(const Duration(seconds: 30)),
    );
    if (response.statusCode == 200) {
      return json.decode(response.body) as Map<String, dynamic>;
    }
    String detail = 'HTTP ${response.statusCode}';
    try {
      final decoded = json.decode(response.body);
      if (decoded is Map && decoded['detail'] != null) {
        detail = decoded['detail'].toString();
      }
    } catch (_) {}
    throw Exception(detail);
  }
}
