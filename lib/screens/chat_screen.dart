import 'package:google_fonts/google_fonts.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/api_provider.dart';
import '../theme.dart';
import '../widgets/app_drawer.dart';
import '../tutorial_keys.dart';
import '../widgets/custom_showcase.dart';
import 'package:showcaseview/showcaseview.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _messageController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final List<String> _suggestions = [
    "Analyze my expenses this month",
    "Compare this month vs last month spending",
    "Who owes me money right now?",
    "What pending reminders do I have?",
    "What did I save in my recent notes?",
  ];

  Future<void> _sendMessage(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final api = Provider.of<ApiProvider>(context, listen: false);
    if (api.isSendingChat) return;
    _messageController.clear();
    final future = api.sendChatMessage(trimmed);
    _scrollToBottom();
    await future;
    if (mounted) {
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    Future.delayed(const Duration(milliseconds: 100), () {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: const AppDrawer(),
      appBar: AppBar(
          actions: [
            Consumer<ApiProvider>(
              builder: (context, api, child) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (api.chatHistory.isNotEmpty)
                      IconButton(
                        tooltip: 'New chat session',
                        icon: const Icon(Icons.add_comment_outlined, size: 20),
                        onPressed: api.isSendingChat
                            ? null
                            : () => api.clearChatSession(),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(right: 16, left: 4),
                      child: Center(
                        child: CustomShowcase(
                          showcaseKey: TutorialKeys.chatLimitKey,
                          title: 'Daily Chat Limit',
                          description: 'You get 5 free AI chats every day to query your notes and finances.',
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '${api.remainingChats} left',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }
            )
          ],
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              Theme.of(context).brightness == Brightness.dark ? 'assets/katch_logo_dark.png' : 'assets/katch_logo_light.png',
              height: 24,
            ),
            const SizedBox(width: 8),
            Text('KATCH', style: GoogleFonts.michroma(fontWeight: FontWeight.bold, fontSize: 20, color: Theme.of(context).brightness == Brightness.dark ? Colors.white : Theme.of(context).colorScheme.primary)),
          ],
        ),
      ),
      body: Column(
        children: [
          // Suggestions
          CustomShowcase(
            showcaseKey: TutorialKeys.chatPromptsKey,
            title: 'Recommended Prompts',
            description: 'Not sure what to ask? Try one of these quick suggestions to get started!',
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: _suggestions.map((s) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8.0),
                    child: ActionChip(
                      label: Text(s),
                      onPressed: () => _sendMessage(s),
                      backgroundColor: Theme.of(context).colorScheme.primary.withOpacity(0.1),
                      side: BorderSide.none,
                      labelStyle: TextStyle(
                        color: Theme.of(context).colorScheme.onBackground,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          
          // Chat Feed
          Expanded(
            child: Consumer<ApiProvider>(
              builder: (context, api, child) {
                if (api.chatHistory.isEmpty) {
                  return Center(
                    child: Text(
                      'Ask me anything about your notes, finances, or reminders.',
                      style: const TextStyle(color: Colors.grey),
                      textAlign: TextAlign.center,
                    ),
                  );
                }
                
                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(16),
                  itemCount: api.chatHistory.length + (api.isSendingChat ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index == api.chatHistory.length) {
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surface,
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(16),
                              topRight: Radius.circular(16),
                              bottomLeft: Radius.circular(4),
                              bottomRight: Radius.circular(16),
                            ),
                            border: Border.all(color: Theme.of(context).colorScheme.onSurface.withOpacity(0.1)),
                          ),
                          child: const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      );
                    }

                    final msg = api.chatHistory[index];
                    final isUser = msg['sender'] == 'user';
                    
                    return Align(
                      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(16),
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.of(context).size.width * 0.75,
                        ),
                        decoration: BoxDecoration(
                          color: isUser ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.only(
                            topLeft: const Radius.circular(16),
                            topRight: const Radius.circular(16),
                            bottomLeft: Radius.circular(isUser ? 16 : 4),
                            bottomRight: Radius.circular(isUser ? 4 : 16),
                          ),
                          border: isUser ? null : Border.all(color: Theme.of(context).colorScheme.onSurface.withOpacity(0.1)),
                        ),
                        child: Text(
                          msg['text'] ?? '',
                          style: TextStyle(
                            color: isUser ? Theme.of(context).colorScheme.onPrimary : Theme.of(context).colorScheme.onBackground,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    );
                  },
                );
              }
            ),
          ),
          
          // Input Area
          CustomShowcase(
            showcaseKey: TutorialKeys.chatInputKey,
            title: 'AI Chat',
            description: 'Ask any question about your past notes, tasks, or expenses. The AI knows everything you have recorded!',
            onNextOverride: () {
              ShowCaseWidget.of(context).dismiss();
              TutorialKeys.dashboardShellKey.currentState?.continueTutorialToReminders();
            },
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                boxShadow: [
                  BoxShadow(
                    color: Theme.of(context).colorScheme.onSurface.withOpacity(0.1),
                    blurRadius: 10,
                    offset: const Offset(0, -5),
                  )
                ],
              ),
              child: Consumer<ApiProvider>(
                builder: (context, api, child) {
                  return Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _messageController,
                          enabled: !api.isSendingChat,
                          decoration: InputDecoration(
                            hintText: api.chatHistory.isEmpty
                                ? 'Ask your AI Assistant...'
                                : 'Ask a follow-up question...',
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          ),
                          onSubmitted: _sendMessage,
                        ),
                      ),
                      const SizedBox(width: 12),
                      CircleAvatar(
                        backgroundColor: api.isSendingChat
                            ? Theme.of(context).colorScheme.primary.withOpacity(0.5)
                            : Theme.of(context).colorScheme.primary,
                        child: IconButton(
                          icon: Icon(Icons.send, color: Theme.of(context).colorScheme.onPrimary, size: 20),
                          onPressed: api.isSendingChat
                              ? null
                              : () => _sendMessage(_messageController.text),
                        ),
                      )
                    ],
                  );
                },
              ),
            ),
          )
        ],
      ),
    );
  }
}
