import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
// Note: You must ensure 'firebase_options.dart' is generated
import 'firebase_options.dart';
import 'dart:io';

// --- CORE DART IMPORTS ---
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:convert';
import 'dart:ui'; // Explicitly importing dart:ui to guarantee VoidCallback

// --- FIREBASE/FLUTTER IMPORTS ---
import 'package:firebase_auth/firebase_auth.dart';
import 'package:csv/csv.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

// --- PLATFORM IMPORTS (Conditional for CSV Download) ---
// Use prefixed imports with stubs to prevent conflicts:

// io: Used for mobile/desktop File, Directory, and Platform types
import 'dart:io' if (dart.library.html) 'io_stub.dart' as io;

// html: Used for web AnchorElement, Blob, and Url types
import 'dart:html' if (dart.library.io) 'html_stub.dart' as html;

// --- NEW IMPORTS FOR MOBILE DOWNLOADS (Requires pubspec.yaml update)
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';


// --------------------------------------------------------------------
// 0. ENUMS & CONSTANTS
// --------------------------------------------------------------------

enum _ChartFilterType { all, income, expense }
enum _ChartGroupPeriod { day, month, year }

const String _kCollectionUsers = 'users';
const String _kCollectionTransactions = 'transactions';
const String _kDocBudgetLimit = 'budget_limit';

// --------------------------------------------------------------------
// 1. DATA MODEL
// --------------------------------------------------------------------

class Transaction {
  final String id;
  final String description;
  final double amount;
  final String type; // 'income' or 'expense'
  final DateTime date;
  Transaction({
    required this.id,
    required this.description,
    required this.amount,
    required this.type,
    required this.date,
  });

  factory Transaction.fromFirestore(DocumentSnapshot doc) {
    Map<String, dynamic> data = doc.data() as Map<String, dynamic>;
    return Transaction(
      id: doc.id,
      description: data['description'] ?? 'No Description',
      amount: (data['amount'] is int) ? (data['amount'] as int).toDouble() : (data['amount'] as num).toDouble(),
      type: data['type'] ?? 'expense',
      date: (data['date'] as Timestamp).toDate(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'description': description,
      'amount': amount,
      'type': type,
      'date': Timestamp.fromDate(date),
    };
  }
}

// --------------------------------------------------------------------
// 2. FIREBASE SERVICE
// --------------------------------------------------------------------

class ExpenseService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // Getter for the user-scoped collection
  CollectionReference _getTransactionsCollection(String uid) {
    return _firestore.collection(_kCollectionUsers).doc(uid).collection(_kCollectionTransactions);
  }

  // Reference to the user's budget/limit document
  DocumentReference _getLimitDoc(String uid) {
    return _firestore.collection(_kCollectionUsers).doc(uid).collection('settings').doc(_kDocBudgetLimit);
  }

  // --- LIMIT METHODS ---
  Future<void> saveMonthlyLimit(String uid, double limit) async {
    await _getLimitDoc(uid).set({'monthlyExpenseLimit': limit}, SetOptions(merge: true));
  }

  Stream<double> getMonthlyLimitStream(String uid) {
    return _getLimitDoc(uid).snapshots().map((snapshot) {
      if (snapshot.exists && snapshot.data() != null) {
        final Map<String, dynamic> data = snapshot.data() as Map<String, dynamic>;
        return (data['monthlyExpenseLimit'] as num?)?.toDouble() ?? 0.0;
      }
      return 0.0;
    });
  }

  // --- STREAM: Live updates for UI (History / Calendar) ---
  Stream<List<Transaction>> getTransactionsStream({
    required String uid,
    int? limit,
    DateTime? dateFilter,
    String? typeFilter,
  }) {
    Query query = _getTransactionsCollection(uid);

    // Optional filter by type
    if (typeFilter != null && (typeFilter == 'income' || typeFilter == 'expense')) {
      query = query.where('type', isEqualTo: typeFilter);
    }

    // Optional filter by date (single day)
    if (dateFilter != null) {
      final DateTime startOfDay = DateTime(dateFilter.year, dateFilter.month, dateFilter.day);
      final DateTime endOfDay = startOfDay.add(const Duration(days: 1));

      query = query
          .where('date', isGreaterThanOrEqualTo: startOfDay)
          .where('date', isLessThan: endOfDay);
    }

    // Always sort by date (newest first)
    query = query.orderBy('date', descending: true);
    // Apply limit if needed
    if (limit != null) query = query.limit(limit);

    // Return real-time updates
    return query.snapshots().map((snapshot) {
      return snapshot.docs.map((doc) => Transaction.fromFirestore(doc)).toList();
    });
  }

  // --- ONE-TIME FETCH: For charting/export (no live updates) ---
  Future<List<Transaction>> getAllTransactionsForExport(String uid) async {
    try {
      QuerySnapshot snapshot = await _getTransactionsCollection(uid)
          .orderBy('date', descending: false)
          .get();
      return snapshot.docs
          .map((doc) => Transaction.fromFirestore(doc)).toList();
    } catch (e) {
      // Use Dart's global print function
      print('Error fetching transactions for export: $e');
      rethrow;
    }
  }

  // --- ADD: Create a new transaction ---
  Future<void> addTransaction(String uid, Transaction transaction) async {
    await _getTransactionsCollection(uid).add(transaction.toMap());
  }

  // --- DELETE: Remove a transaction by ID ---
  Future<void> deleteTransaction(String uid, String id) async {
    await _getTransactionsCollection(uid).doc(id).delete();
  }
}

// --------------------------------------------------------------------
// 3. MAIN APPLICATION & AUTH GATE
// --------------------------------------------------------------------

