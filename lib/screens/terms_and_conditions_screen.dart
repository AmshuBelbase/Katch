import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../providers/api_provider.dart';
import '../theme.dart';

class TermsAndConditionsScreen extends StatefulWidget {
  /// Bump this version whenever the Terms change to require re-acceptance.
  static const String currentVersion = '1.0';
  static const String lastUpdated = 'December 21, 2026';

  final bool requireAcceptance;
  final VoidCallback? onAccepted;

  const TermsAndConditionsScreen({
    super.key,
    this.requireAcceptance = false,
    this.onAccepted,
  });

  static bool isAccepted(User? user) {
    final acceptedVersion = user?.userMetadata?['terms_accepted_version'];
    return acceptedVersion == currentVersion;
  }

  @override
  State<TermsAndConditionsScreen> createState() =>
      _TermsAndConditionsScreenState();
}

class _TermsAndConditionsScreenState extends State<TermsAndConditionsScreen> {
  bool _checked = false;
  bool _isSubmitting = false;

  static const List<Map<String, String>> _sections = [
    {
      'title': '1. Acceptance of Terms',
      'body':
          'By creating an account or using KATCH, you agree to be bound by these Terms & Conditions. If you do not agree, please decline and stop using the app.',
    },
    {
      'title': '2. Account & Security',
      'body':
          'You are responsible for keeping your login credentials secure and for all activity under your account. Do not store passwords, banking PINs, or other highly sensitive secrets inside voice or text notes.',
    },
    {
      'title': '3. AI Processing & Voice Data',
      'body':
          'To transcribe audio notes, extract reminders and transactions, generate search embeddings, and power AI Chat, your submitted notes and voice clips are processed through third-party AI services (such as Groq and Google Gemini). By using these features, you consent to that processing.',
    },
    {
      'title': '4. Financial & AI Accuracy Disclaimer',
      'body':
          'Automated expense, income, and split extractions as well as AI Chat responses are provided for personal convenience only and may occasionally contain errors. Always review important figures. KATCH does not provide financial, tax, accounting, or legal advice.',
    },
    {
      'title': '5. Reminders, Alarms & Notifications',
      'body':
          'Push alerts, emails, and on-device alarms are delivered on a best-effort basis and depend on device permissions, battery optimization settings, connectivity, and operating system rules. Do not rely on KATCH for life-safety, medical, or emergency reminders.',
    },
    {
      'title': '6. Analytics & Service Reliability',
      'body':
          'To keep the app reliable and improve features, KATCH records basic usage events (such as app launches, screen switches, and record lifecycle actions) along with backend operational and error logs. These logs are restricted to authorized administrators.',
    },
    {
      'title': '7. Data Storage & User Control',
      'body':
          'Your notes, reminders, transactions, and preferences are stored securely using Supabase. You may edit or delete your records directly inside the app at any time.',
    },
    {
      'title': '8. Fair Use & Availability',
      'body':
          'Features such as AI Chat may be subject to daily usage limits. We may update, suspend, or discontinue parts of the service from time to time for maintenance, upgrades, or security reasons.',
    },
    {
      'title': '9. Acceptable Use',
      'body':
          'You agree not to misuse the app, attempt unauthorized access, reverse-engineer or overload backend endpoints, or upload unlawful, harmful, or abusive content.',
    },
    {
      'title': '10. Limitation of Liability',
      'body':
          'KATCH is provided "as is" without warranties of any kind. To the maximum extent permitted by law, the developer shall not be liable for any indirect, incidental, or consequential damages arising from missed reminders, AI inaccuracies, data loss, or service interruptions.',
    },
    {
      'title': '11. Updates to These Terms',
      'body':
          'We may revise these Terms & Conditions as the app evolves. When material changes are made, the version number will be updated and you will be asked to review and accept the updated Terms before continuing to use KATCH.',
    },
  ];

