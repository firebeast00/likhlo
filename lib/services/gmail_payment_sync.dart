import 'dart:convert';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'payment_alert.dart';
import 'payment_import.dart';
import 'transaction_executor.dart';

/// Imports individual payment alerts from explicitly selected senders.
class GmailPaymentSync {
  static const _clientId = String.fromEnvironment('LIKHLO_GOOGLE_WEB_CLIENT_ID');
  static final _google = GoogleSignIn(
    serverClientId: _clientId.isEmpty ? null : _clientId,
    scopes: ['https://www.googleapis.com/auth/gmail.readonly'],
  );
  static const _key = 'payment_gmail';
  static Map? get config => PaymentImport.box.get(_key) as Map?;
  static Future<int>? _running;

  static Future<bool> connect(String input, {DateTime? since}) async {
    final senders = input.toLowerCase().split(',').map((s) => s.trim()).toSet();
    final address = RegExp(r'^[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+$');
    if (senders.isEmpty || senders.length > 10 || !senders.every(address.hasMatch)) {
      throw const FormatException('Enter up to ten full sender addresses.');
    }
    final account = await _google.signIn();
    if (account == null) return false;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await PaymentImport.box.put(_key, {
      'account': account.email,
      'senders': senders.toList(),
      'after': (since == null ? now : since.millisecondsSinceEpoch ~/ 1000) - 1,
      'session': DateTime.now().microsecondsSinceEpoch,
    });
    return true;
  }

  static Future<void> disconnect() async {
    await PaymentImport.box.delete(_key);
    try {
      await _google.disconnect();
    } finally {
      await _google.signOut();
    }
  }

  static Future<int> sync(TransactionExecutor executor) =>
      _running ??= _sync(executor).whenComplete(() { _running = null; });

  static Future<int> _sync(TransactionExecutor executor) async {
    final settings = config;
    if (settings == null) return 0;
    bool active() => config?['session'] == settings['session'];
    final account = _google.currentUser ?? await _google.signInSilently();
    if (account == null || account.email != settings['account']) {
      throw StateError('Reconnect Gmail.');
    }
    final senders = List<String>.from(settings['senders']);
    final client = http.Client();
    try {
      final headers = await account.authHeaders;
      Future<Map?> fetch(String path, Map<String, String> query) async {
        final response = await client.get(Uri.https('gmail.googleapis.com',
            '/gmail/v1/users/me/messages$path', query), headers: headers)
            .timeout(const Duration(seconds: 20));
        if (path.isNotEmpty && response.statusCode == 404) return null;
        if (response.statusCode != 200) {
          throw StateError('Gmail returned ${response.statusCode}.');
        }
        return jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      }

      final end = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final after = settings['after'] as int;
      if (end <= after + 1) return 0;
      final query = '{${senders.map((s) => 'from:$s').join(' ')}} '
          'after:$after before:$end';
      String? page;
      var recognized = 0;
      do {
        if (!active()) return recognized;
        final list = await fetch('', {'q': query, 'maxResults': '100',
          if (page != null) 'pageToken': page});
        for (final message in list?['messages'] ?? const []) {
          if (!active()) return recognized;
          final data = await fetch('/${message['id']}', {'format': 'full'});
          if (data == null || !active()) continue;
          final payload = data['payload'] as Map;
          final alert = parseMessage(payload, senders);
          final at = int.tryParse(data['internalDate']?.toString() ?? '');
          if (alert == null || at == null) continue;
          await PaymentImport.receive(alert, 'Gmail', DateTime.fromMillisecondsSinceEpoch(at), executor);
          recognized++;
        }
        page = list?['nextPageToken'] as String?;
      } while (page != null);
      if (active()) await PaymentImport.box.put(_key, {...settings, 'after': end - 1});
      return recognized;
    } finally {
      client.close();
    }
  }

  static PaymentAlert? parseMessage(Map payload, List<String> senders) {
    final headers = List<Map>.from(payload['headers'] ?? const []);
    final from = headers.where((h) => h['name'].toString().toLowerCase() == 'from');
    if (from.length != 1) return null;
    final field = from.single['value'].toString().trim().toLowerCase();
    final sender = RegExp(r'^[^<>@,]*<([^<>]+)>$').firstMatch(field)?[1] ?? field;
    if (!senders.contains(sender)) return null;
    final domain = RegExp.escape(sender.split('@').last);
    final authentication = headers.where((h) =>
        h['name'].toString().toLowerCase() == 'authentication-results' &&
        h['value'].toString().trimLeft().startsWith('mx.google.com;'));
    if (authentication.isEmpty || !RegExp(
        r'\bdmarc=pass\b[^;]*?\bheader\.from=' + domain + r'(?=[;\s]|$)',
        caseSensitive: false).hasMatch(authentication.first['value'].toString())) return null;

    String? body(Map part) {
      if ((part['filename'] ?? '') != '') return null;
      final type = part['mimeType'];
      if (type == 'text/plain' || type == 'text/html') {
        final encoded = part['body']?['data'];
        if (encoded is! String || encoded.length > 160000) return null;
        try {
          final decoded = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
          if (type == 'text/plain') return decoded;
          final fragment = html.parse(decoded).body;
          if (fragment == null) return null;
          for (final element in fragment.querySelectorAll('script, style, blockquote')) {
            element.remove();
          }
          for (final element in fragment.querySelectorAll('br')) {
            element.replaceWith(dom.Text(' '));
          }
          for (final element in fragment.querySelectorAll('p, div, td, tr')) {
            element.nodes.add(dom.Text(' '));
          }
          return fragment.text;
        } on FormatException {
          return null;
        }
      }
      if (type == 'multipart/alternative' || type == 'multipart/mixed' ||
          type == 'multipart/related') {
        for (final child in List<Map>.from(part['parts'] ?? const [])) {
          final text = body(child);
          if (text != null) return text;
        }
      }
      return null;
    }
    final text = body(payload);
    return text == null ? null : PaymentAlert.parse(text);
  }
}
