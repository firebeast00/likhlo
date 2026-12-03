import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/expense_model.dart';
import '../models/debt_model.dart';
import '../models/wallet_model.dart';
import 'payment_alert.dart';
import 'transaction_executor.dart';

class PaymentImport {
  static const channel = MethodChannel('com.likhlo/payment_alerts');
  static Box get box => Hive.box('preferences');
  static const prefix = 'payment_alert/';
  static Future<void> _tail = Future.value();
  static Future<T> _serial<T>(Future<T> Function() action) {
    final job = _tail.then((_) => action());
    _tail = job.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return job;
  }

  static Iterable<Map> get records => box.keys.whereType<String>()
      .where((k) => k.startsWith(prefix)).map((k) => box.get(k) as Map);

  static Future<void> _remember(PaymentAlert alert, String source, DateTime received) async {
    final key = '$prefix${alert.key}';
    final old = box.get(key) as Map?;
    if (old != null && (old['amount'] != alert.paisa || old['kind'] != alert.kind ||
        (old['account'] != null && alert.account != null && old['account'] != alert.account))) {
      await box.put(key, {...old, 'conflict': true});
      return;
    }
    if (old?['ledgerId'] != null && alert.kind == 'loan' && alert.due != null) {
      final debts = await Hive.openBox<DebtEntry>('debts');
      final debt = debts.get(old!['ledgerId']);
      if (debt != null && debt.dueDate == null) {
        await debts.put(debt.id, debt.copyWith(dueDate: alert.due));
      }
    }
    await box.put(key, {
      ...alert.toMap(), ...?old,
      'time': old?['time'] ?? alert.time?.toIso8601String(),
      'weeklyFee': old?['weeklyFee'] ?? alert.weeklyFee,
      'due': old?['due'] ?? alert.due?.toIso8601String(),
      'received': old?['received'] ?? received.toIso8601String(),
      'sources': {...?((old?['sources'] as List?)?.cast<String>()),source}.toList(),
    });
  }

  static Future<void> dismiss(PaymentAlert alert) => _serial(() async {
    final key = '$prefix${alert.key}';
    final row = box.get(key) as Map;
    if (row['done'] != true) await box.put(key, {...row, 'done':true});
  });

  static Future<bool> paste(String text) => _serial(() async {
    final alert = PaymentAlert.parse(text);
    if (alert == null || alert.paisa <= 0) return false;
    await _remember(alert, 'Selected message', DateTime.now());
    return true;
  });

  static Future<void> receive(PaymentAlert alert, String source, DateTime received,
      TransactionExecutor executor) => _serial(() =>
          _receive(alert, source, received, executor));

  static Future<void> _receive(PaymentAlert alert, String source, DateTime received,
      TransactionExecutor executor) async {
    if (alert.paisa <= 0) return;
    await _remember(alert, source, received);
    final record = box.get('$prefix${alert.key}') as Map;
    if (box.get('payment_auto') == true && alert.kind == 'expense' &&
        alert.time != null && record['conflict'] != true && record['done'] != true) {
      if (existingCandidates(alert).isEmpty) {
        await _post(record, executor, automatic: true);
      }
    }
  }

  static Future<void> drain(TransactionExecutor executor) => _serial(() async {
    if (!Platform.isAndroid) return;
    final pending = await channel.invokeMapMethod<String,String>('pending') ?? {};
    for (final item in pending.entries) {
      final value = jsonDecode(item.value) as Map;
      final alert = PaymentAlert.parse(value['body']);
      if (alert != null && alert.provider == value['source'] && alert.paisa > 0) {
        await _receive(alert, value['channel'] as String? ?? 'Android alert',
            DateTime.fromMillisecondsSinceEpoch(value['at']), executor);
      }
      await channel.invokeMethod<void>('ack',item.key);
    }
  });

  static String walletKey(PaymentAlert a) => 'payment_wallet/${a.provider}/${a.account ?? "default"}';
  static String? wallet(PaymentAlert a) => box.get(walletKey(a)) as String?;
  static String idFor(String key) => const Uuid().v5(Uuid.NAMESPACE_URL,'likhlo/payment/$key');

  /// Same-wallet candidates require user confirmation. An amount match
  /// alone does not identify a payment, even within a short time window.
  static List<Expense> existingCandidates(PaymentAlert alert) {
    final walletId = wallet(alert);
    final time = alert.time;
    if (alert.kind != 'expense' || walletId == null || time == null) return [];
    final linked = records.map((row) => row['ledgerId']).whereType<String>().toSet();
    return Hive.box<Expense>('expenses').values.where((entry) =>
        entry.deletedAt == null && entry.type == 'expense' && entry.category != 'Transfer' &&
        entry.walletId == walletId && !linked.contains(entry.id) &&
        entry.id != idFor(alert.key) && (entry.amount * 100).round() == alert.paisa &&
        entry.date.difference(time).abs() <= const Duration(minutes: 10)).toList();
  }

  static Future<String?> linkExisting(PaymentAlert alert, String entryId) => _serial(() async {
    final key = '$prefix${alert.key}';
    final row = box.get(key) as Map?;
    if (row == null || row['done'] == true || row['conflict'] == true ||
        !existingCandidates(PaymentAlert.fromMap(row)).any((entry) => entry.id == entryId)) {
      return 'The entry changed. Check the payment again.';
    }
    await box.put(key, {...row, 'done': true, 'ledgerId': entryId});
    return null;
  });

