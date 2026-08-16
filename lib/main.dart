import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DB.instance.init();
  runApp(const InvoiceApp());
}

// ============================================================
// DATABASE
// ============================================================

class DB {
  DB._();
  static final instance = DB._();
  Database? _db;

  Future<void> init() async {
    final dir = await getApplicationDocumentsDirectory();
    _db = await openDatabase(
      p.join(dir.path, 'invoice_manager.db'),
      version: 2,
      onCreate: (db, v) async {
        await db.execute('''
          CREATE TABLE companies(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL, address TEXT, gstin TEXT, state TEXT,
            state_code TEXT, pincode TEXT, phone TEXT, email TEXT, logo TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE parties(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL, address TEXT, gstin TEXT, state TEXT,
            state_code TEXT, pincode TEXT, place_supply TEXT, phone TEXT, email TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE items(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL, hsn TEXT, unit TEXT, default_rate REAL, gst REAL
          )
        ''');
        await db.execute('''
          CREATE TABLE invoices(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            invoice_no TEXT NOT NULL, invoice_date TEXT NOT NULL, billing_month TEXT,
            company_id INTEGER, party_id INTEGER, place_supply TEXT,
            narration TEXT, declaration TEXT, subtotal REAL DEFAULT 0,
            tax REAL DEFAULT 0, charges REAL DEFAULT 0, charges_gst REAL DEFAULT 0,
            grand_total REAL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE invoice_items(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            invoice_id INTEGER, item_name TEXT, hsn TEXT, description TEXT,
            qty REAL, unit TEXT, rate REAL, gst REAL,
            amount REAL, tax_amount REAL
          )
        ''');
        await db.execute('''
          CREATE TABLE charges(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            invoice_id INTEGER, name TEXT, amount REAL,
            gst_applicable INTEGER DEFAULT 0, gst_percent REAL DEFAULT 0, gst_amount REAL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE daily_records(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            record_date TEXT NOT NULL, item_name TEXT, truck_no TEXT,
            pcs REAL DEFAULT 0, qty REAL DEFAULT 0, unit TEXT DEFAULT 'MTS'
          )
        ''');
        await db.execute('''
          CREATE TABLE settings(
            key TEXT PRIMARY KEY, value TEXT
          )
        ''');
        await _seedSettings(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) {
          for (final stmt in [
            'ALTER TABLE invoices ADD COLUMN billing_month TEXT',
            'ALTER TABLE invoices ADD COLUMN charges_gst REAL DEFAULT 0',
            'ALTER TABLE charges ADD COLUMN gst_applicable INTEGER DEFAULT 0',
            'ALTER TABLE charges ADD COLUMN gst_percent REAL DEFAULT 0',
            'ALTER TABLE charges ADD COLUMN gst_amount REAL DEFAULT 0',
          ]) {
            try {
              await db.execute(stmt);
            } catch (_) {}
          }
          try {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS daily_records(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                record_date TEXT NOT NULL, item_name TEXT, truck_no TEXT,
                pcs REAL DEFAULT 0, qty REAL DEFAULT 0, unit TEXT DEFAULT 'MTS'
              )
            ''');
          } catch (_) {}
          await _seedSettings(db, onlyMissing: true);
        }
      },
    );
  }

  static Future<void> _seedSettings(Database db, {bool onlyMissing = false}) async {
    final defaults = <String, String>{
      'prefix': 'INV/',
      'starting_number': '1',
      'next_number': '1',
      'financial_year': currentFY(),
      'declaration':
          'We hereby declare that this invoice shows the actual price of the goods described and that all particulars are true and correct.',
      'field_hsn': '1',
      'field_gst': '1',
      'field_additional_charges': '1',
      'field_additional_charges_gst': '1',
    };
    for (final e in defaults.entries) {
      if (onlyMissing) {
        final r = await db.query('settings', where: 'key=?', whereArgs: [e.key]);
        if (r.isNotEmpty) continue;
      }
      await db.insert('settings', {'key': e.key, 'value': e.value},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Database get db => _db!;

  static String currentFY() {
    final now = DateTime.now();
    final y = now.month >= 4 ? now.year : now.year - 1;
    return '$y-${(y + 1).toString().substring(2)}';
  }

  Future<String> setting(String key, [String fallback = '']) async {
    final r = await db.query('settings', where: 'key=?', whereArgs: [key]);
    return r.isEmpty ? fallback : (r.first['value'] ?? fallback).toString();
  }

  Future<void> setSetting(String key, String value) async {
    await db.insert('settings', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, String>> allSettings() async {
    final rows = await db.query('settings');
    return {for (final r in rows) r['key'].toString(): (r['value'] ?? '').toString()};
  }

  Future<Map<String, dynamic>> exportAll() async {
    return {
      'backup_version': 1,
      'backup_date': DateTime.now().toIso8601String(),
      'companies': await db.query('companies'),
      'parties': await db.query('parties'),
      'items': await db.query('items'),
      'invoices': await db.query('invoices'),
      'invoice_items': await db.query('invoice_items'),
      'charges': await db.query('charges'),
      'daily_records': await db.query('daily_records'),
      'settings': await db.query('settings'),
    };
  }

  Future<void> replaceAll(Map<String, dynamic> data) async {
    await db.transaction((txn) async {
      for (final t in ['invoice_items', 'charges', 'daily_records', 'invoices', 'items', 'parties', 'companies', 'settings']) {
        await txn.delete(t);
      }
      for (final t in ['companies', 'parties', 'items', 'invoices', 'invoice_items', 'charges', 'daily_records', 'settings']) {
        final rows = (data[t] as List? ?? []).cast<Map>();
        for (final row in rows) {
          await txn.insert(t, Map<String, dynamic>.from(row));
        }
      }
    });
  }

  Future<void> mergeAll(Map<String, dynamic> data) async {
    await db.transaction((txn) async {
      for (final t in ['companies', 'parties', 'items', 'invoices', 'invoice_items', 'charges', 'daily_records']) {
        final rows = (data[t] as List? ?? []).cast<Map>();
        for (final row in rows) {
          final m = Map<String, dynamic>.from(row);
          final id = m.remove('id');
          if (id != null) {
            final exists = await txn.query(t, where: 'id=?', whereArgs: [id]);
            if (exists.isEmpty) {
              await txn.insert(t, m);
            }
          } else {
            await txn.insert(t, m);
          }
        }
      }
      final settings = (data['settings'] as List? ?? []).cast<Map>();
      for (final row in settings) {
        await txn.insert('settings', Map<String, dynamic>.from(row),
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }
}

// ============================================================
// MONTH HELPERS
// ============================================================

class MonthUtil {
  static String keyFor(DateTime d) => DateFormat('yyyy-MM').format(d);
  static String currentKey() => keyFor(DateTime.now());

  static String label(String? key) {
    if (key == null || key.trim().isEmpty) return '';
    final parts = key.split('-');
    if (parts.length != 2) return key;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null) return key;
    return DateFormat('MMMM yyyy').format(DateTime(y, m));
  }

  static List<String> range({int back = 24, int forward = 6}) {
    final now = DateTime.now();
    final list = <String>[];
    for (int i = -back; i <= forward; i++) {
      final d = DateTime(now.year, now.month + i, 1);
      list.add(keyFor(d));
    }
    return list;
  }
}

class MonthDropdown extends StatelessWidget {
  final String value; // 'ALL' or 'yyyy-MM'
  final bool allowAll;
  final ValueChanged<String> onChanged;
  const MonthDropdown({super.key, required this.value, required this.onChanged, this.allowAll = true});

  @override
  Widget build(BuildContext context) {
    final months = MonthUtil.range();
    if (value != 'ALL' && !months.contains(value)) {
      months.add(value);
      months.sort();
    }
    return DropdownButtonFormField<String>(
      value: value,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Month', border: OutlineInputBorder(), isDense: true),
      items: [
        if (allowAll) const DropdownMenuItem<String>(value: 'ALL', child: Text('All Months')),
        ...months.map((m) => DropdownMenuItem<String>(value: m, child: Text(MonthUtil.label(m)))),
      ],
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }
}

// ============================================================
// APP SHELL
// ============================================================

class InvoiceApp extends StatelessWidget {
  const InvoiceApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Invoice Manager',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int tab = 0;
  @override
  Widget build(BuildContext context) {
    final pages = [
      const DashboardPage(),
      const InvoiceListPage(),
      const DailyRecordPage(),
      const MastersPage(),
      const SettingsPage(),
    ];
    return Scaffold(
      body: pages[tab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.receipt_long), label: 'Invoices'),
          NavigationDestination(icon: Icon(Icons.local_shipping), label: 'Daily'),
          NavigationDestination(icon: Icon(Icons.people), label: 'Masters'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int invoiceCount = 0, recordCount = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    invoiceCount = Sqflite.firstIntValue(await DB.instance.db.rawQuery('SELECT COUNT(*) FROM invoices')) ?? 0;
    recordCount = Sqflite.firstIntValue(await DB.instance.db.rawQuery('SELECT COUNT(*) FROM daily_records')) ?? 0;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Invoice Manager')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(children: [
                    const Text('Total Invoices', style: TextStyle(fontSize: 14)),
                    Text('$invoiceCount', style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
                  ]),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(children: [
                    const Text('Daily Records', style: TextStyle(fontSize: 14)),
                    Text('$recordCount', style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
                  ]),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('NEW INVOICE'),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const InvoiceEditor()));
              load();
            },
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('NEW DAILY RECORD'),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => const DailyRecordEditor()));
              load();
            },
          ),
        ]),
      ),
    );
  }
}

// ============================================================
// INVOICE LIST (with month filter, multi/single download)
// ============================================================

class InvoiceListPage extends StatefulWidget {
  const InvoiceListPage({super.key});
  @override
  State<InvoiceListPage> createState() => _InvoiceListPageState();
}

class _InvoiceListPageState extends State<InvoiceListPage> {
  List<Map<String, dynamic>> rows = [];
  String selectedMonth = MonthUtil.currentKey();
  bool selectMode = false;
  Set<int> selected = {};

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (selectedMonth == 'ALL') {
      rows = await DB.instance.db.query('invoices', orderBy: 'id DESC');
    } else {
      rows = await DB.instance.db
          .query('invoices', where: 'billing_month=?', whereArgs: [selectedMonth], orderBy: 'id DESC');
    }
    selected.clear();
    if (mounted) setState(() {});
  }

  Future<void> downloadSelected() async {
    final list = rows.where((r) => selected.contains(r['id'] as int)).toList();
    if (list.isEmpty) return;
    final bytes = await PdfService.buildMergedInvoicePdf(list);
    final name = 'Invoices_${selectedMonth}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf';
    await PdfService.shareBytes(bytes, name);
    if (mounted) setState(() {
      selectMode = false;
      selected.clear();
    });
  }

  Future<void> downloadAllForMonth() async {
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No invoices to download')));
      return;
    }
    final bytes = await PdfService.buildMergedInvoicePdf(rows);
    final name = 'Invoices_${selectedMonth}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf';
    await PdfService.shareBytes(bytes, name);
  }

  void showInvoiceActions(Map<String, dynamic> r) {
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Wrap(children: [
          ListTile(
            leading: const Icon(Icons.edit),
            title: const Text('Edit'),
            onTap: () async {
              Navigator.pop(context);
              await Navigator.push(
                  context, MaterialPageRoute(builder: (_) => InvoiceEditor(editingInvoiceId: r['id'] as int)));
              load();
            },
          ),
          ListTile(
            leading: const Icon(Icons.share),
            title: const Text('Share PDF'),
            onTap: () async {
              Navigator.pop(context);
              final bytes = await PdfService.buildInvoicePdfBytes(r);
              await PdfService.shareBytes(bytes, '${r['invoice_no']}.pdf');
            },
          ),
          ListTile(
            leading: const Icon(Icons.download),
            title: const Text('Download PDF'),
            onTap: () async {
              Navigator.pop(context);
              final bytes = await PdfService.buildInvoicePdfBytes(r);
              final file =
                  await PdfService.saveBytes(bytes, '${r['invoice_no'].toString().replaceAll('/', '-')}.pdf');
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved: ${file.path}')));
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete, color: Colors.red),
            title: const Text('Delete'),
            onTap: () async {
              Navigator.pop(context);
              final ok = await showDialog<bool>(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text('Delete invoice?'),
                  content: Text('Delete ${r['invoice_no']}? This cannot be undone.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (ok == true) {
                await DB.instance.db.delete('invoice_items', where: 'invoice_id=?', whereArgs: [r['id']]);
                await DB.instance.db.delete('charges', where: 'invoice_id=?', whereArgs: [r['id']]);
                await DB.instance.db.delete('invoices', where: 'id=?', whereArgs: [r['id']]);
                load();
              }
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Invoices'),
        actions: [
          IconButton(
            icon: Icon(selectMode ? Icons.close : Icons.checklist),
            tooltip: selectMode ? 'Cancel selection' : 'Select multiple',
            onPressed: () => setState(() {
              selectMode = !selectMode;
              selected.clear();
            }),
          ),
          if (!selectMode)
            IconButton(icon: const Icon(Icons.download), tooltip: 'Download all (this filter)', onPressed: downloadAllForMonth),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: MonthDropdown(
            value: selectedMonth,
            onChanged: (v) {
              selectedMonth = v;
              load();
            },
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('No invoices for this month'))
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (c, i) {
                    final r = rows[i];
                    final id = r['id'] as int;
                    return ListTile(
                      leading: selectMode
                          ? Checkbox(
                              value: selected.contains(id),
                              onChanged: (v) => setState(() {
                                if (v == true) {
                                  selected.add(id);
                                } else {
                                  selected.remove(id);
                                }
                              }),
                            )
                          : const Icon(Icons.receipt_long),
                      title: Text(r['invoice_no'].toString()),
                      subtitle: Text(
                          '${r['invoice_date'].toString().substring(0, 10)} • ${MonthUtil.label(r['billing_month']?.toString())}'),
                      trailing: Text('₹${money(r['grand_total'])}'),
                      onTap: () => selectMode
                          ? setState(() {
                              if (selected.contains(id)) {
                                selected.remove(id);
                              } else {
                                selected.add(id);
                              }
                            })
                          : showInvoiceActions(r),
                    );
                  },
                ),
        ),
        if (selectMode && selected.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.icon(
              onPressed: downloadSelected,
              icon: const Icon(Icons.download),
              label: Text('DOWNLOAD SELECTED (${selected.length})'),
            ),
          ),
      ]),
      floatingActionButton: selectMode
          ? null
          : FloatingActionButton(
              onPressed: () async {
                await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => InvoiceEditor(
                            defaultMonth: selectedMonth == 'ALL' ? MonthUtil.currentKey() : selectedMonth)));
                load();
              },
              child: const Icon(Icons.add),
            ),
    );
  }
}

// ============================================================
// DAILY RECORD (new module)
// ============================================================

class DailyRecordPage extends StatefulWidget {
  const DailyRecordPage({super.key});
  @override
  State<DailyRecordPage> createState() => _DailyRecordPageState();
}

class _DailyRecordPageState extends State<DailyRecordPage> {
  List<Map<String, dynamic>> rows = [];
  String selectedMonth = MonthUtil.currentKey();
  bool selectMode = false;
  Set<int> selected = {};

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (selectedMonth == 'ALL') {
      rows = await DB.instance.db.query('daily_records', orderBy: 'record_date DESC, id DESC');
    } else {
      rows = await DB.instance.db.query('daily_records',
          where: 'substr(record_date,1,7)=?', whereArgs: [selectedMonth], orderBy: 'record_date DESC, id DESC');
    }
    selected.clear();
    if (mounted) setState(() {});
  }

  Future<void> downloadMonth() async {
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No records to download')));
      return;
    }
    final bytes = await PdfService.buildDailyRecordPdf(rows,
        title: 'Daily Record - ${selectedMonth == 'ALL' ? 'All' : MonthUtil.label(selectedMonth)}');
    await PdfService.shareBytes(bytes, 'DailyRecord_${selectedMonth}.pdf');
  }

  Future<void> downloadSelected() async {
    final list = rows.where((r) => selected.contains(r['id'] as int)).toList();
    if (list.isEmpty) return;
    final bytes = await PdfService.buildDailyRecordPdf(list, title: 'Daily Record - Selected');
    await PdfService.shareBytes(
        bytes, 'DailyRecord_Selected_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf');
    if (mounted) setState(() {
      selectMode = false;
      selected.clear();
    });
  }

  Future<void> openEditor([Map<String, dynamic>? existing]) async {
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => DailyRecordEditor(
                existing: existing, defaultMonth: selectedMonth == 'ALL' ? MonthUtil.currentKey() : selectedMonth)));
    load();
  }

  void showActions(Map<String, dynamic> r) {
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Wrap(children: [
          ListTile(
            leading: const Icon(Icons.edit),
            title: const Text('Edit'),
            onTap: () {
              Navigator.pop(context);
              openEditor(r);
            },
          ),
          ListTile(
            leading: const Icon(Icons.share),
            title: const Text('Share PDF'),
            onTap: () async {
              Navigator.pop(context);
              final bytes = await PdfService.buildDailyRecordPdf([r], title: 'Daily Record');
              await PdfService.shareBytes(bytes, 'DailyRecord_${r['id']}.pdf');
            },
          ),
          ListTile(
            leading: const Icon(Icons.download),
            title: const Text('Download PDF'),
            onTap: () async {
              Navigator.pop(context);
              final bytes = await PdfService.buildDailyRecordPdf([r], title: 'Daily Record');
              final file = await PdfService.saveBytes(bytes, 'DailyRecord_${r['id']}.pdf');
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved: ${file.path}')));
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete, color: Colors.red),
            title: const Text('Delete'),
            onTap: () async {
              Navigator.pop(context);
              await DB.instance.db.delete('daily_records', where: 'id=?', whereArgs: [r['id']]);
              load();
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Daily Record'),
        actions: [
          IconButton(
            icon: Icon(selectMode ? Icons.close : Icons.checklist),
            tooltip: selectMode ? 'Cancel selection' : 'Select multiple',
            onPressed: () => setState(() {
              selectMode = !selectMode;
              selected.clear();
            }),
          ),
          if (!selectMode)
            IconButton(icon: const Icon(Icons.download), tooltip: 'Download this filter', onPressed: downloadMonth),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: MonthDropdown(
            value: selectedMonth,
            onChanged: (v) {
              selectedMonth = v;
              load();
            },
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('No records for this month'))
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (c, i) {
                    final r = rows[i];
                    final id = r['id'] as int;
                    return ListTile(
                      leading: selectMode
                          ? Checkbox(
                              value: selected.contains(id),
                              onChanged: (v) => setState(() {
                                if (v == true) {
                                  selected.add(id);
                                } else {
                                  selected.remove(id);
                                }
                              }),
                            )
                          : const Icon(Icons.local_shipping),
                      title: Text((r['item_name'] ?? '').toString()),
                      subtitle: Text(
                          '${r['record_date']} • Truck: ${r['truck_no'] ?? '-'} • Pcs: ${r['pcs']} • Qty: ${r['qty']} ${r['unit'] ?? ''}'),
                      onTap: () => selectMode
                          ? setState(() {
                              if (selected.contains(id)) {
                                selected.remove(id);
                              } else {
                                selected.add(id);
                              }
                            })
                          : showActions(r),
                    );
                  },
                ),
        ),
        if (selectMode && selected.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.icon(
              onPressed: downloadSelected,
              icon: const Icon(Icons.download),
              label: Text('DOWNLOAD SELECTED (${selected.length})'),
            ),
          ),
      ]),
      floatingActionButton: selectMode
          ? null
          : FloatingActionButton(onPressed: () => openEditor(), child: const Icon(Icons.add)),
    );
  }
}

class DailyRecordEditor extends StatefulWidget {
  final Map<String, dynamic>? existing;
  final String? defaultMonth;
  const DailyRecordEditor({super.key, this.existing, this.defaultMonth});
  @override
  State<DailyRecordEditor> createState() => _DailyRecordEditorState();
}

class _DailyRecordEditorState extends State<DailyRecordEditor> {
  final itemName = TextEditingController();
  final truckNo = TextEditingController();
  final pcs = TextEditingController(text: '0');
  final qty = TextEditingController(text: '0');
  final unit = TextEditingController(text: 'MTS');
  late DateTime date;

  @override
  void initState() {
    super.initState();
    if (widget.existing != null) {
      final r = widget.existing!;
      itemName.text = (r['item_name'] ?? '').toString();
      truckNo.text = (r['truck_no'] ?? '').toString();
      pcs.text = (r['pcs'] ?? 0).toString();
      qty.text = (r['qty'] ?? 0).toString();
      unit.text = (r['unit'] ?? 'MTS').toString();
      date = DateTime.tryParse(r['record_date'].toString()) ?? DateTime.now();
    } else {
      final now = DateTime.now();
      final m = widget.defaultMonth ?? MonthUtil.currentKey();
      final parts = m.split('-');
      final y = int.tryParse(parts[0]) ?? now.year;
      final mo = (parts.length > 1 ? int.tryParse(parts[1]) : null) ?? now.month;
      date = (y == now.year && mo == now.month) ? now : DateTime(y, mo, 1);
    }
  }

  Future<void> pickDate() async {
    final d = await showDatePicker(
        context: context, initialDate: date, firstDate: DateTime(2020), lastDate: DateTime(2035));
    if (d != null) setState(() => date = d);
  }

  Future<void> save() async {
    if (itemName.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter item name')));
      return;
    }
    final data = {
      'record_date': DateFormat('yyyy-MM-dd').format(date),
      'item_name': itemName.text.trim(),
      'truck_no': truckNo.text.trim(),
      'pcs': double.tryParse(pcs.text) ?? 0,
      'qty': double.tryParse(qty.text) ?? 0,
      'unit': unit.text.trim().isEmpty ? 'MTS' : unit.text.trim(),
    };
    if (widget.existing != null) {
      await DB.instance.db.update('daily_records', data, where: 'id=?', whereArgs: [widget.existing!['id']]);
    } else {
      await DB.instance.db.insert('daily_records', data);
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.existing != null ? 'Edit Record' : 'New Daily Record')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Card(
            child: ListTile(
              title: const Text('Date'),
              subtitle: Text(DateFormat('dd MMM yyyy').format(date)),
              trailing: const Icon(Icons.calendar_today),
              onTap: pickDate,
            ),
          ),
          const SizedBox(height: 8),
          TextField(controller: itemName, decoration: const InputDecoration(labelText: 'Item Name')),
          const SizedBox(height: 8),
          TextField(controller: truckNo, decoration: const InputDecoration(labelText: 'Truck No.')),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: TextField(
                    controller: pcs,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Pcs'))),
            const SizedBox(width: 8),
            Expanded(
                child: TextField(
                    controller: qty,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Qty'))),
          ]),
          const SizedBox(height: 8),
          TextField(controller: unit, decoration: const InputDecoration(labelText: 'Unit')),
          const SizedBox(height: 20),
          FilledButton(onPressed: save, child: const Text('SAVE')),
        ]),
      );
}

// ============================================================
// MASTERS
// ============================================================

class MastersPage extends StatelessWidget {
  const MastersPage({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Masters')),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.business),
          title: const Text('Companies'),
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const SimpleMasterPage(
                      table: 'companies',
                      title: 'Companies',
                      fields: ['name', 'address', 'gstin', 'state', 'state_code', 'pincode', 'phone', 'email']))),
        ),
        ListTile(
          leading: const Icon(Icons.person),
          title: const Text('Parties'),
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const SimpleMasterPage(table: 'parties', title: 'Parties', fields: [
                        'name',
                        'address',
                        'gstin',
                        'state',
                        'state_code',
                        'pincode',
                        'place_supply',
                        'phone',
                        'email'
                      ]))),
        ),
        ListTile(
          leading: const Icon(Icons.inventory_2),
          title: const Text('Items'),
          onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const SimpleMasterPage(
                      table: 'items', title: 'Items', fields: ['name', 'hsn', 'unit', 'default_rate', 'gst']))),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.tag),
          title: const Text('Invoice Number Setup'),
          subtitle: const Text('Prefix and starting number'),
          onTap: () =>
              Navigator.push(context, MaterialPageRoute(builder: (_) => const InvoiceNumberSettingsPage())),
        ),
        ListTile(
          leading: const Icon(Icons.tune),
          title: const Text('Invoice Field Settings'),
          subtitle: const Text('Turn HSN, GST, additional charges on/off'),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FieldSettingsPage())),
        ),
      ]),
    );
  }
}

class SimpleMasterPage extends StatefulWidget {
  final String table, title;
  final List<String> fields;
  const SimpleMasterPage({super.key, required this.table, required this.title, required this.fields});
  @override
  State<SimpleMasterPage> createState() => _SimpleMasterPageState();
}

class _SimpleMasterPageState extends State<SimpleMasterPage> {
  List<Map<String, dynamic>> rows = [];
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    rows = await DB.instance.db.query(widget.table, orderBy: 'id DESC');
    if (mounted) setState(() {});
  }

  Future<void> upsert([Map<String, dynamic>? existing]) async {
    final ctrls = {
      for (final f in widget.fields) f: TextEditingController(text: existing == null ? '' : (existing[f] ?? '').toString())
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(existing == null ? 'Add ${widget.title.substring(0, widget.title.length - 1)}' : 'Edit'),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(children: [
              for (final f in widget.fields)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(controller: ctrls[f], decoration: InputDecoration(labelText: f)),
                ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) {
      final data = {for (final f in widget.fields) f: parseValue(f, ctrls[f]!.text)};
      if (existing != null) {
        await DB.instance.db.update(widget.table, data, where: 'id=?', whereArgs: [existing['id']]);
      } else {
        await DB.instance.db.insert(widget.table, data);
      }
      load();
    }
  }

  Future<void> delete(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete?'),
        content: Text('Delete ${(r['name'] ?? '').toString()}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) {
      await DB.instance.db.delete(widget.table, where: 'id=?', whereArgs: [r['id']]);
      load();
    }
  }

  dynamic parseValue(String f, String v) {
    if (['default_rate', 'gst'].contains(f)) return double.tryParse(v) ?? 0;
    return v.trim();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: rows.isEmpty
            ? const Center(child: Text('No entries yet'))
            : ListView(
                children: [
                  for (final r in rows)
                    ListTile(
                      title: Text((r['name'] ?? '').toString()),
                      subtitle: Text(r.entries
                          .where((e) => e.key != 'id' && e.key != 'name')
                          .map((e) => '${e.key}: ${e.value}')
                          .join(' | ')),
                      onTap: () => upsert(r),
                      trailing: IconButton(icon: const Icon(Icons.delete, color: Colors.red), onPressed: () => delete(r)),
                    ),
                ],
              ),
        floatingActionButton: FloatingActionButton(onPressed: () => upsert(), child: const Icon(Icons.add)),
      );
}

class InvoiceNumberSettingsPage extends StatefulWidget {
  const InvoiceNumberSettingsPage({super.key});
  @override
  State<InvoiceNumberSettingsPage> createState() => _InvoiceNumberSettingsPageState();
}

class _InvoiceNumberSettingsPageState extends State<InvoiceNumberSettingsPage> {
  final prefix = TextEditingController(), start = TextEditingController();
  String currentNext = '1';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    prefix.text = await DB.instance.setting('prefix', 'INV/');
    start.text = await DB.instance.setting('starting_number', '1');
    currentNext = await DB.instance.setting('next_number', '1');
    if (mounted) setState(() {});
  }

  Future<void> save() async {
    await DB.instance.setSetting('prefix', prefix.text.trim());
    await DB.instance.setSetting('starting_number', start.text.trim());
    await DB.instance.setSetting('next_number', start.text.trim());
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invoice number settings saved')));
      load();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Invoice Number Setup')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(
              controller: prefix,
              decoration: const InputDecoration(labelText: 'Invoice Prefix', helperText: 'e.g. INV/ or ABC/2026/')),
          const SizedBox(height: 12),
          TextField(
              controller: start,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Starting Invoice Number')),
          const SizedBox(height: 8),
          Text('Next invoice will be numbered: $currentNext', style: const TextStyle(color: Colors.grey)),
          const SizedBox(height: 16),
          FilledButton(onPressed: save, child: const Text('SAVE')),
          const SizedBox(height: 8),
          const Text('Note: Saving resets the next invoice number to the starting number entered above.',
              style: TextStyle(fontSize: 12, color: Colors.grey)),
        ]),
      );
}

class FieldSettingsPage extends StatefulWidget {
  const FieldSettingsPage({super.key});
  @override
  State<FieldSettingsPage> createState() => _FieldSettingsPageState();
}

class _FieldSettingsPageState extends State<FieldSettingsPage> {
  bool hsn = true, gst = true, charges = true, chargesGst = true;
  bool loading = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final s = await DB.instance.allSettings();
    hsn = s['field_hsn'] != '0';
    gst = s['field_gst'] != '0';
    charges = s['field_additional_charges'] != '0';
    chargesGst = s['field_additional_charges_gst'] != '0';
    loading = false;
    if (mounted) setState(() {});
  }

  Future<void> set(String key, bool value) async {
    await DB.instance.setSetting(key, value ? '1' : '0');
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      appBar: AppBar(title: const Text('Invoice Field Settings')),
      body: ListView(children: [
        SwitchListTile(
          title: const Text('HSN Code'),
          subtitle: const Text('Show HSN field on invoice items and PDF'),
          value: hsn,
          onChanged: (v) {
            setState(() => hsn = v);
            set('field_hsn', v);
          },
        ),
        SwitchListTile(
          title: const Text('GST'),
          subtitle: const Text('Show GST field on items and calculate item tax'),
          value: gst,
          onChanged: (v) {
            setState(() => gst = v);
            set('field_gst', v);
          },
        ),
        const Divider(),
        SwitchListTile(
          title: const Text('Additional Charges'),
          subtitle: const Text('Show the additional charges section on the invoice'),
          value: charges,
          onChanged: (v) {
            setState(() => charges = v);
            set('field_additional_charges', v);
          },
        ),
        SwitchListTile(
          title: const Text('GST on Additional Charges'),
          subtitle: const Text('Allow charging GST on additional charges'),
          value: chargesGst,
          onChanged: charges
              ? (v) {
                  setState(() => chargesGst = v);
                  set('field_additional_charges_gst', v);
                }
              : null,
        ),
      ]),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final decl = TextEditingController();
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    decl.text = await DB.instance.setting('declaration');
    if (mounted) setState(() {});
  }

  Future<void> save() async {
    await DB.instance.setSetting('declaration', decl.text);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Settings saved')));
  }

  Future<void> backup() async {
    final data = await DB.instance.exportAll();
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'invoice_backup_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.json'));
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
    await Share.shareXFiles([XFile(file.path)], text: 'Invoice Manager complete backup');
  }

  Future<void> restore() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json'], withData: true);
    if (result == null) return;
    final bytes = result.files.single.bytes ?? await File(result.files.single.path!).readAsBytes();
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map || data['backup_version'] == null) throw Exception('Invalid backup');
    final mode = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Restore Backup'),
        content: const Text('Replace all current data or merge backup data?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'cancel'), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, 'merge'), child: const Text('Merge')),
          FilledButton(onPressed: () => Navigator.pop(context, 'replace'), child: const Text('Replace All')),
        ],
      ),
    );
    if (mode == 'replace') await DB.instance.replaceAll(Map<String, dynamic>.from(data));
    if (mode == 'merge') await DB.instance.mergeAll(Map<String, dynamic>.from(data));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Restore completed')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(
              controller: decl,
              maxLines: 5,
              decoration: const InputDecoration(labelText: 'Default Declaration', border: OutlineInputBorder())),
          const SizedBox(height: 16),
          FilledButton(onPressed: save, child: const Text('SAVE SETTINGS')),
          const Divider(height: 32),
          ListTile(
            leading: const Icon(Icons.tag),
            title: const Text('Invoice Number Setup'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const InvoiceNumberSettingsPage())),
          ),
          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('Invoice Field Settings'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FieldSettingsPage())),
          ),
          const Divider(height: 32),
          FilledButton.icon(onPressed: backup, icon: const Icon(Icons.upload_file), label: const Text('EXPORT COMPLETE JSON BACKUP')),
          OutlinedButton.icon(onPressed: restore, icon: const Icon(Icons.download), label: const Text('RESTORE JSON BACKUP')),
        ]),
      );
}

// ============================================================
// INVOICE EDITOR (create + real edit, month field, no truck no,
// optional HSN/GST, GST on additional charges)
// ============================================================

class InvoiceEditor extends StatefulWidget {
  final int? editingInvoiceId;
  final String? defaultMonth;
  const InvoiceEditor({super.key, this.editingInvoiceId, this.defaultMonth});
  @override
  State<InvoiceEditor> createState() => _InvoiceEditorState();
}

class _InvoiceEditorState extends State<InvoiceEditor> {
  final narration = TextEditingController(), declaration = TextEditingController(), place = TextEditingController();
  List<Map<String, dynamic>> companies = [], parties = [], items = [];
  int? companyId, partyId;
  List<ItemLine> lines = [ItemLine()];
  List<ChargeLine> charges = [];
  String invoiceNo = '';
  String billingMonth = MonthUtil.currentKey();
  Map<String, String> fieldSettings = {};
  bool loading = true;

  bool get showHsn => fieldSettings['field_hsn'] != '0';
  bool get showGst => fieldSettings['field_gst'] != '0';
  bool get showCharges => fieldSettings['field_additional_charges'] != '0';
  bool get chargesGstEnabled => fieldSettings['field_additional_charges_gst'] != '0';
  bool get isEditing => widget.editingInvoiceId != null;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    companies = await DB.instance.db.query('companies');
    parties = await DB.instance.db.query('parties');
    items = await DB.instance.db.query('items');
    fieldSettings = await DB.instance.allSettings();
    billingMonth = widget.defaultMonth ?? MonthUtil.currentKey();

    if (isEditing) {
      final inv = (await DB.instance.db.query('invoices', where: 'id=?', whereArgs: [widget.editingInvoiceId])).first;
      companyId = inv['company_id'] as int?;
      partyId = inv['party_id'] as int?;
      place.text = (inv['place_supply'] ?? '').toString();
      narration.text = (inv['narration'] ?? '').toString();
      declaration.text = (inv['declaration'] ?? '').toString();
      invoiceNo = inv['invoice_no'].toString();
      billingMonth = (inv['billing_month'] ?? MonthUtil.currentKey()).toString();
      if (billingMonth.isEmpty) billingMonth = MonthUtil.currentKey();
      final its = await DB.instance.db.query('invoice_items', where: 'invoice_id=?', whereArgs: [widget.editingInvoiceId]);
      lines = its.map((x) => ItemLine.fromRow(x)).toList();
      if (lines.isEmpty) lines = [ItemLine()];
      final ch = await DB.instance.db.query('charges', where: 'invoice_id=?', whereArgs: [widget.editingInvoiceId]);
      charges = ch.map((x) => ChargeLine.fromRow(x)).toList();
    } else {
      declaration.text = await DB.instance.setting('declaration');
      invoiceNo = await nextInvoicePreview();
    }
    loading = false;
    if (mounted) setState(() {});
  }

  Future<String> nextInvoicePreview() async {
    final pre = await DB.instance.setting('prefix', 'INV/');
    final n = int.tryParse(await DB.instance.setting('next_number', '1')) ?? 1;
    return '$pre${n.toString().padLeft(4, '0')}';
  }

  double get subtotal => lines.fold(0.0, (s, x) => s + x.amount);
  double get tax => showGst ? lines.fold(0.0, (s, x) => s + x.taxAmount) : 0.0;
  double get chargesNet => showCharges ? charges.fold(0.0, (s, x) => s + x.amount) : 0.0;
  double get chargesGstTotal =>
      (showCharges && chargesGstEnabled) ? charges.fold(0.0, (s, x) => s + x.gstAmount) : 0.0;
  double get grandTotal => subtotal + tax + chargesNet + chargesGstTotal;

  Future<void> save() async {
    if (companyId == null || partyId == null || lines.every((x) => x.name.text.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select company, party and at least one item')));
      return;
    }
    int id;
    if (isEditing) {
      id = widget.editingInvoiceId!;
      await DB.instance.db.update(
        'invoices',
        {
          'billing_month': billingMonth,
          'company_id': companyId,
          'party_id': partyId,
          'place_supply': place.text,
          'narration': narration.text,
          'declaration': declaration.text,
          'subtotal': subtotal,
          'tax': tax,
          'charges': chargesNet,
          'charges_gst': chargesGstTotal,
          'grand_total': grandTotal,
        },
        where: 'id=?',
        whereArgs: [id],
      );
      await DB.instance.db.delete('invoice_items', where: 'invoice_id=?', whereArgs: [id]);
      await DB.instance.db.delete('charges', where: 'invoice_id=?', whereArgs: [id]);
    } else {
      final no = await nextInvoicePreview();
      id = await DB.instance.db.insert('invoices', {
        'invoice_no': no,
        'invoice_date': DateTime.now().toIso8601String(),
        'billing_month': billingMonth,
        'company_id': companyId,
        'party_id': partyId,
        'place_supply': place.text,
        'narration': narration.text,
        'declaration': declaration.text,
        'subtotal': subtotal,
        'tax': tax,
        'charges': chargesNet,
        'charges_gst': chargesGstTotal,
        'grand_total': grandTotal,
      });
      final n = (int.tryParse(await DB.instance.setting('next_number', '1')) ?? 1) + 1;
      await DB.instance.setSetting('next_number', '$n');
    }
    for (final x in lines.where((x) => x.name.text.trim().isNotEmpty)) {
      await DB.instance.db.insert('invoice_items', {
        'invoice_id': id,
        'item_name': x.name.text,
        'hsn': x.hsn.text,
        'description': x.description.text,
        'qty': double.tryParse(x.qty.text) ?? 0,
        'unit': x.unit.text,
        'rate': double.tryParse(x.rate.text) ?? 0,
        'gst': showGst ? (double.tryParse(x.gst.text) ?? 0) : 0,
        'amount': x.amount,
        'tax_amount': x.taxAmount,
      });
    }
    if (showCharges) {
      for (final c in charges.where((c) => c.name.text.trim().isNotEmpty)) {
        await DB.instance.db.insert('charges', {
          'invoice_id': id,
          'name': c.name.text,
          'amount': c.amount,
          'gst_applicable': (chargesGstEnabled && c.gstApplicable) ? 1 : 0,
          'gst_percent': c.gstPercent,
          'gst_amount': c.gstAmount,
        });
      }
    }
    final r = (await DB.instance.db.query('invoices', where: 'id=?', whereArgs: [id])).first;
    if (mounted) {
      final bytes = await PdfService.buildInvoicePdfBytes(r);
      await PdfService.shareBytes(bytes, '${r['invoice_no']}.pdf');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      appBar: AppBar(title: Text(isEditing ? 'Edit Invoice $invoiceNo' : 'Invoice $invoiceNo')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        DropdownButtonFormField<int>(
            value: companyId,
            decoration: const InputDecoration(labelText: 'Company'),
            items: companies.map((x) => DropdownMenuItem(value: x['id'] as int, child: Text(x['name'].toString()))).toList(),
            onChanged: (v) => setState(() => companyId = v)),
        DropdownButtonFormField<int>(
            value: partyId,
            decoration: const InputDecoration(labelText: 'Party'),
            items: parties.map((x) => DropdownMenuItem(value: x['id'] as int, child: Text(x['name'].toString()))).toList(),
            onChanged: (v) => setState(() => partyId = v)),
        TextField(controller: place, decoration: const InputDecoration(labelText: 'Place of Supply')),
        const SizedBox(height: 12),
        MonthDropdown(
            value: billingMonth,
            allowAll: false,
            onChanged: (v) => setState(() => billingMonth = v)),
        const SizedBox(height: 12),
        for (int i = 0; i < lines.length; i++) itemCard(i),
        OutlinedButton.icon(
            onPressed: () => setState(() => lines.add(ItemLine())), icon: const Icon(Icons.add), label: const Text('ADD ITEM')),
        const SizedBox(height: 12),
        if (showCharges) ...[
          const Text('Additional Charges', style: TextStyle(fontWeight: FontWeight.bold)),
          for (int i = 0; i < charges.length; i++) chargeCard(i),
          OutlinedButton.icon(
              onPressed: () => setState(() => charges.add(ChargeLine())), icon: const Icon(Icons.add), label: const Text('ADD CHARGE')),
        ],
        TextField(controller: narration, maxLines: 3, decoration: const InputDecoration(labelText: 'Narration')),
        TextField(controller: declaration, maxLines: 5, decoration: const InputDecoration(labelText: 'Declaration')),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text('Subtotal: ₹${money(subtotal)}'),
              if (showGst) Text('Tax: ₹${money(tax)}'),
              if (showCharges) Text('Charges: ₹${money(chargesNet)}'),
              if (showCharges && chargesGstEnabled && chargesGstTotal > 0) Text('Charges GST: ₹${money(chargesGstTotal)}'),
              Text('Grand Total: ₹${money(grandTotal)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ]),
          ),
        ),
        FilledButton.icon(
            onPressed: save,
            icon: const Icon(Icons.picture_as_pdf),
            label: Text(isEditing ? 'UPDATE & GENERATE PDF' : 'SAVE & GENERATE PDF')),
      ]),
    );
  }

  Widget itemCard(int i) {
    final x = lines[i];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(children: [
          Row(children: [
            Text('Item ${i + 1}', style: const TextStyle(fontWeight: FontWeight.bold)),
            const Spacer(),
            IconButton(
                onPressed: lines.length == 1 ? null : () => setState(() => lines.removeAt(i)), icon: const Icon(Icons.delete)),
          ]),
          TextField(controller: x.name, decoration: const InputDecoration(labelText: 'Item Name')),
          if (showHsn) TextField(controller: x.hsn, decoration: const InputDecoration(labelText: 'HSN Code')),
          TextField(controller: x.description, decoration: const InputDecoration(labelText: 'Extra Description')),
          Row(children: [
            Expanded(
                child: TextField(
                    controller: x.qty,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Qty'),
                    onChanged: (_) => setState(() {}))),
            const SizedBox(width: 8),
            Expanded(child: TextField(controller: x.unit, decoration: const InputDecoration(labelText: 'Unit (MT/PCS)'))),
          ]),
          Row(children: [
            Expanded(
                child: TextField(
                    controller: x.rate,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Rate'),
                    onChanged: (_) => setState(() {}))),
            if (showGst) const SizedBox(width: 8),
            if (showGst)
              Expanded(
                  child: TextField(
                      controller: x.gst,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'GST %'),
                      onChanged: (_) => setState(() {}))),
          ]),
          Align(
              alignment: Alignment.centerRight,
              child: Text('Amount ₹${money(x.amount)}${showGst ? ' + Tax ₹${money(x.taxAmount)}' : ''}')),
        ]),
      ),
    );
  }

  Widget chargeCard(int i) {
    final c = charges[i];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(children: [
          Row(children: [
            Expanded(child: TextField(controller: c.name, decoration: const InputDecoration(labelText: 'Charge Name'))),
            const SizedBox(width: 8),
            SizedBox(
                width: 120,
                child: TextField(
                    controller: c.amountText,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Amount'),
                    onChanged: (_) => setState(() {}))),
            IconButton(onPressed: () => setState(() => charges.removeAt(i)), icon: const Icon(Icons.delete)),
          ]),
          if (chargesGstEnabled)
            Row(children: [
              Expanded(
                child: SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('GST applicable'),
                  value: c.gstApplicable,
                  onChanged: (v) => setState(() => c.gstApplicable = v),
                ),
              ),
              if (c.gstApplicable)
                SizedBox(
                    width: 100,
                    child: TextField(
                        controller: c.gstPercentText,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'GST %'),
                        onChanged: (_) => setState(() {}))),
            ]),
          if (chargesGstEnabled && c.gstApplicable)
            Align(
                alignment: Alignment.centerRight,
                child: Text('GST: ₹${money(c.gstAmount)}  •  Line Total: ₹${money(c.amount + c.gstAmount)}')),
        ]),
      ),
    );
  }
}

class ItemLine {
  final name = TextEditingController(), hsn = TextEditingController(), description = TextEditingController();
  final qty = TextEditingController(text: '0'), unit = TextEditingController(text: 'MT');
  final rate = TextEditingController(text: '0'), gst = TextEditingController(text: '18');
  double get amount => (double.tryParse(qty.text) ?? 0) * (double.tryParse(rate.text) ?? 0);
  double get taxAmount => amount * (double.tryParse(gst.text) ?? 0) / 100;

  ItemLine();

  factory ItemLine.fromRow(Map<String, dynamic> r) {
    final l = ItemLine();
    l.name.text = (r['item_name'] ?? '').toString();
    l.hsn.text = (r['hsn'] ?? '').toString();
    l.description.text = (r['description'] ?? '').toString();
    l.qty.text = (r['qty'] ?? 0).toString();
    l.unit.text = (r['unit'] ?? 'MT').toString();
    l.rate.text = (r['rate'] ?? 0).toString();
    l.gst.text = (r['gst'] ?? 0).toString();
    return l;
  }
}

class ChargeLine {
  final name = TextEditingController();
  final amountText = TextEditingController(text: '0');
  final gstPercentText = TextEditingController(text: '18');
  bool gstApplicable = false;
  double get amount => double.tryParse(amountText.text) ?? 0;
  double get gstPercent => double.tryParse(gstPercentText.text) ?? 0;
  double get gstAmount => gstApplicable ? amount * gstPercent / 100 : 0;

  ChargeLine();

  factory ChargeLine.fromRow(Map<String, dynamic> r) {
    final c = ChargeLine();
    c.name.text = (r['name'] ?? '').toString();
    c.amountText.text = (r['amount'] ?? 0).toString();
    c.gstApplicable = (r['gst_applicable'] ?? 0) == 1;
    c.gstPercentText.text = (r['gst_percent'] ?? 18).toString();
    return c;
  }
}

// ============================================================
// PDF SERVICE
// ============================================================

class PdfService {
  static Future<Map<String, String>> _fieldSettings() => DB.instance.allSettings();

  static Future<Uint8List> buildInvoicePdfBytes(Map<String, dynamic> inv) async {
    final doc = pw.Document();
    final fs = await _fieldSettings();
    await _addInvoicePage(doc, inv, fs);
    return doc.save();
  }

  static Future<Uint8List> buildMergedInvoicePdf(List<Map<String, dynamic>> invs) async {
    final doc = pw.Document();
    final fs = await _fieldSettings();
    for (final inv in invs) {
      await _addInvoicePage(doc, inv, fs);
    }
    return doc.save();
  }

  static Future<void> shareBytes(Uint8List bytes, String filename) async {
    await Printing.sharePdf(bytes: bytes, filename: filename);
  }

  static Future<File> saveBytes(Uint8List bytes, String filename) async {
    Directory? base;
    try {
      base = await getExternalStorageDirectory();
    } catch (_) {
      base = null;
    }
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'InvoiceManager'));
    if (!await dir.exists()) await dir.create(recursive: true);
    final safeName = filename.replaceAll('/', '-');
    final file = File(p.join(dir.path, safeName));
    await file.writeAsBytes(bytes);
    return file;
  }

  static Future<void> _addInvoicePage(pw.Document doc, Map<String, dynamic> inv, Map<String, String> fs) async {
    final showHsn = fs['field_hsn'] != '0';
    final showGst = fs['field_gst'] != '0';
    final showCharges = fs['field_additional_charges'] != '0';
    final chargesGstEnabled = fs['field_additional_charges_gst'] != '0';

    final company = (await DB.instance.db.query('companies', where: 'id=?', whereArgs: [inv['company_id']])).first;
    final party = (await DB.instance.db.query('parties', where: 'id=?', whereArgs: [inv['party_id']])).first;
    final its = await DB.instance.db.query('invoice_items', where: 'invoice_id=?', whereArgs: [inv['id']]);
    final ch = await DB.instance.db.query('charges', where: 'invoice_id=?', whereArgs: [inv['id']]);

    final headers = <String>['Item', if (showHsn) 'HSN', 'Description', 'Qty', 'Unit', 'Rate', if (showGst) 'GST', 'Amount'];
    final data = its.map((x) {
      return <dynamic>[
        x['item_name'] ?? '',
        if (showHsn) (x['hsn'] ?? ''),
        x['description'] ?? '',
        x['qty'] ?? 0,
        x['unit'] ?? '',
        money(x['rate']),
        if (showGst) '${x['gst']}%',
        money(x['amount']),
      ];
    }).toList();

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (ctx) => [
        pw.Text('TAX INVOICE', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 10),
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Expanded(
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text(company['name']?.toString() ?? '', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
            pw.Text(company['address']?.toString() ?? ''),
            pw.Text('GSTIN: ${company['gstin'] ?? ''}'),
            pw.Text('State: ${company['state'] ?? ''}  PIN: ${company['pincode'] ?? ''}'),
          ])),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('Invoice No.: ${inv['invoice_no']}'),
            pw.Text('Date: ${inv['invoice_date'].toString().substring(0, 10)}'),
            pw.Text('Month: ${MonthUtil.label(inv['billing_month']?.toString())}'),
          ])
        ]),
        pw.Divider(),
        pw.Text('Bill To', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.Text(party['name']?.toString() ?? ''),
        pw.Text(party['address']?.toString() ?? ''),
        pw.Text('GSTIN: ${party['gstin'] ?? ''}'),
        pw.Text('Place of Supply: ${inv['place_supply'] ?? party['place_supply'] ?? ''}'),
        pw.SizedBox(height: 12),
        pw.TableHelper.fromTextArray(
          headers: headers,
          data: data,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          cellStyle: const pw.TextStyle(fontSize: 7),
        ),
        pw.SizedBox(height: 12),
        if (showCharges && ch.isNotEmpty) ...[
          pw.Text('Additional Charges', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          ...ch.map((x) {
            final gApplicable = chargesGstEnabled && ((x['gst_applicable'] ?? 0) == 1);
            final line = gApplicable
                ? '${x['name']}: ₹${money(x['amount'])} + GST(${x['gst_percent']}%) ₹${money(x['gst_amount'])}'
                : '${x['name']}: ₹${money(x['amount'])}';
            return pw.Row(mainAxisAlignment: pw.MainAxisAlignment.end, children: [pw.Text(line)]);
          }),
        ],
        pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text('Subtotal: ₹${money(inv['subtotal'])}'),
              if (showGst) pw.Text('Tax: ₹${money(inv['tax'])}'),
              if (showCharges) pw.Text('Charges: ₹${money(inv['charges'])}'),
              if (showCharges && chargesGstEnabled && (double.tryParse(inv['charges_gst']?.toString() ?? '0') ?? 0) > 0)
                pw.Text('Charges GST: ₹${money(inv['charges_gst'])}'),
              pw.Text('Grand Total: ₹${money(inv['grand_total'])}', style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
            ])),
        pw.SizedBox(height: 20),
        pw.Text('Narration', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.Text(inv['narration']?.toString() ?? ''),
        pw.SizedBox(height: 12),
        pw.Text('Declaration', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.Text(inv['declaration']?.toString() ?? ''),
        pw.SizedBox(height: 35),
        pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Authorized Signatory')),
      ],
    ));
  }

  static Future<Uint8List> buildDailyRecordPdf(List<Map<String, dynamic>> rows, {required String title}) async {
    final doc = pw.Document();
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (ctx) => [
        pw.Text(title, style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 12),
        pw.TableHelper.fromTextArray(
          headers: ['Date', 'Item Name', 'Truck No.', 'Pcs', 'Qty', 'Unit'],
          data: rows
              .map((r) => [
                    r['record_date'] ?? '',
                    r['item_name'] ?? '',
                    r['truck_no'] ?? '',
                    r['pcs'] ?? 0,
                    r['qty'] ?? 0,
                    r['unit'] ?? '',
                  ])
              .toList(),
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          cellStyle: const pw.TextStyle(fontSize: 9),
        ),
      ],
    ));
    return doc.save();
  }
}

String money(dynamic v) => NumberFormat('#,##0.00').format(double.tryParse(v?.toString() ?? '0') ?? 0);
