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
  test('both transfer messages and retries produce one balanced pair', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    Hive.registerAdapter(ExpenseAdapter());
    Hive.registerAdapter(WalletAdapter());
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