  static Future<String?> undo(PaymentAlert alert, TransactionExecutor executor) => _serial(() async {
    final key = '$prefix${alert.key}';
    final row = box.get(key) as Map?;
    final id = row?['ledgerId'];
    if (row == null || id is! String || row['autoSaved'] != true || row['undone'] == true) {
      return 'There is no automatic expense to undo.';
    }
    final entry = Hive.box<Expense>('expenses').get(id);
    if (entry != null && entry.deletedAt == null) {
      final result = await executor.execute(DeleteTransactionCommand(id));
      if (!result.succeeded) return result.reason ?? 'The expense could not be undone.';
    }
    await box.put(key, {...row, 'undone': true});
    return null;
  });

  /// Attach reviewed receipt details only with an exact provider reference,
  /// mapped wallet and amount. Never infer identity from the total alone.
  static Future<bool> attachReceipt({
    required String text,
    required String walletId,
    required int paisa,
    required List<Map<String, dynamic>> items,
  }) => _serial(() async {
    if (!Hive.isBoxOpen('preferences') || !Hive.isBoxOpen('expenses')) return false;
    final itemTotal = items.fold<int>(0, (total, item) {
      final amount = item['amount'];
      return amount is num && amount.isFinite ? total + (amount * 100).round() : total;
    });
    if (items.isEmpty || (itemTotal - paisa).abs() > 1) return false;
    final refs = RegExp(r'\bTID\s*:\s*(\d{5,20})\b', caseSensitive:false)
        .allMatches(text).map((m) => m[1]!).toSet();
    if (refs.length != 1) return false;
    final key = '${prefix}JazzCash/${refs.single}';
    final row = box.get(key) as Map?;
    if (row == null || row['kind'] != 'expense' || row['conflict'] == true ||
        row['amount'] != paisa || row['ledgerId'] == null) return false;
    final entry = Hive.box<Expense>('expenses').get(row['ledgerId']);
    if (entry == null || entry.deletedAt != null || entry.walletId != walletId ||
        (entry.amount * 100).round() != paisa) return false;
    await box.put(key, {...row, 'receiptItems': items, 'receiptAttached': true});
    return true;
  });

  static List<Map> matches(PaymentAlert alert) => records.where((row) =>
      row['done'] != true && row['conflict'] != true &&
      alert.pairsWith(PaymentAlert.fromMap(row))).toList();

  static Future<String?> post(Map row, TransactionExecutor executor) => _serial(() =>
      _post(box.get('$prefix${row['provider']}/${row['ref']}') as Map, executor));

  static Future<String?> _post(Map row, TransactionExecutor executor, {bool automatic = false}) async {
    if (row['done'] == true) return null;
    if (row['conflict'] == true) return 'The same reference has conflicting details.';
    var a = PaymentAlert.fromMap(row);
    Map? pair;
    if (a.kind.startsWith('transfer')) {
      final candidates = matches(a);
      if (candidates.length != 1 || matches(PaymentAlert.fromMap(candidates.single)).length != 1) {
        return 'Waiting for a unique matching transfer message.';
      }
      pair = candidates.single;
      if (a.kind == 'transferIn') {
        a = PaymentAlert.fromMap(pair);
        pair = row;
      }
    }
    if (a.kind == 'notice' || a.kind == 'review') return 'Supporting information only.';
    final from = wallet(a);
    final wallets = Hive.box<Wallet>('wallets');
    if (from == null || !wallets.containsKey(from)) return 'Choose the source wallet.';
    final date = a.time ?? DateTime.parse(row['received']);
    final id = idFor(a.key);
    Expense entry(String key, String type, String category, String walletId, String title) =>
        Expense(id:key, type:type, title:title, category:category, amount:a.paisa / 100,
          walletId:walletId, date:date, colorValue:0xff008577);
    final ledger = Hive.box<Expense>('expenses');
    LedgerCommand command;
    String ledgerId = id;
    if (pair != null) {
      final other = PaymentAlert.fromMap(pair);
      final to = wallet(other);
      if (to == null || !wallets.containsKey(to) || to == from) return 'Choose two different wallets you own.';
      ledgerId = '${id}_out';
      command = CreateTransferCommand(outgoing:entry(ledgerId,'expense','Transfer',from,'Transfer to ${wallets.get(to)!.name}'),
          incoming:entry('${id}_in','income','Transfer',to,'Transfer from ${wallets.get(from)!.name}'));
    } else {
      final loan = a.kind == 'loan', credit = a.kind == 'credit';
      command = CreateTransactionCommand(entry(id,loan || credit ? 'income' : 'expense',
        loan ? 'Udhaar' : credit ? 'Income / Allowance' : 'General',from,
        loan ? 'Borrowed from ReadyCash' : a.title));
    }
    if (!ledger.containsKey(ledgerId)) {
      final result = await executor.execute(command);
      if (!result.succeeded) return result.reason ?? 'Check the wallet balance.';
    }
    if (a.kind == 'loan') {
      final debts = await Hive.openBox<DebtEntry>('debts');
      if (!debts.containsKey(id)) await debts.put(id, DebtEntry(id:id,borrowerName:'ReadyCash',
          amount:a.paisa/100,type:'borrowed',walletId:from,dueDate:a.due,deletedAt:ledger.get(id)?.deletedAt));
    }
    final primary = box.get('$prefix${a.key}') as Map;
    await box.putAll({
      '$prefix${a.key}': {...primary,'done':true,'ledgerId':ledgerId,'autoSaved':automatic},
      if (pair != null) '$prefix${pair['provider']}/${pair['ref']}': {...pair,'done':true,'ledgerId':'${id}_in'},
    });
    return null;
  }
}
