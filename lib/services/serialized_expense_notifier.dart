import '../models/expense_model.dart';
import '../providers/expense_provider.dart';

/// Serialize mutations from the UI and the Android import bridge, using the
/// existing notifier for validation, Hive writes and index updates.
class SerializedExpenseNotifier extends ExpenseNotifier {
  Future<void> _writeTail = Future<void>.value();

  Future<T> _write<T>(Future<T> Function() action) {
    final result = _writeTail.then((_) => action());
    _writeTail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  @override
  Future<bool> addExpenses(Iterable<Expense> expenses) => _write(() => super.addExpenses(expenses));

  @override
  Future<bool> editExpense(String id, Expense updated) => _write(() => super.editExpense(id, updated));

  @override
  Future<bool> deleteExpense(String id) => _write(() => super.deleteExpense(id));

  @override
  Future<bool> deleteTransferPair(String transactionId) => _write(() => super.deleteTransferPair(transactionId));

  @override
  Future<bool> restoreExpense(String id) => _write(() => super.restoreExpense(id));

  @override
  Future<bool> restoreTransferPair(String transactionId) => _write(() => super.restoreTransferPair(transactionId));

  @override
  Future<bool> permanentlyDelete(String id) => _write(() => super.permanentlyDelete(id));

  @override
  Future<void> emptyTrash() => _write(() => super.emptyTrash());

  @override
  Future<void> reassignWallet(String fromWalletId, String toWalletId) => _write(() => super.reassignWallet(fromWalletId, toWalletId));

  @override
  Future<void> cleanupExpiredTrash({Duration retention = const Duration(days: 30)}) =>
      _write(() => super.cleanupExpiredTrash(retention: retention));
}