final ExpenseService _expenseService = ExpenseService();
final FirebaseAuth _auth = FirebaseAuth.instance;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Flutter Expense Tracker',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
        fontFamily: 'Inter',
      ),
      // StreamBuilder to listen to auth state
      home: StreamBuilder<User?>(
        stream: _auth.authStateChanges(),
        builder: (BuildContext context, AsyncSnapshot<User?> snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasData) {
            // User is logged in, pass the UID to the ExpenseHomePage
            return ExpenseHomePage(uid: snapshot.data!.uid);
          }
          // User is NOT logged in, show the Auth gate
          return const AuthGate();
        },
      ),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  bool _isLogin = true;

  void _toggleAuthMode() {
    setState(() {
      _isLogin = !_isLogin;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Colors.indigo.shade800, Colors.blue.shade400],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(30),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                const Icon(
                  Icons.account_balance_wallet_outlined,
                  color: Colors.white,
                  size: 100,
                ),
                const SizedBox(height: 20),
                Text(
                  _isLogin ? 'Welcome Back!' : 'Create Account',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 30),
                // Dynamically show Login or Registration form
                _isLogin ? const _LoginForm() : const _RegisterForm(),
                const SizedBox(height: 20),
                TextButton(
                  onPressed: _toggleAuthMode,
                  child: Text(
                    _isLogin
                        ? "Don't have an account? Register"
                        : "Already have an account? Login",
                    style: TextStyle(color: Colors.white70, decoration: TextDecoration.underline),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Login Form Widget
class _LoginForm extends StatefulWidget {
  const _LoginForm();

  @override
  State<_LoginForm> createState() => __LoginFormState();
}

class __LoginFormState extends State<_LoginForm> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  String _email = '';
  String _password = '';
  bool _isLoading = false;

  Future<void> _submit() async {
    if (_formKey.currentState!.validate()) {
      _formKey.currentState!.save();
      setState(() => _isLoading = true);
      try {
        await _auth.signInWithEmailAndPassword(email: _email, password: _password);
        // Auth state listener handles navigation
      } on FirebaseAuthException catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.message ?? 'Login failed.')),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        children: <Widget>[
          TextFormField(
            keyboardType: TextInputType.emailAddress,
            decoration: _inputDecoration('Email', Icons.email_outlined),
            style: const TextStyle(color: Colors.white),
            validator: (String? value) {
              if (value == null || !value.contains('@')) {
                return 'Please enter a valid email.';
              }
              return null;
            },
            onSaved: (String? value) => _email = value!.trim(),
          ),
          const SizedBox(height: 15),
          TextFormField(
            obscureText: true,
            decoration: _inputDecoration('Password', Icons.lock_outline),
            style: const TextStyle(color: Colors.white),
            validator: (String? value) {
              if (value == null || value.length < 6) {
                return 'Password must be at least 6 characters.';
              }
              return null;
            },
            onSaved: (String? value) => _password = value!,
          ),
          const SizedBox(height: 30),
          _isLoading
              ? const CircularProgressIndicator(color: Colors.white)
              : ElevatedButton.icon(
            onPressed: _submit,
            icon: const Icon(Icons.login, size: 20),
            label: const Text('Login', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            style: _buttonStyle(),
          ),
        ],
      ),
    );
  }
}

// Registration Form Widget
class _RegisterForm extends StatefulWidget {
  const _RegisterForm();

  @override
  State<_RegisterForm> createState() => __RegisterFormState();
}

class __RegisterFormState extends State<_RegisterForm> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  String _email = '';
  String _password = '';
  bool _isLoading = false;

  Future<void> _submit() async {
    if (_formKey.currentState!.validate()) {
      _formKey.currentState!.save();
      setState(() => _isLoading = true);
      try {
        await _auth.createUserWithEmailAndPassword(email: _email, password: _password);
        // Auth state listener handles navigation
      } on FirebaseAuthException catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.message ?? 'Registration failed.')),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        children: <Widget>[
          TextFormField(
            keyboardType: TextInputType.emailAddress,
            decoration: _inputDecoration('Email', Icons.email_outlined),
            style: const TextStyle(color: Colors.white),
            validator: (String? value) {
              if (value == null || !value.contains('@')) {
                return 'Please enter a valid email.';
              }
              return null;
            },
            onSaved: (String? value) => _email = value!.trim(),
          ),
          const SizedBox(height: 15),
          TextFormField(
            obscureText: true,
            decoration: _inputDecoration('Password', Icons.lock_outline),
            style: const TextStyle(color: Colors.white),
            validator: (String? value) {
              if (value == null || value.length < 6) {
                return 'Password must be at least 6 characters.';
              }
              return null;
            },
            onSaved: (String? value) => _password = value!,
          ),
          const SizedBox(height: 30),
          _isLoading
              ? const CircularProgressIndicator(color: Colors.white)
              : ElevatedButton.icon(
            onPressed: _submit,
            icon: const Icon(Icons.person_add, size: 20),
            label: const Text('Register', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            style: _buttonStyle(),
          ),
        ],
      ),
    );
  }
}

// Shared styling helpers for Auth Forms
InputDecoration _inputDecoration(String label, IconData icon) {
  return InputDecoration(
    labelText: label,
    labelStyle: const TextStyle(color: Colors.white70),
    prefixIcon: Icon(icon, color: Colors.white70),
    enabledBorder: OutlineInputBorder(
      borderSide: const BorderSide(color: Colors.white54, width: 1.5),
      borderRadius: BorderRadius.circular(30),
    ),
    focusedBorder: OutlineInputBorder(
      borderSide: const BorderSide(color: Colors.white, width: 2),
      borderRadius: BorderRadius.circular(30),
    ),
    errorBorder: OutlineInputBorder(
      borderSide: BorderSide(color: Colors.red.shade300, width: 1.5),
      borderRadius: BorderRadius.circular(30),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderSide: BorderSide(color: Colors.red.shade300, width: 2),
      borderRadius: BorderRadius.circular(30),
    ),
    fillColor: Colors.white.withOpacity(0.1),
    filled: true,
  );
}

ButtonStyle _buttonStyle() {
  return ElevatedButton.styleFrom(
    foregroundColor: Colors.indigo.shade800,
    backgroundColor: Colors.white,
    padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 15),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(30),
    ),
    elevation: 5,
  );
}

// --------------------------------------------------------------------
// 4. MAIN HOMEPAGE & NAVIGATION
// --------------------------------------------------------------------

class ExpenseHomePage extends StatefulWidget {
  final String uid; // User ID
  const ExpenseHomePage({super.key, required this.uid});

  @override
  State<ExpenseHomePage> createState() => _ExpenseHomePageState();
}

class _ExpenseHomePageState extends State<ExpenseHomePage> with SingleTickerProviderStateMixin {
  static const int _initialLimit = 15;
  static const int _loadMoreAmount = 15;
  int _dataLimit = _initialLimit;

  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _loadMore() {
    setState(() {
      _dataLimit += _loadMoreAmount;
    });
  }

