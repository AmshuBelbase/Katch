import 'package:flutter/material.dart';
import 'dart:async';

class UndoHelper with WidgetsBindingObserver {
  static final UndoHelper _instance = UndoHelper._internal();
  UndoHelper._internal() {
    WidgetsBinding.instance.addObserver(this);
  }

  final List<VoidCallback> _pendingExecutions = [];

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || 
        state == AppLifecycleState.inactive || 
        state == AppLifecycleState.detached) {
      // Execute all pending deletions immediately when app goes to background
      final pending = List<VoidCallback>.from(_pendingExecutions);
      _pendingExecutions.clear();
      for (var exec in pending) {
        exec();
      }
    }
  }

  static Future<bool> confirmDelete(
    BuildContext context, {
    required String itemName,
    String? detail,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text('Delete $itemName?'),
        content: Text(
          detail ??
              'Are you sure you want to delete this ${itemName.toLowerCase()}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(dialogCtx).colorScheme.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return result == true;
  }

  static void showUndoDeleteSnackbar({
    required BuildContext context,
    required String itemName,
    required VoidCallback onUndo,
    required VoidCallback onExecute,
  }) {
    bool undone = false;
    bool executed = false;
    Timer? timer;
    
    void executeNow() {
      if (!undone && !executed) {
        executed = true;
        _instance._pendingExecutions.remove(executeNow);
        onExecute();
      }
    }

    _instance._pendingExecutions.add(executeNow);
    
    final snackBar = SnackBar(
      content: Row(
        children: [
          Expanded(child: Text('$itemName deleted.')),
          const SizedBox(width: 8),
          TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 1.0, end: 0.0),
            duration: const Duration(seconds: 5),
            builder: (context, value, child) {
              return Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      value: value,
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  ),
                  Text(
                    '${(value * 5).ceil()}',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                ],
              );
            },
          ),
        ],
      ),
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () {
          undone = true;
          _instance._pendingExecutions.remove(executeNow);
          timer?.cancel();
          onUndo();
        },
      ),
      duration: const Duration(seconds: 5),
      behavior: SnackBarBehavior.floating,
    );

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final controller = ScaffoldMessenger.of(context).showSnackBar(snackBar);
    
    controller.closed.then((reason) {
      timer?.cancel();
      if (!undone && reason != SnackBarClosedReason.action) {
        executeNow();
      }
    });

    // Explicitly hide after 5 seconds to prevent it hanging around
    timer = Timer(const Duration(seconds: 5), () {
      if (!undone) {
        controller.close();
      }
    });
  }
}
