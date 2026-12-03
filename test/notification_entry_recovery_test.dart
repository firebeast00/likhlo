import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:student_expense_manager/models/expense_model.dart';
import 'package:student_expense_manager/models/wallet_model.dart';
import 'package:student_expense_manager/services/notification_entry_service.dart';

void main() {
  test('review entries survive a successful command and storage restart', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    Hive.registerAdapter(ExpenseAdapter());
    Hive.registerAdapter(WalletAdapter());
    final preferences = await Hive.openBox('preferences');
    await Hive.openBox<Expense>('expenses');
    final wallets = await Hive.openBox<Wallet>('wallets');
    await wallets.put('jazz', Wallet(
      id: 'jazz', name: 'JazzCash', balance: 2000, colorValue: 0, walletType: 'JazzCash',
    ));
    final service = NotificationEntryService();
    Future<NotificationEntryResult> submit(String event, String text) =>
        service.process(input: text, notificationId: 700, eventId: event);

    await submit('review-1', 'show me my expenses');
    await submit('review-2', 'how much did I spend today');
    final before = NotificationEntryService.pendingKeys(preferences);
    expect(before, hasLength(2));

    const clear = '500 biryani from JazzCash';
    final saved = await submit('purchase-1', clear);
    expect(saved.disposition, NotificationEntryDisposition.saved, reason: saved.message);
    await Hive.close();
    final reopened = await Hive.openBox('preferences');
    final ledger = await Hive.openBox<Expense>('expenses');
    await Hive.openBox<Wallet>('wallets');
    await service.recover();

    expect(NotificationEntryService.pendingKeys(reopened), before);
    await NotificationEntryService.finishReview(before.first, dismissed: true);
    expect(NotificationEntryService.pendingKeys(reopened), [before.last]);

    // Lose the acknowledgement after the ledger write and replay the event.
    final id = ledger.values.single.id;
    await reopened.put('${NotificationEntryService.reviewPrefix}$id', {
      'state': 'received', 'text': clear,
    });
    expect((await submit('purchase-1', clear)).disposition,
        NotificationEntryDisposition.duplicate);
    // The tombstone is independent of a physical ledger purge.
    await ledger.delete(id);
    expect((await submit('purchase-1', clear)).disposition,
        NotificationEntryDisposition.duplicate);
    expect((await submit('purchase-2', clear)).disposition,
        NotificationEntryDisposition.saved);
    expect(ledger.values.single.id, isNot(id));
  });
}