  void _showAddTransactionModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext context) => SingleChildScrollView(
        padding: EdgeInsets.only(
          top: 20,
          left: 20,
          right: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20, // Adjusted padding
        ),
        child: _AddTransactionForm(uid: widget.uid),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Wallet', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
        backgroundColor: Colors.indigo.shade600,
        elevation: 0,
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.logout, color: Colors.white),
            onPressed: () async {
              await _auth.signOut();
            },
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: const <Widget>[
            Tab(icon: Icon(Icons.history), text: 'History'),
            Tab(icon: Icon(Icons.calendar_month), text: 'Calendar'),
            Tab(icon: Icon(Icons.show_chart), text: 'Chart'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: <Widget>[
          // The issue in the Unhandled Exception was related to Dart's analyzer
          // not correctly inferring the types when VoidCallback was conflicting.
          _HistoryView(
            uid: widget.uid,
            dataLimit: _dataLimit,
            loadMore: _loadMore,
          ),
          _CalendarView(uid: widget.uid),
          _LineChartView(uid: widget.uid),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showAddTransactionModal(context),
        backgroundColor: Colors.indigo.shade600,
        child: const Icon(Icons.add, color: Colors.white),
      ),
    );
  }
}

// --------------------------------------------------------------------
// 5. UTILITY: CSV Export Logic - FIXED
// --------------------------------------------------------------------

void _downloadCsv(BuildContext context, String csv) async {
  final String fileName = "transactions_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.csv";

  if (kIsWeb) {
    _downloadCsvWeb(context, csv, fileName);
  }
  else {
    // === MOBILE IMPLEMENTATION (Android/iOS) ===
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Requesting storage permission...')),
    );

    PermissionStatus status = await Permission.storage.request();

    if (status.isGranted) {
      try {
        // Use io.Directory and io.Platform from the prefixed import
        final Directory? dir = await (io.Platform.isAndroid ? getExternalStorageDirectory() : getApplicationDocumentsDirectory());

        if (dir == null) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Error: Could not access storage directory.')),
            );
          }
          return;
        }

        // Use io.Directory.path
        final String filePath = '${dir.path}/$fileName';

        // Use io.File constructor (only 1 argument) and writeAsString
        final io.File file = io.File(filePath);

        await file.writeAsString(csv);

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('File saved to: ${dir.path}'),
              duration: const Duration(seconds: 5),
            ),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to save file: $e')),
          );
        }
      }
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Storage permission denied. File not saved.')),
      );
    }
  }
}

// Web-specific implementation helper - FIXED
void _downloadCsvWeb(BuildContext context, String csv, String fileName) {
  // Use html.Blob, html.Url, and html.AnchorElement from the prefixed import.
  final Uint8List bytes = Uint8List.fromList(utf8.encode(csv));

  // The dynamic casting is used because the dart:html types are only available
  // on the web compiler, but the analyzer needs to know what they are.
  final dynamic blob = html.Url.createObjectUrlFromBlob(
    (html.Blob(<dynamic>[bytes], 'text/csv') as dynamic),
  );

  final dynamic anchor = (html.AnchorElement(href: blob) as dynamic)
    ..setAttribute("download", fileName)
    ..click();
  html.Url.revokeObjectUrl(blob);

  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('Export complete. Check your downloads folder.')),
  );
}


// --------------------------------------------------------------------
// 6. HISTORY VIEW
// --------------------------------------------------------------------

class _HistoryView extends StatefulWidget {
  final String uid;
  final int dataLimit;
  final VoidCallback loadMore;

  const _HistoryView({required this.uid, required this.dataLimit, required this.loadMore});