  Future<void> _acceptTerms() async {
    if (!_checked || _isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      await Supabase.instance.client.auth.updateUser(
        UserAttributes(
          data: {
            'terms_accepted_version': TermsAndConditionsScreen.currentVersion,
            'terms_accepted_at': DateTime.now().toUtc().toIso8601String(),
          },
        ),
      );
      if (!mounted) return;
      widget.onAccepted?.call();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not save acceptance. Please try again: $e'),
          backgroundColor: AppTheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _declineAndSignOut() async {
    if (_isSubmitting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Decline Terms?'),
        content: const Text(
          'You must accept the Terms & Conditions to use KATCH. Declining will sign you out of your account.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSubmitting = true);
    try {
      final api = Provider.of<ApiProvider>(context, listen: false);
      try {
        final token = await FirebaseMessaging.instance.getToken();
        if (token != null) {
          await api.removeFcmToken(token);
        }
      } catch (_) {}
      api.clearData();
      await Supabase.instance.client.auth.signOut();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Sign out failed: $e'),
          backgroundColor: AppTheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  String? _formattedAcceptedAt() {
    final raw = Supabase
        .instance.client.auth.currentUser?.userMetadata?['terms_accepted_at']
        ?.toString();
    if (raw == null || raw.isEmpty) return null;
    try {
      return DateFormat('MMM d, yyyy · h:mm a')
          .format(DateTime.parse(raw).toLocal());
    } catch (_) {
      return raw;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final acceptedAt = _formattedAcceptedAt();

    final scaffold = Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.requireAcceptance,
        title: const Text('Terms & Conditions'),
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              children: [
                if (widget.requireAcceptance) ...[
                  Row(
                    children: [
                      Image.asset(
                        isDark
                            ? 'assets/katch_logo_dark.png'
                            : 'assets/katch_logo_light.png',
                        height: 36,
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'KATCH',
                            style: GoogleFonts.michroma(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              color: isDark ? Colors.white : scheme.primary,
                            ),
                          ),
                          Text(
                            'Version ${TermsAndConditionsScreen.currentVersion} · Updated ${TermsAndConditionsScreen.lastUpdated}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).hintColor,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: isDark ? 0.14 : 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.28),
                      ),
                    ),
                    child: const Text(
                      'Please review and accept our Terms & Conditions below before entering KATCH.',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  const SizedBox(height: 20),
                ] else ...[
                  Text(
                    'Version ${TermsAndConditionsScreen.currentVersion} · Last updated ${TermsAndConditionsScreen.lastUpdated}',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).hintColor,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                ..._sections.map(
                  (section) => Padding(
                    padding: const EdgeInsets.only(bottom: 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          section['title']!,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          section['body']!,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.48,
                            color: scheme.onSurface.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 24),
                Text(
                  'Developed by AMSHU BELBASE · © 2026 KATCH',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).hintColor,
                  ),
                ),
                if (!widget.requireAcceptance && acceptedAt != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(
                        Icons.verified_rounded,
                        size: 16,
                        color: AppTheme.success,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Accepted on $acceptedAt',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.success,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (widget.requireAcceptance)
            Container(
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border(
                  top: BorderSide(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.08),
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: _isSubmitting
                            ? null
                            : () => setState(() => _checked = !_checked),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Checkbox(
                                value: _checked,
                                onChanged: _isSubmitting
                                    ? null
                                    : (val) =>
                                        setState(() => _checked = val ?? false),
                              ),
                              const Expanded(
                                child: Text(
                                  'I have read and agree to the Terms & Conditions',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        height: 50,
                        child: ElevatedButton(
                          onPressed:
                              (_checked && !_isSubmitting) ? _acceptTerms : null,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: scheme.primary,
                            foregroundColor: scheme.onPrimary,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: _isSubmitting
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: scheme.onPrimary,
                                  ),
                                )
                              : const Text(
                                  'Accept & Continue',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: _isSubmitting ? null : _declineAndSignOut,
                        child: Text(
                          'Decline & Sign Out',
                          style: TextStyle(
                            color: AppTheme.errorColor(context),
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (widget.requireAcceptance) {
      return PopScope(canPop: false, child: scaffold);
    }
    return scaffold;
  }
}
