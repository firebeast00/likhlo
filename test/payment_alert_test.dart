import 'dart:convert';
import 'package:student_expense_manager/services/gmail_payment_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_expense_manager/services/payment_alert.dart';

void main() {
  const sender = 'alerts@bank.example';
  const text = 'Easypaisa: PKR 850 paid to ABC Mart on 03/12/2026. '
      'A/C ****7632. Balance PKR 12,400. Transaction ID: 123456';
  Map payload(String type, String body, {String auth = 'pass', String from = sender}) => {
    'headers': [
      {'name': 'From', 'value': 'Bank <$from>'},
      {'name': 'Authentication-Results',
       'value': 'mx.google.com; dmarc=$auth header.from=bank.example;'},
    ],
    'mimeType': type,
    'body': {'data': base64Url.encode(utf8.encode(body))},
  };
  test('HTML email and SMS represent the same purchase', () {
    final email = GmailPaymentSync.parseMessage(
        payload('text/html', '<p>${text.replaceAll('850 paid', '850</p><p>paid')}</p>'), [sender]);
    expect(email?.paisa, 85000);
    expect(email?.key, PaymentAlert.parse(text)?.key);
    expect(PaymentAlert.parse(text.replaceFirst('123456', '123457'))?.key, isNot(email?.key));
  });
  test('rejects spoofed senders, unselected senders and pending payments', () {
    for (final message in [
      payload('text/plain', text, auth: 'fail'),
      payload('text/plain', text, from: 'other@bank.example'),
      payload('text/plain', 'Pending: $text'),
    ]) {
      expect(GmailPaymentSync.parseMessage(message, [sender]), isNull);
    }
  });

  const sent = 'An amount of Rs. 40000 has been successfully sent to Example of IBAN No: ****1234 on 2026-11-30 at 16:47:51. TID:1000001 via RAAST';
  const received = 'PKR 40,000.00 has been received in your Account No: ***1234 on Monday, 30-Nov-2026 at 04:47 PM. Transaction Description: RAAST Transfer Sender Account: ***8888 Transaction Reference: 200001';

  test('two provider references describe opposite legs of one own transfer', () {
    final out = PaymentAlert.parse(sent)!;
    final incoming = PaymentAlert.parse(received)!;
    expect(out.paisa, 4000000);
    expect(out.key, isNot(incoming.key));
    expect(out.pairsWith(incoming), isTrue);
    expect(incoming.pairsWith(out), isTrue);
    for (final different in [
      received.replaceAll('1234', '4321'),
      received.replaceAll('04:47', '05:47'),
      received.replaceAll('40,000', '41,000'),
    ]) {
      expect(out.pairsWith(PaymentAlert.parse(different)!), isFalse);
    }
  });

  test('one ReadyCash principal, metadata-only weekly charge and due date', () {
    final alerts = [
      'Rs 5,000.00 received from ReadyCash on 30-11-2026 at 16:46:14. Fee: Rs 0.00. TID: 300001',
      'Rs 5000 ReadyCash Loan has successfully been processed. Fee: Rs 250 per week, Due Date: 2026-12-27 23:59:59. TID: 300001',
      'Rs 5,000.00 ReadyCash has been added to your JazzCash Mobile Account. Balance: Rs 40,305.44. TID: 300001',
    ].map((text) => PaymentAlert.parse(text)!).toList();
    expect(alerts.map((a) => a.key).toSet(), {'JazzCash/300001'});
    expect(alerts.every((a) => a.kind == 'loan' && a.paisa == 500000), isTrue);
    expect(alerts[1].weeklyFee, 25000);
    expect(alerts[1].due, DateTime(2026, 12, 27, 23, 59, 59));
  });

  test('separates payments, a supporting insurance advice and a credit', () {
    for (final amount in [1140, 400]) {
      final a = PaymentAlert.parse('Rs ${amount}.0 paid via JazzCash, A/C: 000000000 on 25/11/2026, 20:00:41. Fee Rs 0.0, Balance: Rs 1575.44. TID: 400001. IBAN: ****1234')!;
      expect(a.paisa, amount * 100);
      expect(a.kind, 'expense');
    }
    expect(PaymentAlert.parse('PKR 25,190 sent to STATE LIFE INS CO* UBL from your UBL A/C *1234 on 27-OCT-2026 12:10 via FT. Tx ID 500001.')?.kind, 'expense');
    expect(PaymentAlert.parse('Your a/c 1100****1234 is debited with Rs.25190 on 27-OCT-26 for insurance policy.')?.kind, 'notice');
    expect(PaymentAlert.parse('Dear Customer, PKR 61,687 received from ANK:GOSD A/C 1234 on 25-NOV-2026 13:38 via RAAST for TX ID 600001.')?.kind, 'credit');
    expect(PaymentAlert.parse('OTP 123456. $sent'), isNull);
    expect(PaymentAlert.parse('$sent $received'), isNull);
  });
}