  @override
  State<_HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<_HistoryView> {
  String? _filterType;

  void _exportToCsv(BuildContext context) async {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Preparing data for export...')),
    );
    try {
      final List<Transaction> transactions = await _expenseService.getAllTransactionsForExport(widget.uid);
      if (transactions.isEmpty) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No transactions to export.')),
          );
        }
        return;
      }

      List<List<dynamic>> csvData = <List<dynamic>>[
        <dynamic>['ID', 'Date', 'Type', 'Description', 'Amount'],
      ];
      final DateFormat dateFormat = DateFormat('yyyy-MM-dd HH:mm:ss');

      for (Transaction t in transactions) {
        csvData.add(<dynamic>[
          t.id,
          dateFormat.format(t.date),
          t.type,
          t.description,
          t.amount,
        ]);
      }

      String csv = const ListToCsvConverter().convert(csvData);
      if (context.mounted) {
        _downloadCsv(context, csv);
      }

    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to export data.')),
        );
      }
    }
  }

  // Type Filter Toggle
  Widget _buildFilterToggle() {
    return SegmentedButton<String?>(
      segments: const <ButtonSegment<String?>>[
        ButtonSegment<String?>(
          value: null,
          label: Text('All'),
          icon: Icon(Icons.list),
        ),
        ButtonSegment<String?>(
          value: 'income',
          label: Text('Income'),
          icon: Icon(Icons.arrow_upward),
        ),
        ButtonSegment<String?>(
          value: 'expense',
          label: Text('Expense'),
          icon: Icon(Icons.arrow_downward),
        ),
      ],
      selected: {_filterType},
      onSelectionChanged: (Set<String?> newSelection) {
        setState(() {
          _filterType = newSelection.first;
        });
      },
      style: SegmentedButton.styleFrom(
        foregroundColor: Colors.indigo.shade600,
        selectedForegroundColor: Colors.white,
        selectedBackgroundColor: Colors.indigo.shade600,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Transaction>>(
      stream: _expenseService.getTransactionsStream(uid: widget.uid, limit: widget.dataLimit, typeFilter: _filterType),
      builder: (BuildContext context, AsyncSnapshot<List<Transaction>> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}', style: const TextStyle(color: Colors.red)));
        }

        final List<Transaction> transactions = snapshot.data ?? <Transaction>[];

        final double totalIncome = transactions
            .where((Transaction t) => t.type == 'income')
            .fold(0.0, (double sum, Transaction item) => sum + item.amount);
        final double totalExpense = transactions
            .where((Transaction t) => t.type == 'expense')
            .fold(0.0, (double sum, Transaction item) => sum + item.amount);
        final double balance = totalIncome - totalExpense;

        final DateTime now = DateTime.now();
        final double currentMonthExpense = transactions
            .where((Transaction t) => t.type == 'expense' && t.date.year == now.year && t.date.month == now.month)
            .fold(0.0, (double sum, Transaction item) => sum + item.amount);

        final bool hasMoreData = transactions.length == widget.dataLimit && _filterType == null;

        if (transactions.isEmpty && _filterType == null) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                _buildFilterToggle(),
                const SizedBox(height: 50),
                const Text(
                  'No transactions yet! Start tracking your money.',
                  style: TextStyle(fontSize: 16, color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          );
        }
        if (transactions.isEmpty && _filterType != null) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                _buildFilterToggle(),
                const SizedBox(height: 50),
                Text(
                  'No ${_filterType} transactions found.',
                  style: const TextStyle(fontSize: 16, color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          );
        }

        return Column(
          children: <Widget>[
            _BudgetLimitWarning(uid: widget.uid, currentMonthExpense: currentMonthExpense),
            _BalanceSummaryCard(
              balance: balance,
              income: totalIncome,
              expense: totalExpense,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  _buildFilterToggle(),
                  TextButton.icon(
                    onPressed: () => _exportToCsv(context),
                    icon: const Icon(Icons.download, size: 20, color: Colors.indigo),
                    label: const Text(
                      'Export to CSV',
                      style: TextStyle(color: Colors.indigo, fontWeight: FontWeight.bold),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8.0, left: 16.0, right: 16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8.0),
                      child: Text(
                        'History',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: transactions.length + (hasMoreData ? 1 : 0),
                        itemBuilder: (BuildContext context, int index) {

                          if (index == transactions.length) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 10.0, bottom: 20.0),
                              child: Center(
                                child: ElevatedButton(
                                  onPressed: widget.loadMore,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.indigo.shade50,
                                    foregroundColor: Colors.indigo.shade600,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                  ),
                                  child: const Text('Load More Transactions'),
                                ),
                              ),
                            );
                          }

                          final Transaction t = transactions[index];
                          return _TransactionTile(transaction: t);
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// --------------------------------------------------------------------
// 7. LINE CHART VIEW
// --------------------------------------------------------------------

class _ChartData {
  final List<FlSpot> lineSpots;
  final List<FlSpot>? lineSpots2;
  final double minX;
  final double maxX;
  final double minY;
  final double maxY;
  final Map<double, String> axisLabels;
  final _ChartFilterType filterType;
  _ChartData({
    required this.lineSpots,
    this.lineSpots2,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.axisLabels,
    this.filterType = _ChartFilterType.all,
  });
}

class _LineChartView extends StatefulWidget {
  final String uid;
  const _LineChartView({super.key, required this.uid});

  @override
  State<_LineChartView> createState() => _LineChartViewState();
}

class _LineChartViewState extends State<_LineChartView> {
  _ChartFilterType _filterType = _ChartFilterType.all;
  _ChartGroupPeriod _groupPeriod = _ChartGroupPeriod.month;

  int _getGroupIndex(DateTime date, DateTime referenceDate) {
    switch (_groupPeriod) {
      case _ChartGroupPeriod.day:
        return date.difference(referenceDate).inDays;
      case _ChartGroupPeriod.month:
        return (date.year - referenceDate.year) * 12 + (date.month - referenceDate.month);
      case _ChartGroupPeriod.year:
        return date.year - referenceDate.year;
    }
  }

  // Helper class to process chart data for both single and dual lines
  _ChartData _processTransactionData(
      List<Transaction> transactions,
      _ChartFilterType filterType,
      ) {
    if (transactions.isEmpty) {
      return _ChartData(lineSpots: [], minX: 0, maxX: 0, minY: 0, maxY: 0, axisLabels: {});
    }

    transactions.sort((Transaction a, Transaction b) => a.date.compareTo(b.date));

    // Reference date for index calculation
    final DateTime referenceDate = transactions.first.date;
    final int firstIndex = _getGroupIndex(referenceDate, referenceDate);
    final DateTime lastDate = DateTime.now();
    final int lastIndex = _getGroupIndex(lastDate, referenceDate);

    // 1. Dual-line processor for 'All'
    if (filterType == _ChartFilterType.all) {
      Map<int, double> periodicIncome = {};
      Map<int, double> periodicExpense = {};

      for (Transaction t in transactions) {
        int index = _getGroupIndex(t.date, referenceDate);
        if (t.type == 'income') {
          periodicIncome[index] = (periodicIncome[index] ?? 0) + t.amount;
        } else {
          periodicExpense[index] = (periodicExpense[index] ?? 0) + t.amount;
        }
      }

      double cumulativeIncome = 0;
      double cumulativeExpense = 0;
      double maxY = 0;
      final List<FlSpot> incomeSpots = <FlSpot>[];
      final List<FlSpot> expenseSpots = <FlSpot>[];
      final Map<double, String> axisLabels = {};


      for (int i = firstIndex; i <= lastIndex; i++) {
        cumulativeIncome += periodicIncome[i] ?? 0;
        cumulativeExpense += periodicExpense[i] ?? 0;

        incomeSpots.add(FlSpot(i.toDouble(), cumulativeIncome));
        expenseSpots.add(FlSpot(i.toDouble(), cumulativeExpense));

        maxY = [maxY, cumulativeIncome, cumulativeExpense].reduce((double a, double b) => a > b ? a : b);
        _populateAxisLabel(i, firstIndex, lastIndex, referenceDate, axisLabels);
      }

      return _ChartData(
        lineSpots: incomeSpots,
        lineSpots2: expenseSpots,
        minX: firstIndex.toDouble(),
        maxX: lastIndex.toDouble(),
        minY: 0,
        maxY: maxY * 1.1,
        axisLabels: axisLabels,
        filterType: _ChartFilterType.all,
      );
    }

    // 2. Single line processor (Income or Expense)
    Iterable<Transaction> filteredTransactions = transactions.where((Transaction t) =>
    (filterType == _ChartFilterType.income && t.type == 'income') ||
        (filterType == _ChartFilterType.expense && t.type == 'expense'));

    if (filteredTransactions.isEmpty) {
      return _ChartData(lineSpots: [], minX: 0, maxX: 0, minY: 0, maxY: 0, axisLabels: {});
    }

    Map<int, double> periodicData = {};
    for (Transaction t in filteredTransactions) {
      int index = _getGroupIndex(t.date, referenceDate);
      periodicData[index] = (periodicData[index] ?? 0) + t.amount;
    }

    double cumulativeAmount = 0;
    double maxY = 0;
    final List<FlSpot> lineSpots = <FlSpot>[];
    final Map<double, String> axisLabels = {};

    for (int i = firstIndex; i <= lastIndex; i++) {
      cumulativeAmount += periodicData[i] ?? 0;
      lineSpots.add(FlSpot(i.toDouble(), cumulativeAmount));
      maxY = math.max(maxY, cumulativeAmount);
      _populateAxisLabel(i, firstIndex, lastIndex, referenceDate, axisLabels);
    }

    return _ChartData(
      lineSpots: lineSpots,
      minX: firstIndex.toDouble(),
      maxX: lastIndex.toDouble(),
      minY: 0,
      maxY: maxY * 1.1,
      axisLabels: axisLabels,
      filterType: filterType,
    );
  }

  void _populateAxisLabel(int index, int firstIndex, int lastIndex, DateTime referenceDate, Map<double, String> axisLabels) {
    if (index == firstIndex || index % (math.max(1, (lastIndex - firstIndex) ~/ 5)) == 0 || index == lastIndex) {
      DateTime date;
      if (_groupPeriod == _ChartGroupPeriod.day) {
        date = referenceDate.add(Duration(days: index - firstIndex));
        axisLabels[index.toDouble()] = DateFormat('MMM d').format(date);
      } else if (_groupPeriod == _ChartGroupPeriod.month) {
        date = DateTime(referenceDate.year, referenceDate.month + index - firstIndex);
        axisLabels[index.toDouble()] = DateFormat('MMM yyyy').format(date);
      } else {
        date = DateTime(referenceDate.year + index - firstIndex);
        axisLabels[index.toDouble()] = DateFormat('yyyy').format(date);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Transaction>>(
      future: _expenseService.getAllTransactionsForExport(widget.uid),
      builder: (BuildContext context, AsyncSnapshot<List<Transaction>> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}', style: const TextStyle(color: Colors.red)));
        }

        final List<Transaction> transactions = snapshot.data ?? <Transaction>[];
        final _ChartData chartData = _processTransactionData(transactions, _filterType);

        return SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text('Cumulative Financial Overview', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),

                // --- 1. Filter Control (Income/Expense/All) ---
                Text('Transaction Type:', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.indigo.shade800)),
                const SizedBox(height: 5),
                _buildTypeFilter(),
                const SizedBox(height: 15),

                // --- 2. Grouping Control (Day/Month/Year) ---
                Text('Group By:', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.indigo.shade800)),
                const SizedBox(height: 5),
                _buildPeriodFilter(),
                const SizedBox(height: 20),

                // --- Legend ---
                if (_filterType == _ChartFilterType.all) _buildDualLegend() else _buildSingleLegend(),

                // --- Chart Area ---
                Container(
                  height: 300,
                  padding: const EdgeInsets.only(top: 20, right: 10, left: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(15),
                    boxShadow: const <BoxShadow>[BoxShadow(color: Colors.black12, blurRadius: 10)],
                  ),
                  child: transactions.isEmpty
                      ?
                  const Center(child: Text('No data to display in the chart. Add some transactions!'))
                      : LineChart(
                    _buildLineChartData(chartData),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTypeFilter() {
    return SegmentedButton<_ChartFilterType>(
      segments: const <ButtonSegment<_ChartFilterType>>[
        ButtonSegment<_ChartFilterType>(value: _ChartFilterType.all, label: Text('All')),
        ButtonSegment<_ChartFilterType>(value: _ChartFilterType.income, label: Text('Income')),
        ButtonSegment<_ChartFilterType>(value: _ChartFilterType.expense, label: Text('Expense')),
      ],
      selected: {_filterType},
      onSelectionChanged: (Set<_ChartFilterType> newSelection) {
        setState(() {
          _filterType = newSelection.first;
        });
      },
      style: SegmentedButton.styleFrom(
        foregroundColor: Colors.indigo.shade600,
        selectedForegroundColor: Colors.white,
        selectedBackgroundColor: Colors.indigo.shade600,
      ),
    );
  }

  Widget _buildPeriodFilter() {
    return SegmentedButton<_ChartGroupPeriod>(
      segments: const <ButtonSegment<_ChartGroupPeriod>>[
        ButtonSegment<_ChartGroupPeriod>(value: _ChartGroupPeriod.day, label: Text('Day')),
        ButtonSegment<_ChartGroupPeriod>(value: _ChartGroupPeriod.month, label: Text('Month')),
        ButtonSegment<_ChartGroupPeriod>(value: _ChartGroupPeriod.year, label: Text('Year')),
      ],
      selected: {_groupPeriod},
      onSelectionChanged: (Set<_ChartGroupPeriod> newSelection) {
        setState(() {
          _groupPeriod = newSelection.first;
        });
      },
      style: SegmentedButton.styleFrom(
        foregroundColor: Colors.indigo.shade600,
        selectedForegroundColor: Colors.white,
        selectedBackgroundColor: Colors.indigo.shade600,
      ),
    );
  }

  LineChartData _buildLineChartData(_ChartData data) {
    if (data.lineSpots.isEmpty) {
      return LineChartData(titlesData: const FlTitlesData(show: false));
    }

    return LineChartData(
      minX: data.minX,
      maxX: data.maxX,
      minY: data.minY,
      maxY: data.maxY,
      gridData: FlGridData(
        show: true,
        drawVerticalLine: true,
        getDrawingHorizontalLine: (double value) => const FlLine(
          color: Color(0xffececec),
          strokeWidth: 1,
        ),
        getDrawingVerticalLine: (double value) => const FlLine(
          color: Color(0xffececec),
          strokeWidth: 1,
        ),
      ),
      titlesData: FlTitlesData(
        show: true,
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        // X-Axis (Grouped Period)
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: 1,
            getTitlesWidget: (double value, TitleMeta meta) {
              final String text = data.axisLabels[value] ?? '';
              return SideTitleWidget(
                axisSide: meta.axisSide,
                space: 8.0,
                child: Text(text, style: TextStyle(fontSize: 10, color: Colors.indigo.shade600)),
              );
            },
          ),
        ),
        // Y-Axis (Amount)
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 45,
            getTitlesWidget: (double value, TitleMeta meta) {

              if (value == 0 && data.minY >= 0) return const Text('');
              return Text(
                '₹${(value / 1000).toStringAsFixed(0)}K', // Show in Thousands
                style: const TextStyle(fontSize: 10),
                textAlign: TextAlign.left,
              );
            },
          ),
        ),
      ),
      borderData: FlBorderData(
        show: true,
        border: Border.all(color: Colors.grey.shade300, width: 1),
      ),
      lineBarsData: _buildLineBarsData(data),
    );
  }

  List<LineChartBarData> _buildLineBarsData(_ChartData data) {
    if (data.filterType == _ChartFilterType.all) {
      // Dual Line for All
      return <LineChartBarData>[
        // Income Line (Green)
        LineChartBarData(
          spots: data.lineSpots,
          isCurved: true,
          color: Colors.green.shade400,
          barWidth: 3,
          isStrokeCapRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(show: false),
        ),
        // Expense Line (Red)
        LineChartBarData(
          spots: data.lineSpots2!,
          isCurved: true,
          color: Colors.red.shade400,
          barWidth: 3,
          isStrokeCapRound: true,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(show: false),
        ),
      ];
    } else {
      // Single Line for Income or Expense
      Color lineColor = data.filterType == _ChartFilterType.income ?
      Colors.green.shade500 : Colors.red.shade500;
      return <LineChartBarData>[
        LineChartBarData(
          spots: data.lineSpots,
          isCurved: true,
          color: lineColor,
          barWidth: 4,
          isStrokeCapRound: true,
          dotData: FlDotData(show: data.lineSpots.length < 50, getDotPainter: _getDotPainter),
          belowBarData: BarAreaData(show: false),
        ),
      ];
    }
  }

  static FlDotPainter _getDotPainter(FlSpot spot, double percent, LineChartBarData barData, int index) {
    return FlDotCirclePainter(
      radius: 4,
      color: barData.color!,
      strokeColor: Colors.white,
      strokeWidth: 2,
    );
  }

  Widget _buildDualLegend() {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 10.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          _LegendItem(color: Colors.green, title: 'Cumulative Income'),
          SizedBox(width: 20),
          _LegendItem(color: Colors.red, title: 'Cumulative Expense'),
        ],
      ),
    );
  }

  Widget _buildSingleLegend() {
    final bool isIncome = _filterType == _ChartFilterType.income;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10.0),
      child: Center(
        child: _LegendItem(
          color: isIncome ? Colors.green : Colors.red,
          title: 'Cumulative ${isIncome ? 'Income' : 'Expense'}',
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  final Color color;
  final String title;

  const _LegendItem({required this.color, required this.title});
  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(width: 15, height: 3, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 8),
        Text(title, style: const TextStyle(fontSize: 14, color: Colors.black87, fontWeight: FontWeight.w600)),
      ],
    );
  }
}

