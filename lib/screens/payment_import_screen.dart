import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../providers/wallet_provider.dart';
import '../models/expense_model.dart';
import '../services/payment_alert.dart';
import '../services/gmail_payment_sync.dart';
import '../services/payment_import.dart';
import '../services/transaction_executor.dart';
import '../l10n/app_strings.dart';

class PaymentImportScreen extends ConsumerStatefulWidget {
  const PaymentImportScreen({super.key});
  @override
  ConsumerState<PaymentImportScreen> createState() => _PaymentImportState();
}

class _PaymentImportState extends ConsumerState<PaymentImportScreen> with WidgetsBindingObserver {
  final senders = TextEditingController();
  final input = TextEditingController();
  bool enabled = false, access = false, working = false;
  String? status;
  DateTime? gmailSince;
  String t(String english, String urdu) => AppLanguage.read().name == 'romanUrdu' ? urdu : english;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }
  Future<void> _refresh() async {
    if (!Platform.isAndroid) return;
    try {
      final on = await PaymentImport.channel.invokeMethod<bool>('enabled') ?? false;
      final granted = await PaymentImport.channel.invokeMethod<bool>('access') ?? false;
      if (mounted) setState(() { enabled = on; access = granted; });
    } catch (_) {
      if (mounted) setState(() => status = 'Notification access unavailable.');
    }
  }
  Future<void> _run(Future<String?> Function() work) async {
    if (working) return;
    setState(() {working = true; status = null;});
    try {
      final result = await work();
      if (mounted) setState(() => status = result);
    } catch (_) {
      if (mounted) setState(() => status = t('Could not finish. Try again.', 'Mukammal nahin hua. Dobara koshish karein.'));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    senders.dispose();
    input.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final wallets = ref.watch(walletProvider);
    final executor = ref.watch(transactionExecutorProvider);
    final box = PaymentImport.box;
    return Scaffold(appBar: AppBar(title: Text(t('Payment alerts','Payment paighamaat'))),
      body: ValueListenableBuilder<Box>(valueListenable:box.listenable(),builder: (_,__,___) {
        final gmail = GmailPaymentSync.config;
        final rows = PaymentImport.records.toList().reversed;
        return ListView(padding:const EdgeInsets.all(16), children:[
          if (Platform.isAndroid) ...[
            SwitchListTile(value:enabled,title:Text(t('Capture SMS and JazzCash app alerts','Naye payment alerts parhein')),
              subtitle:Text(t('Reads recognized JazzCash, Easypaisa and UBL notifications on this phone. Review is the default.',
                'Is phone par JazzCash, Easypaisa aur UBL ke pehchane hue alerts parhta hai. Pehle review hota hai.')),
              onChanged:working ? null : (v) => _run(() async {
                await PaymentImport.channel.invokeMethod<void>('configure',v);
                if (!v && gmail == null) await box.put('payment_auto',false);
                await _refresh(); return null;
              })),
            if (enabled && !access) TextButton(onPressed:()=>_run(() async {
              await PaymentImport.channel.invokeMethod<void>('openAccess'); return null;
            }),child:Text(t('Allow Android notification access','Android notification access dein'))),
            if (gmail == null) ...[
              TextField(controller: senders, keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(labelText: t('Bank email senders', 'Bank ke email addresses'),
                  helperText: t('Separate full addresses with commas.', 'Poore addresses comma se alag karein.'))),
              TextButton(onPressed: working ? null : () async {
                final today = DateTime.now();
                final chosen = await showDatePicker(context: context, initialDate: gmailSince ?? today,
                    firstDate: DateTime(2004), lastDate: today);
                if (chosen != null && mounted) setState(() => gmailSince = chosen);
              }, child: Text(gmailSince == null ? t('Start with new emails', 'Nayi emails se shuru karein') :
                  MaterialLocalizations.of(context).formatMediumDate(gmailSince!))),
              TextButton(onPressed: working ? null : () => _run(() async {
                try {
                  if (await GmailPaymentSync.connect(senders.text, since: gmailSince)) {
                    await GmailPaymentSync.sync(executor);
                  }
                } on FormatException {
                  return t('Enter 1–10 bank email addresses.', '1 se 10 bank email addresses dein.');
                }
                return null;
              }), child: Text(t('Connect Gmail', 'Gmail connect karein'))),
              Text(t('Gmail requests read-only mailbox access. Likhlo checks new alerts from your selected senders while the app is open.',
                'Gmail mailbox parhne ki ijazat mangta hai. App khuli ho to Likhlo chune hue senders ke naye alerts check karta hai.')),
            ] else ...[
              Text('Gmail · ${gmail['account']}'),
              Text((gmail['senders'] as List).join(', ')),
              Wrap(children: [
                TextButton(onPressed: working ? null : () => _run(() async {
                  final count = await GmailPaymentSync.sync(executor);
                  return t('Recognized $count payment emails.', '$count payment emails pehchani gayin.');
                }), child: Text(t('Sync now', 'Abhi sync karein'))),
                TextButton(onPressed: working ? null : () => _run(() async {
                  await GmailPaymentSync.disconnect();
                  if (!enabled) await box.put('payment_auto', false);
                  return null;
                }), child: Text(t('Disconnect Gmail', 'Gmail disconnect karein'))),
              ]),
            ],
            if ((enabled && access) || gmail != null) SwitchListTile(value:box.get('payment_auto')==true,
              title:Text(t('Automatically save recognized expenses','Pehchane hue kharchay khud save karein')),
              subtitle:Text(t('Applies to new alerts after a wallet has been mapped.','Wallet chunne ke baad naye alerts par lagu hoga.')),
              onChanged:(v)=>box.put('payment_auto',v)),
          ],
          TextField(controller:input,minLines:2,maxLines:5,decoration:InputDecoration(
            labelText:t('Paste one SMS or email','Ek SMS ya email paste karein'))),
          TextButton(onPressed:working ? null : ()=>_run(() async {
            final ok=await PaymentImport.paste(input.text);
            if(ok) input.clear();
            return ok ? t('Message recognized.','Paigham pehchan liya.') : t('No supported completed payment found.','Koi pehchani hui mukammal payment nahin mili.');
          }),child:Text(t('Read message','Paigham parhein'))),
          if(status!=null) Text(status!,style:Theme.of(context).textTheme.bodyMedium),
          for(final row in rows) Builder(builder:(context) {
            final a = PaymentAlert.fromMap(row);
            final selected = PaymentImport.wallet(a);
            final done=row['done']==true, transfer=a.kind.startsWith('transfer');
            final candidates = done || row['conflict'] == true
                ? const <Expense>[]
                : PaymentImport.existingCandidates(a);
            final terms = [
              if(a.weeklyFee!=null) 'Rs ${(a.weeklyFee!/100).toStringAsFixed(2)} / week',
              if(a.due!=null) 'Due ${a.due!.toIso8601String().substring(0,10)}',
            ];
            return Card(child:Padding(padding:const EdgeInsets.all(12),child:Column(
              crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text('${a.provider} · ${a.title} · Rs ${(a.paisa/100).toStringAsFixed(2)}'),
              if (row['sources'] is List) Text((row['sources'] as List).join(' · ')),
              if(row['receiptAttached']==true) ...[
                Text(t('Receipt attached','Receipt laga di gayi')),
                for(final item in (row['receiptItems'] as List? ?? const []))
                  Text("${item['title']} · Rs ${item['amount']}"),
              ],
              if(terms.isNotEmpty) Text(terms.join(' · ')),
              if(row['conflict']==true) Text(t('Conflicting reference. Check the original messages.','Reference mein farq hai. Asal paigham dekhein.'))
              else if(done) ...[
                Text(row['undone'] == true ? t('Undone', 'Wapas le liya') :
                    row['ledgerId']==null ? t('Dismissed','Hata diya') : t('Recorded','Darj hai')),
                if (row['autoSaved'] == true && row['undone'] != true)
                  TextButton(onPressed: working ? null : () => _run(() => PaymentImport.undo(a, executor)),
                    child: Text(t('Undo expense', 'Kharcha wapas lein'))),
              ]
              else ...[
                if(a.kind!='notice') DropdownButton<String>(isExpanded:true,
                  hint:Text(t('Choose your wallet','Apna wallet chunein')),
                  value:wallets.any((w)=>w.id==selected) ? selected : null,
                  items:[for(final w in wallets) DropdownMenuItem(value:w.id,child:Text(w.name))],
                  onChanged:(id)=>box.put(PaymentImport.walletKey(a),id)),
                if(transfer) Text(PaymentImport.matches(a).length==1 ?
                    t('Matching transfer found. Confirm both wallets belong to you.','Transfer match hua. Dono wallets apne honay ki tasdeeq karein.') :
                    t('Waiting for matching debit and credit.','Debit aur credit ke match ka intezar hai.')),
                if (candidates.isNotEmpty) ...[
                  Text(t('Did you already record this payment?', 'Kya yeh payment pehle darj ki thi?')),
                  for (final entry in candidates)
                    TextButton(
                      onPressed: working ? null : () => _run(() => PaymentImport.linkExisting(a, entry.id)),
                      child: Text(t('Link ${entry.title}', '${entry.title} se jorein')),
                    ),
                ],
                if(a.kind=='notice') Text(t('Supporting debit advice.','Debit ki mazeed tafseel.'))
                else if(a.kind!='review') TextButton(onPressed:working ? null : ()=>_run(()=>PaymentImport.post(row,executor)),
                  child:Text(transfer ? t('Confirm own transfer','Apna transfer darj karein') :
                    a.kind=='loan' ? t('Record borrowed money','Qarz darj karein') :
                    a.kind=='credit' ? t('Confirm as income','Aamdani ki tasdeeq karein') : candidates.isNotEmpty ? t('Save as a separate expense', 'Alag kharcha save karein')
                        : t('Save expense','Kharcha save karein'))),
                TextButton(onPressed:working ? null : ()=>PaymentImport.dismiss(a),
                  child:Text(t('Dismiss','Hata dein'))),
              ],
            ])));
          }),
        ]);
      }));
  }
}
