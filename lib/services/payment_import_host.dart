import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/expense_provider.dart';
import 'notification_entry_service.dart';
import 'payment_import.dart';
import 'transaction_executor.dart';

class PaymentImportHost extends ConsumerStatefulWidget {
  final Widget child;
  const PaymentImportHost({super.key, required this.child});
  @override
  ConsumerState<PaymentImportHost> createState() => _PaymentImportHostState();
}

class _PaymentImportHostState extends ConsumerState<PaymentImportHost> with WidgetsBindingObserver {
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
    if (state == AppLifecycleState.resumed) unawaited(_drain());
  }

  @override
  void dispose() {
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