// --------------------------------------------------------------------
// 8. CALENDAR VIEW
// --------------------------------------------------------------------

class _CalendarView extends StatefulWidget {
  final String uid;
  const _CalendarView({required this.uid});

  @override
  State<_CalendarView> createState() => _CalendarViewState();
}

class _CalendarViewState extends State<_CalendarView> {
  DateTime _selectedDay = DateTime.now();

  Future<void> _selectDate(BuildContext context) async {
    final DateTime?
    picked = await showDatePicker(
      context: context,
      initialDate: _selectedDay,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      builder: (BuildContext context, Widget? child) {
        return Theme(
          data: ThemeData.light().copyWith(
            colorScheme: ColorScheme.light(
              primary: Colors.indigo.shade600,
              onPrimary: Colors.white,
              onSurface: Colors.indigo.shade800,
            ),
            dialogBackgroundColor: Colors.white,
          ),
          child: child!,
        );
      },
    );
    if (picked != null) {
      final DateTime newSelectedDay = DateTime(picked.year, picked.month, picked.day);
      if (newSelectedDay != _selectedDay) {
        setState(() {
          _selectedDay = newSelectedDay;
        });
      }
    }
  }

  // Delete method
  void _deleteTransaction(String id) async {
    try {
      await _expenseService.deleteTransaction(widget.uid, id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Transaction deleted.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to delete transaction.')),
        );
      }
    }
  }


  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                'Filter by Date',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),

              OutlinedButton.icon(
                onPressed: () => _selectDate(context),
                icon: const Icon(Icons.edit_calendar, size: 20),
                label: Text(
                  'Selected Date: ${DateFormat('EEE, MMM d, yyyy').format(_selectedDay)}',
                  style: const TextStyle(fontSize: 16),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.indigo.shade600,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 15),
                  side: BorderSide(color: Colors.indigo.shade300, width: 1),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
          child: Text(
            'Transactions on ${DateFormat('EEE, MMM d, yyyy').format(_selectedDay)}',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),

        Expanded(
          child: StreamBuilder<List<Transaction>>(
            stream: _expenseService.getTransactionsStream(uid: widget.uid, dateFilter: _selectedDay),
            builder: (BuildContext context, AsyncSnapshot<List<Transaction>> snapshot) {

              if (snapshot.connectionState == ConnectionState.waiting) {
                return
                  const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(child: Text('Error loading transactions: ${snapshot.error}', style: const TextStyle(color: Colors.red)));
              }

              final List<Transaction> transactions = snapshot.data ?? <Transaction>[];
              if (transactions.isEmpty) {
                return Center(
                  child: Text(
                    'No transactions recorded for this day.',
                    style: TextStyle(fontSize: 16, color: Colors.grey.shade600),
                  ),
                );
              }

              return ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 16.0),
                itemCount: transactions.length,
                itemBuilder: (BuildContext context, int index) {
                  return _TransactionTileWithDelete(
                    transaction: transactions[index],
                    onDelete: _deleteTransaction,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

// --------------------------------------------------------------------
// 9. BUDGET/LIMIT WIDGETS
// --------------------------------------------------------------------

class _BudgetLimitWarning extends StatelessWidget {
  final String uid;
  final double currentMonthExpense;

  const _BudgetLimitWarning({required this.uid, required this.currentMonthExpense});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<double>(
      stream: _expenseService.getMonthlyLimitStream(uid),
      builder: (BuildContext context, AsyncSnapshot<double> snapshot) {
        final double limit = snapshot.data ?? 0.0;

        // If no limit is set, show a prompt to set one
        if (limit == 0.0) {
          return _buildNoLimitSet(context);
        }

        // If a limit is set, check the budget
        if (currentMonthExpense > limit) {
          return _buildLimitExceeded(context, limit);
        } else if (currentMonthExpense > limit * 0.8) {
          return _buildNearingLimit(context, limit);
        }

        // Otherwise, show the current status
        return _buildLimitStatus(context, limit);
      },
    );
  }

  Widget _buildNoLimitSet(BuildContext context) {
    return _buildCard(
      color: Colors.yellow.shade100,
      icon: Icons.info_outline,
      title: 'Monthly Limit Not Set',
      message: 'Set a budget to get alerts and recommendations.',
      action: TextButton(
        onPressed: () => _showLimitModal(context),
        child: Text('SET LIMIT', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.amber.shade900)),
      ),
    );
  }

  Widget _buildLimitExceeded(BuildContext context, double limit) {
    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');
    final double exceededBy = currentMonthExpense - limit;

    // Simple Recommendation
    const String recommendation = 'Recommendation: Review large/non-essential expenses like dining out or subscriptions.';

    return _buildCard(
      color: Colors.red.shade100,
      icon: Icons.warning_amber_rounded,
      title: 'Limit Exceeded!',
      message: 'You have spent ${currencyFormat.format(exceededBy)} over your ₹${limit.toStringAsFixed(0)} monthly limit! $recommendation',
      action: TextButton(
        onPressed: () => _showLimitModal(context),
        child: Text('CHANGE LIMIT', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red.shade900)),
      ),
    );
  }

  Widget _buildNearingLimit(BuildContext context, double limit) {
    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');
    final double remaining = limit - currentMonthExpense;
    return _buildCard(
      color: Colors.orange.shade100,
      icon: Icons.notification_important_outlined,
      title: 'Nearing Limit!',
      message: 'You have only ${currencyFormat.format(remaining)} left before you hit your ₹${limit.toStringAsFixed(0)} limit.',
      action: TextButton(
        onPressed: () => _showLimitModal(context),
        child: Text('VIEW LIMIT', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.orange.shade900)),
      ),
    );
  }

  Widget _buildLimitStatus(BuildContext context, double limit) {
    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');
    final double remaining = limit - currentMonthExpense;
    return _buildCard(
      color: Colors.green.shade100,
      icon: Icons.check_circle_outline,
      title: 'Budget On Track',
      message: 'You have ${currencyFormat.format(remaining)} remaining in your monthly budget.',
      action: TextButton(
        onPressed: () => _showLimitModal(context),
        child: Text('VIEW LIMIT', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green.shade900)),
      ),
    );
  }

  void _showLimitModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext context) => SingleChildScrollView(
        padding: EdgeInsets.only(
            top: 20,
            left: 20,
            right: 20,
            bottom: MediaQuery.of(context).viewInsets.bottom + 20),
        child: _SetMonthlyLimitForm(uid: uid, initialExpense: currentMonthExpense),
      ),
    );
  }

  Widget _buildCard({
    required Color color,
    required IconData icon,
    required String title,
    required String message,
    required Widget action,
  }) {
    return Card(
      color: color,
      margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(icon, color: Colors.black87),
                const SizedBox(width: 8),
                Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 10),
            Text(message, style: const TextStyle(fontSize: 14)),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[action],
            ),
          ],
        ),
      ),
    );
  }
}

