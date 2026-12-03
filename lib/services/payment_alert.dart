/// Local parsers for individual completed-payment messages. Amounts are stored
/// in paisa so matching two providers does not rely on floating-point equality.
class PaymentAlert {
  final String provider, kind, reference, title;
  final int paisa;
  final DateTime? time;
  final String? account, peer;
  final int? weeklyFee;
  final DateTime? due;
  const PaymentAlert(this.provider, this.kind, this.reference, this.title,
      this.paisa, this.time, {this.account, this.peer, this.weeklyFee, this.due});

  String get key => '$provider/$reference';
  Map<String, dynamic> toMap() => {
    'provider': provider, 'kind': kind, 'ref': reference, 'title': title,
    'amount': paisa, 'time': time?.toIso8601String(), 'account': account,
    'peer': peer, 'weeklyFee': weeklyFee, 'due': due?.toIso8601String(),
  };
  factory PaymentAlert.fromMap(Map m) => PaymentAlert(m['provider'], m['kind'],
      m['ref'], m['title'], m['amount'], DateTime.tryParse(m['time'] ?? ''),
      account: m['account'], peer: m['peer'], weeklyFee: m['weeklyFee'],
      due: DateTime.tryParse(m['due'] ?? ''));

  bool pairsWith(PaymentAlert other) {
    final outgoing = kind == 'transferOut' ? this : other;
    final incoming = kind == 'transferIn' ? this : other;
    if (outgoing.kind != 'transferOut' || incoming.kind != 'transferIn' ||
        paisa != other.paisa || time == null || other.time == null) return false;
    return outgoing.peer != null && outgoing.peer == incoming.account &&
        time!.difference(other.time!).inMilliseconds.abs() < 60000 &&
        time!.minute == other.time!.minute;
  }

