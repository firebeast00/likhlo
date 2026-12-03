import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/expense_provider.dart';
import 'notification_entry_service.dart';
import 'payment_import.dart';
import 'gmail_payment_sync.dart';
import 'transaction_executor.dart';

class PaymentImportHost extends ConsumerStatefulWidget {
  final Widget child;
  const PaymentImportHost({super.key, required this.child});
  @override
  ConsumerState<PaymentImportHost> createState() => _PaymentImportHostState();
}

class _PaymentImportHostState extends ConsumerState<PaymentImportHost> with WidgetsBindingObserver {
  Timer? _gmailTimer;

  void _startGmail() {
    _gmailTimer?.cancel();
    unawaited(_syncGmail());
    _gmailTimer = Timer.periodic(const Duration(minutes: 5), (_) => unawaited(_syncGmail()));
  }

  Future<void> _syncGmail() async {
    try {
      if (mounted) await GmailPaymentSync.sync(ref.read(transactionExecutorProvider));
    } catch (error) {
      debugPrint('Payment email sync unavailable: ${error.runtimeType}');
    }
  }

  @override
  void initState() {
    super.initState();
    NotificationEntryService.foregroundStore =
        () => ExpenseTransactionStore(ref.read(expenseProvider.notifier));
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      PaymentImport.channel.setMethodCallHandler((call) async {
        if (call.method == 'changed') await _drain();
      });
      unawaited(_drain());
      _startGmail();
    }
  }

  Future<void> _drain() async {
    try {
      if (mounted) await PaymentImport.drain(ref.read(transactionExecutorProvider));
    } catch (error) {
      debugPrint('Payment inbox unavailable: ${error.runtimeType}');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_drain());
      _startGmail();
    } else {
      _gmailTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _gmailTimer?.cancel();
    NotificationEntryService.foregroundStore = null;
    if (Platform.isAndroid) {
      WidgetsBinding.instance.removeObserver(this);
      PaymentImport.channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