class _SetMonthlyLimitForm extends StatefulWidget {
  final String uid;
  final double initialExpense; // Current month's expense for context

  const _SetMonthlyLimitForm({required this.uid, required this.initialExpense});

  @override
  State<_SetMonthlyLimitForm> createState() => __SetMonthlyLimitFormState();
}

class __SetMonthlyLimitFormState extends State<_SetMonthlyLimitForm> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _limitController = TextEditingController();
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadLimit();
  }

  Future<void> _loadLimit() async {
    final DocumentSnapshot snapshot = await _expenseService._getLimitDoc(widget.uid).get();
    double currentLimit = 0.0;
    if (snapshot.exists && snapshot.data() != null) {
      final Map<String, dynamic> data = snapshot.data() as Map<String, dynamic>;
      currentLimit = (data['monthlyExpenseLimit'] as num?)?.toDouble() ?? 0.0;
    }
    _limitController.text = currentLimit > 0 ? currentLimit.toStringAsFixed(0) : '';
    setState(() => _isLoading = false);
  }

  void _submitLimit() async {
    if (_formKey.currentState!.validate()) {
      final double newLimit = double.parse(_limitController.text);
      try {
        await _expenseService.saveMonthlyLimit(widget.uid, newLimit);
        if (mounted) {
          Navigator.of(context).pop();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Monthly limit saved!')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Failed to save limit.')),
          );
        }
      }
    }
  }

  @override
  void dispose() {
    _limitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');

    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Text(
            'Set Monthly Expense Limit',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 20),
          Text(
            'Current Month\'s Expense: ${currencyFormat.format(widget.initialExpense)}',
            style: const TextStyle(fontSize: 16, color: Colors.black87),
          ),
          const SizedBox(height: 15),
          TextFormField(
            controller: _limitController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Monthly Limit (₹)',
              border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(10))),
              prefixIcon: Icon(Icons.money_off),
            ),
            validator: (String? value) {
              if (value == null || value.isEmpty) {
                return 'Please enter an amount.';
              }
              if (double.tryParse(value) == null) {
                return 'Please enter a valid number.';
              }
              if (double.parse(value) <= 0) {
                return 'Amount must be greater than zero.';
              }
              return null;
            },
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: _submitLimit,
            icon: const Icon(Icons.save, color: Colors.white),
            label: const Text(
              'Save Limit',
              style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.indigo.shade600,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------------------
// 10. HELPER WIDGETS
// --------------------------------------------------------------------

class _BalanceSummaryCard extends StatelessWidget {
  final double balance;
  final double income;
  final double expense;

  const _BalanceSummaryCard({
    required this.balance,
    required this.income,
    required this.expense,
  });
  @override
  Widget build(BuildContext context) {
    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      margin: const EdgeInsets.all(16.0).copyWith(top: 0), // Reduce top margin to sit flush after warning
      decoration: BoxDecoration(
        color: Colors.indigo.shade600,
        borderRadius: BorderRadius.circular(15),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Colors.black26,
            blurRadius: 10,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Current Balance',
            style: TextStyle(color: Colors.white70, fontSize: 16),
          ),
          const SizedBox(height: 8),
          Text(
            currencyFormat.format(balance),
            style: TextStyle(
              color: balance >= 0 ? Colors.white : Colors.red.shade300,
              fontSize: 36,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              _StatItem(
                label: 'Income',
                amount: income,
                icon: Icons.arrow_upward_rounded,
                color: Colors.green.shade400,
              ),
              _StatItem(
                label: 'Expense',
                amount: expense,
                icon: Icons.arrow_downward_rounded,
                color: Colors.red.shade400,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  final String label;
  final double amount;
  final IconData icon;
  final Color color;

  const _StatItem({
    required this.label,
    required this.amount,
    required this.icon,
    required this.color,
  });
  @override
  Widget build(BuildContext context) {
    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          currencyFormat.format(amount),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

// WIDGET FOR CALENDAR VIEW WITH DELETE
class _TransactionTileWithDelete extends StatelessWidget {
  final Transaction transaction;
  final void Function(String) onDelete; // Callback to delete

  const _TransactionTileWithDelete({required this.transaction, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return Dismissible(
      key: ValueKey<String>(transaction.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: Colors.red,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        margin: const EdgeInsets.only(bottom: 10),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      confirmDismiss: (DismissDirection direction) {
        return showDialog<bool>(
          context: context,
          builder: (BuildContext ctx) => AlertDialog(
            title: const Text('Confirm Delete'),
            content: const Text('Are you sure you want to delete this transaction?'),
            actions: <Widget>[
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Delete')),
            ],
          ),
        );
      },
      onDismissed: (DismissDirection direction) {
        onDelete(transaction.id);
      },
      child: _TransactionTile(transaction: transaction), // Reuse the existing tile design
    );
  }
}


class _TransactionTile extends StatelessWidget {
  final Transaction transaction;

  const _TransactionTile({required this.transaction});
  @override
  Widget build(BuildContext context) {
    final bool isExpense = transaction.type == 'expense';
    final Color amountColor = isExpense ?
    Colors.red.shade500 : Colors.green.shade500;
    final IconData iconData = isExpense ? Icons.arrow_downward : Icons.arrow_upward;
    final NumberFormat currencyFormat = NumberFormat.currency(locale: 'en_US', symbol: '₹');
    final DateFormat dateFormat = DateFormat('MMM d, yyyy');

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: isExpense ? Colors.red.shade50 : Colors.green.shade50,
          child: Icon(iconData, color: amountColor),
        ),
        title: Text(
          transaction.description,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          dateFormat.format(transaction.date),
          style: TextStyle(color: Colors.grey.shade600),
        ),
        trailing: Text(
          '${isExpense ? '-' : '+'}${currencyFormat.format(transaction.amount)}',
          style: TextStyle(
            color: amountColor,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
      ),
    );
  }
}

class _AddTransactionForm extends StatefulWidget {
  final String uid;
  const _AddTransactionForm({required this.uid});

  @override
  State<_AddTransactionForm> createState() => __AddTransactionFormState();
}

class __AddTransactionFormState extends State<_AddTransactionForm> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  String _transactionType = 'expense';

  void _submitTransaction() async {
    if (_formKey.currentState!.validate()) {
      final Transaction newTransaction = Transaction(
        id: '',
        description: _descriptionController.text,
        amount: double.parse(_amountController.text),
        type: _transactionType,
        date: DateTime.now(),
      );
      try {
        await _expenseService.addTransaction(widget.uid, newTransaction);
        if (mounted) {
          Navigator.of(context).pop();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Transaction saved successfully!'),
              duration: Duration(seconds: 2),
            ),
          );
        }

      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Failed to save transaction. Check console for details.')),
          );
        }
      }
    }
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Text(
            'Record New Transaction',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 20),

          // Transaction Type Selector
          Row(
            children: <Widget>[
              Expanded(
                child: RadioListTile<String>(
                  title: const Text('Expense'),
                  value: 'expense',
                  groupValue: _transactionType,
                  onChanged: (String? value) => setState(() => _transactionType = value!),
                  activeColor: Colors.red.shade600,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              Expanded(
                child: RadioListTile<String>(
                  title: const Text('Income'),
                  value: 'income',
                  groupValue: _transactionType,
                  onChanged: (String? value) => setState(() => _transactionType = value!),
                  activeColor: Colors.green.shade600,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),
          // Description Input
          TextFormField(
            controller: _descriptionController,
            decoration: const InputDecoration(
              labelText: 'Description (e.g., Coffee, Salary)',
              border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(10))),
              prefixIcon: Icon(Icons.description),
            ),
            validator: (String? value) {
              if (value == null || value.isEmpty) {
                return 'Please enter a description.';
              }
              return null;
            },
          ),
          const SizedBox(height: 15),

          // Amount Input
          TextFormField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Amount (₹)',
              border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(10))),
              prefixIcon: Icon(Icons.attach_money),
            ),
            validator: (String? value) {
              if (value == null || value.isEmpty) {
                return 'Please enter an amount.';
              }
              if (double.tryParse(value) == null) {
                return 'Please enter a valid number.';
              }
              if (double.parse(value) <= 0) {
                return 'Amount must be greater than zero.';
              }
              return null;
            },
          ),
          const SizedBox(height: 20),

          // Submit Button
          ElevatedButton.icon(
            onPressed: _submitTransaction,
            icon: const Icon(Icons.check, color: Colors.white),
            label: const Text(
              'Save Transaction',
              style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
            ),

            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.indigo.shade600,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}