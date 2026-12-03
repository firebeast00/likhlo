import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:student_expense_manager/models/debt_model.dart';
import 'package:student_expense_manager/models/expense_model.dart';
import 'package:student_expense_manager/models/wallet_model.dart';
import 'package:student_expense_manager/services/payment_alert.dart';
import 'package:student_expense_manager/services/payment_import.dart';
import 'package:student_expense_manager/services/serialized_expense_notifier.dart';
import 'package:student_expense_manager/services/transaction_executor.dart';

void main() {
  test('an expense alert can be linked or undone without a replay charging it', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(ExpenseAdapter());
    if (!Hive.isAdapterRegistered(8)) Hive.registerAdapter(WalletAdapter());
    final wallets = await Hive.openBox<Wallet>('wallets');
    final entries = await Hive.openBox<Expense>('expenses');
    final prefs = await Hive.openBox('preferences');
    await wallets.put('jazz', Wallet(id: 'jazz', name: 'JazzCash', balance: 2000, colorValue: 0));
    final notifier = SerializedExpenseNotifier();
    addTearDown(notifier.dispose);
    final executor = TransactionExecutor(ExpenseTransactionStore(notifier), enableAudio: false);
    final alert = PaymentAlert.parse('Rs 400.0 paid via JazzCash on 25/11/2026, 20:00:41. '
        'Fee Rs 0.0, Balance: Rs 1575.44. TID: 400001.')!;
    await prefs.put(PaymentImport.walletKey(alert), 'jazz');
    await prefs.put('payment_auto', true);

    await PaymentImport.receive(alert, 'SMS', alert.time!, executor);
    expect(entries.length, 1);
    expect(await PaymentImport.attachReceipt(
      text: 'TID: 400001', walletId: 'jazz', paisa: 40000,
      items: [{'title': 'Item', 'amount': 375}],
    ), isFalse);
    expect(await PaymentImport.attachReceipt(
      text: 'TID: 400001', walletId: 'jazz', paisa: 40000,
      items: [{'title': 'Item', 'amount': 400}],
    ), isTrue);
    await PaymentImport.receive(alert, 'Gmail', alert.time!, executor);
    expect(entries.length, 1);
    expect(await PaymentImport.undo(alert, executor), isNull);
    await PaymentImport.receive(alert, 'SMS', alert.time!, executor);
    expect(entries.values.where((entry) => entry.deletedAt == null), isEmpty);

    final manual = Expense(
      id: 'manual', title: 'Groceries', amount: 400, date: alert.time!,
      category: 'General', colorValue: 0, type: 'expense', walletId: 'jazz',
    );
    expect((await executor.execute(CreateTransactionCommand(manual))).succeeded, isTrue);
    final next = PaymentAlert('JazzCash', 'expense', '400002', 'Payment', 40000, alert.time);
    await PaymentImport.receive(next, 'SMS', alert.time!, executor);
    expect(PaymentImport.existingCandidates(next).single.id, 'manual');
    expect(await PaymentImport.linkExisting(next, 'manual'), isNull);
    expect(entries.values.where((entry) => entry.deletedAt == null).single.id, 'manual');
  });

  test('both transfer messages and retries produce one balanced pair', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(ExpenseAdapter());
    if (!Hive.isAdapterRegistered(8)) Hive.registerAdapter(WalletAdapter());
    Hive.registerAdapter(DebtEntryAdapter());
    final wallets = await Hive.openBox<Wallet>('wallets');
    final entries = await Hive.openBox<Expense>('expenses');
    final prefs = await Hive.openBox('preferences');
    for (final id in ['JazzCash','ABL']) {
      await wallets.put(id, Wallet(id:id,name:id,balance:id=='JazzCash'?40000:0,colorValue:0));
    }
    final notifier = SerializedExpenseNotifier();
    final executor = TransactionExecutor(ExpenseTransactionStore(notifier), enableAudio:false);
    const debit = 'Rs. 40000 has been successfully sent to Example of IBAN No: ****1234 on 2026-11-30 at 16:47:51. TID:1000001 via RAAST';
    const credit = 'PKR 40,000.00 has been received in your Account No: ***1234 on 30-Nov-2026 at 04:47 PM. RAAST Transfer Transaction Reference: 200001';
    for (final message in [credit,debit,credit]) {
      expect(await PaymentImport.paste(message),isTrue);
      final alert = PaymentAlert.parse(message)!;
      await prefs.put(PaymentImport.walletKey(alert),alert.provider);
    }
    expect(PaymentImport.records.length,2);
    final rows = PaymentImport.records.toList();
    expect(await PaymentImport.post(rows.first,executor),isNull);
    expect(await PaymentImport.post(rows.last,executor),isNull);
    expect(entries.values.map((e)=>e.category),everyElement('Transfer'));
    expect(entries.values.map((e)=>e.amount),[40000,40000]);
    expect(entries.values.map((e)=>e.type).toSet(),{'income','expense'});
    expect(PaymentImport.records.every((row)=>row['done']==true),isTrue);
    notifier.dispose();
  });
}