  static const _number = r'([0-9]{1,10}(?:,[0-9]{3}){0,2}(?:\.[0-9]{1,2})?)';
  static int _paisa(String number) {
    final parts = number.replaceAll(',', '').split('.');
    return int.parse(parts.first) * 100 +
        (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
  }

  static DateTime? _date(String text) {
    final m = RegExp(r'\b(\d{4}-\d\d-\d\d|\d{1,2}[-/](?:[A-Za-z]{3}|\d{1,2})[-/]\d{2,4})(?:\s*(?:at|,)?\s*(\d{1,2}):(\d\d)(?::(\d\d))?\s*(AM|PM)?)?',caseSensitive:false).firstMatch(text);
    if (m == null) return null;
    final parts = m[1]!.toUpperCase().split(RegExp('[-/]'));
    final iso = parts.first.length == 4;
    var year = int.parse(iso ? parts.first : parts.last);
    if (year < 100) year += 2000;
    final month = int.tryParse(parts[1]) ??
        ('JAN FEB MAR APR MAY JUN JUL AUG SEP OCT NOV DEC'.split(' ').indexOf(parts[1]) + 1);
    final day = int.parse(iso ? parts.last : parts.first);
    var hour = int.parse(m[2] ?? '0');
    if (m[5] != null) hour = hour % 12 + (m[5]!.toUpperCase() == 'PM' ? 12 : 0);
    final minute = int.parse(m[3] ?? '0'), second = int.parse(m[4] ?? '0');
    final date = DateTime(year, month, day, hour, minute, second);
    return date.year == year && date.month == month && date.day == day &&
        hour < 24 && minute < 60 && second < 60 ? date : null;
  }

  static PaymentAlert? parse(String raw) {
    final s = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.length > 12000 || RegExp(r'\b(?:OTP|pending|failed|reversed|refunded|unsuccessful|declined|verification code)\b',caseSensitive:false).hasMatch(s)) return null;
    String? field(String pattern) => RegExp(pattern,caseSensitive:false).firstMatch(s)?[1];
    final refs = RegExp(r'\b(?:TID|Tx ID|Transaction ID|Transaction Reference)\s*:?\s*([0-9]{5,20})\b',caseSensitive:false).allMatches(s).map((m)=>m[1]!).toSet();
    if (refs.length > 1) return null;
    final ref = refs.isEmpty ? null : refs.single;
    final rs = r'\b(?:Rs\.?|PKR)\s*' + _number;
    final amount = field(rs + r'\s+(?:received from ReadyCash|ReadyCash (?:Loan has successfully been processed|has been added to your JazzCash Mobile Account))');
    if (amount != null && ref != null) {
      final fee = field(r'Fee:\s*Rs\.?\s*' + _number + r'\s+per week');
      final dueText = field(r'Due Date:\s*([0-9-]+(?:\s+[0-9:]+)?)');
      return PaymentAlert('JazzCash','loan',ref,'ReadyCash',_paisa(amount),
          dueText == null ? _date(s) : null, weeklyFee: fee == null ? null : _paisa(fee),
          due: dueText == null ? null : _date(dueText));
    }
    final easypaisa = RegExp(r'\beasypaisa\b', caseSensitive: false).hasMatch(s);
    if (easypaisa && ref != null) {
      final purchase = field(rs + r'\s+(?:has been |was )?paid to\b');
      final deposit = field(rs + r'\s+(?:has been |was )?received from\b');
      if ((purchase == null) != (deposit == null)) {
        return PaymentAlert('Easypaisa', purchase != null ? 'expense' : 'credit',
            ref, purchase != null ? 'Easypaisa payment' : 'Easypaisa credit',
            _paisa((purchase ?? deposit)!), _date(s));
      }
    }
    final out = field(rs + r'\s+has been successfully sent to\b');
    final destination = field(r'IBAN No:\s*\*+(\d{4})\b');
    if (out != null && ref != null && destination != null && s.toUpperCase().contains('RAAST')) {
      return PaymentAlert('JazzCash','transferOut',ref,'RAAST transfer',_paisa(out),_date(s),peer:destination);
    }
    final incoming = field(rs + r'\s+has been received in your Account No');
    if (incoming != null && ref != null && s.toUpperCase().contains('RAAST')) {
      return PaymentAlert('ABL','transferIn',ref,'RAAST credit',_paisa(incoming),_date(s),
          account:field(r'Account No:\s*\*+(\d{4})'),peer:field(r'Sender Account\s*:\s*\*+(\d{4})'));
    }
    final paid = field(rs + r'\s+paid via JazzCash');
    if (paid != null && ref != null) {
      final fee = field(r'Fee\s*:?\s*Rs\.?\s*' + _number);
      return PaymentAlert('JazzCash', fee != null && _paisa(fee)==0 ? 'expense' : 'review',
          ref,'JazzCash payment',_paisa(paid),_date(s));
    }
    final insurance = field(rs + r'\s+sent to STATE LIFE INS CO');
    if (insurance != null && ref != null && s.toUpperCase().contains('FROM YOUR UBL')) {
      return PaymentAlert('UBL','expense',ref,'Insurance',_paisa(insurance),_date(s),
          account: field(r'UBL A/C\s*\*+(\d{4})'));
    }
    final debit = field(r'is debited with\s*' + rs + r'\s+on\b');
    if (debit != null && s.toLowerCase().contains('for insurance policy')) {
      final date = _date(s), account = field(r'a/c\s*[0-9]*\*+(\d{4})');
      if (account == null || date == null) return null;
      return PaymentAlert('UBL','notice','notice-${date.toIso8601String()}-$account-${_paisa(debit)}',
          'Insurance debit advice',_paisa(debit),date,account:account);
    }
    final credit = field(rs + r'\s+received from\b');
    if (credit != null && ref != null && s.toUpperCase().contains('VIA RAAST')) {
      return PaymentAlert('UBL','credit',ref,'Incoming RAAST payment',_paisa(credit),_date(s),
          account:field(r'A/C\s*\**(\d{4})\b'));
    }
    return null;
  }
}
