import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

import 'device_binding.dart';
import 'vault.dart';

const _clipboard = MethodChannel('com.personal.vault/clipboard');

void main() => runApp(const VaultApp());

class VaultApp extends StatelessWidget {
  const VaultApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff49ddb0),
        brightness: Brightness.dark,
      ),
      scaffoldBackgroundColor: const Color(0xff111916),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    ),
    home: const VaultScreen(),
  );
}

class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key});

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> with WidgetsBindingObserver {
  final _auth = LocalAuthentication();
  final _binding = DeviceBinding();
  bool? _linked;
  bool _relinking = false;
  Timer? _sessionTimer;
  Route<VaultItem>? _addRoute;
  VaultSession? _session;
  List<VaultItem> _items = [];
  bool _busy = false;
  bool _authenticating = false;
  String? _shownId;
  String? _shownValue;
  Timer? _hideTimer;
  int _backgroundChanges = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadBinding();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _sessionTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _backgroundChanges++;
      _lock();
    }
    _hide();
  }

  void _hide() {
    _hideTimer?.cancel();
    if (_shownId != null) {
      setState(() {
        _shownId = null;
        _shownValue = null;
      });
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on VaultError catch (error) {
      _notice(error.message);
    } on TimeoutException {
      _notice('انتهت مهلة الاتصال بالسيرفر. جرّب مرة ثانية.');
    } on HandshakeException {
      _notice('تعذّر التحقق من شهادة HTTPS. تحقّق من تاريخ ووقت الجهاز.');
    } on http.ClientException catch (error) {
      final certificateError = error.message.contains(
        'CERTIFICATE_VERIFY_FAILED',
      );
      _notice(
        certificateError
            ? 'تعذّر التحقق من شهادة HTTPS. تحقّق من تاريخ ووقت الجهاز.'
            : 'تعذّر الوصول إلى سيرفر الخزنة. تحقّق من الإنترنت.',
      );
    } on IOException {
      _notice('تعذّر الوصول إلى سيرفر الخزنة. تحقّق من الإنترنت.');
    } on FormatException {
      _notice('وصل رد غير متوقّع من سيرفر الخزنة.');
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Khaznati vault operation: ${error.runtimeType}');
      }
      _notice('تعذّر إكمال العملية داخل التطبيق. جرّب مجدداً.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadBinding() async {
    try {
      final linked = await _binding.isLinked();
      if (mounted) setState(() => _linked = linked);
    } catch (_) {
      _notice('تعذّر الوصول إلى تخزين الجهاز الآمن.');
    }
  }

  bool _canOpen(int changes) =>
      mounted &&
      changes == _backgroundChanges &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _lock() {
    _hide();
    _sessionTimer?.cancel();
    if (_session == null) return;
    final route = _addRoute;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
    setState(() {
      _session = null;
      _items = [];
    });
  }

  Future<void> _bindDevice(VaultCredentials input) => _run(() async {
    final changes = _backgroundChanges;
    final List<BiometricType> available;
    try {
      available = await _auth.getAvailableBiometrics();
    } on LocalAuthException {
      _notice('تعذّر التحقق من البصمة أو Face ID في إعدادات الجهاز.');
      return;
    }
    if (available.isEmpty ||
        (Platform.isAndroid && !available.contains(BiometricType.strong))) {
      _notice(
        Platform.isAndroid
            ? 'أضف بصمة إصبع من إعدادات الأمان على جهازك، ثم جرّب الربط مجدداً.'
            : 'فعّل Face ID أو Touch ID من إعدادات الجهاز ثم جرّب الربط مجدداً.',
      );
      return;
    }
    if (!_canOpen(changes)) return;
    final session = await VaultSession.signIn(input.$1, input.$2, input.$3);
    if (!_canOpen(changes)) return;
    // On iOS, creating a biometric-protected Keychain item does not itself
    // authenticate the user. Open only through the protected read below.
    try {
      await _binding.save(input);
    } on PlatformException catch (error) {
      final reason = error.message ?? '';
      final biometricCode = RegExp(r'Biometric authentication error \[(\d+)\]')
          .firstMatch(reason)
          ?.group(1);
      if (kDebugMode) {
        debugPrint(
          'Khaznati binding storage: ${biometricCode ?? error.runtimeType}',
        );
      }
      _notice(switch (biometricCode) {
        '5' || '10' || '13' => 'تم إلغاء المصادقة بالبصمة. جرّب الربط مجدداً.',
        '7' ||
        '9' => 'البصمة مقفلة مؤقتاً. افتح الهاتف برمز القفل ثم أعد المحاولة.',
        _ => 'تعذّر حفظ الربط في تخزين الجهاز المحمي بالبصمة. تحقّق من إعدادات أمان الجهاز وأعد المحاولة.',
      });
      return;
    }
    if (mounted) {
      setState(() {
        _linked = true;
        _relinking = false;
      });
    }
    if (_canOpen(changes)) await _openLinkedVault(session);
  });

  Future<void> _unlockVault() => _run(_openLinkedVault);

  Future<void> _openLinkedVault([VaultSession? initialSession]) async {
    final changes = _backgroundChanges;
    VaultCredentials? input;
    try {
      input = await _binding.unlock();
    } on PlatformException {
      _notice('تعذّر الفتح بالبصمة أو Face ID. جرّب مجدداً أو أعد ربط الجهاز.');
      return;
    }
    if (!_canOpen(changes)) return;
    if (input == null) {
      setState(() => _relinking = true);
      return;
    }
    final session =
        initialSession ??
        await VaultSession.signIn(input.$1, input.$2, input.$3);
    final items = await session.list();
    if (!_canOpen(changes)) return;
    setState(() {
      _session = session;
      _items = items;
    });
    _sessionTimer?.cancel();
    _sessionTimer = Timer(const Duration(minutes: 14), _lock);
  }

  Widget _lockedView() {
    if (_linked == null) {
      return Center(
        child: TextButton(
          onPressed: _busy ? null : () => _run(_loadBinding),
          child: const Text('إعادة التحقق من ربط الجهاز'),
        ),
      );
    }
    if (!_linked! || _relinking) {
      return SignInForm(
        busy: _busy,
        onSubmit: _bindDevice,
        onCancel: _linked! && !_busy
            ? () => setState(() => _relinking = false)
            : null,
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton.icon(
            onPressed: _busy ? null : _unlockVault,
            icon: const Icon(Icons.fingerprint),
            label: const Text('فتح الخزنة بالبصمة أو Face ID'),
          ),
          TextButton(
            onPressed: _busy ? null : () => setState(() => _relinking = true),
            child: const Text('إعادة ربط الجهاز'),
          ),
        ],
      ),
    );
  }

  Future<void> _refresh() => _run(() async {
    final session = _session!;
    final items = await session.list();
    if (mounted && identical(_session, session)) {
      setState(() => _items = items);
    }
  });

  Future<void> _add() async {
    _hide();
    final session = _session!;
    final navigator = Navigator.of(context);
    final route = DialogRoute<VaultItem>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AddItemDialog(session: session),
    );
    _addRoute = route;
    final item = await navigator.push(route);
    if (_addRoute == route) _addRoute = null;
    if (item != null && mounted && identical(_session, session)) {
      setState(() {
        _items = [
          ..._items,
          item,
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      });
      _notice('تم حفظ العنصر.');
    }
  }

  Future<void> _reveal(VaultItem item) async {
    if (_authenticating || _busy) return;
    if (_shownId == item.id) {
      _hide();
      return;
    }
    _hide();
    final changes = _backgroundChanges;
    setState(() => _authenticating = true);
    try {
      final authenticated = await _auth.authenticate(
        localizedReason: 'أكّد هويتك لإظهار القيمة السرّية.',
        biometricOnly: true,
      );
      if (!mounted || !authenticated || changes != _backgroundChanges) return;
      final value = await _session!.reveal(item);
      if (!mounted ||
          changes != _backgroundChanges ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      setState(() {
        _shownId = item.id;
        _shownValue = value;
      });
      _hideTimer = Timer(const Duration(seconds: 25), _hide);
    } on LocalAuthException {
      _notice('تعذّرت المصادقة. تحقق من إعداد Face ID أو البصمة على جهازك.');
    } catch (_) {
      _notice('تعذّر إظهار القيمة السرّية.');
    } finally {
      if (mounted) setState(() => _authenticating = false);
    }
  }

  Future<void> _copy(VaultItem item) async {
    final value = _shownValue;
    if (_shownId != item.id || value == null) return;
    try {
      await _clipboard.invokeMethod<void>('copy', value);
      _notice('تم النسخ.');
    } catch (_) {
      _notice('تعذّر النسخ.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = _session != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('خزنتي'),
        actions: [
          if (signedIn) ...[
            IconButton(
              tooltip: 'تحديث',
              onPressed: _busy || _authenticating ? null : _refresh,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: 'قفل الخزنة',
              onPressed: _busy || _authenticating ? null : _lock,
              icon: const Icon(Icons.lock_outline),
            ),
          ],
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      floatingActionButton: signedIn
          ? FloatingActionButton.extended(
              onPressed: _busy || _authenticating ? null : _add,
              icon: const Icon(Icons.add),
              label: const Text('إضافة سر'),
            )
          : null,
      body: !signedIn
          ? _lockedView()
          : _items.isEmpty
          ? const Center(child: Text('خزنتك فارغة. أضف أول سر.'))
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
              itemCount: _items.length,
              itemBuilder: (context, index) {
                final item = _items[index];
                final shown = _shownId == item.id;
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ListTile(
                          leading: const Icon(Icons.key_outlined),
                          title: Text(item.name),
                          subtitle: Text(
                            [
                              itemTypes[item.type] ?? 'سر آخر',
                              if (item.account.isNotEmpty) item.account,
                            ].join(' · '),
                          ),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: shown
                                  ? ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxHeight: 140,
                                      ),
                                      child: SingleChildScrollView(
                                        child: Text(
                                          _shownValue!,
                                          textDirection: TextDirection.ltr,
                                        ),
                                      ),
                                    )
                                  : TextButton(
                                      onPressed: _authenticating
                                          ? null
                                          : () => _reveal(item),
                                      child: const Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: Text('••••••••   انقر للإظهار'),
                                      ),
                                    ),
                            ),
                            if (shown)
                              IconButton(
                                tooltip: 'نسخ',
                                icon: const Icon(Icons.content_copy),
                                onPressed: () => _copy(item),
                              ),
                            if (shown)
                              IconButton(
                                tooltip: 'إخفاء',
                                icon: const Icon(Icons.visibility_off_outlined),
                                onPressed: _hide,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class SignInForm extends StatefulWidget {
  const SignInForm({
    super.key,
    required this.busy,
    required this.onSubmit,
    this.onCancel,
  });

  final bool busy;
  final Future<void> Function(VaultCredentials) onSubmit;
  final VoidCallback? onCancel;

  @override
  State<SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends State<SignInForm> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _phrase = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _phrase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.lock_outline, size: 56),
              const SizedBox(height: 24),
              TextFormField(
                controller: _email,
                decoration: const InputDecoration(
                  labelText: 'البريد الإلكتروني',
                ),
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                enabled: !widget.busy,
                validator: (value) =>
                    value!.trim().isEmpty ? 'أدخل بريدك.' : null,
              ),
              const SizedBox(height: 12),
              _secretField(
                _password,
                'كلمة مرور الحساب',
                enabled: !widget.busy,
              ),
              const SizedBox(height: 12),
              _secretField(
                _phrase,
                'عبارة تشفير الخزنة',
                enabled: !widget.busy,
                validator: (value) => value!.trim().length < 16
                    ? 'استخدم عبارة مستقلة من ١٦ حرفاً على الأقل.'
                    : null,
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: widget.busy
                    ? null
                    : () {
                        if (!_form.currentState!.validate()) return;
                        final input = (
                          _email.text.trim(),
                          _password.text,
                          _phrase.text,
                        );
                        _password.clear();
                        _phrase.clear();
                        widget.onSubmit(input);
                      },
                child: const Text('ربط هذا الجهاز'),
              ),
              if (widget.onCancel != null)
                TextButton(
                  onPressed: widget.onCancel,
                  child: const Text('رجوع'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class AddItemDialog extends StatefulWidget {
  const AddItemDialog({super.key, required this.session});

  final VaultSession session;

  @override
  State<AddItemDialog> createState() => _AddItemDialogState();
}

class _AddItemDialogState extends State<AddItemDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _account = TextEditingController();
  final _value = TextEditingController();
  String _type = 'password';
  VaultItem? _pending;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _account.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      if (mounted && !_saving && _pending == null && clip?.text != null) {
        _value.text = clip!.text!;
      }
    } on PlatformException {
      if (mounted) setState(() => _error = 'تعذّر اللصق.');
    }
  }

  Future<void> _save() async {
    if (_saving || (_pending == null && !_form.currentState!.validate())) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      _pending ??= await widget.session.prepare(
        _name.text.trim(),
        _type,
        _account.text.trim(),
        _value.text,
      );
      _value.clear();
      await widget.session.save(_pending!);
      if (mounted) Navigator.pop(context, _pending);
    } on VaultError catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'تعذّر الحفظ. تحقق من الاتصال وحاول مجدداً.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editable = !_saving && _pending == null;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('إضافة سر'),
        scrollable: true,
        content: Form(
          key: _form,
          child: Column(
            children: [
              TextFormField(
                controller: _name,
                enabled: editable,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'الاسم، مثل إنستغرام',
                ),
                validator: (value) =>
                    value!.trim().isEmpty ? 'أدخل اسم العنصر.' : null,
              ),
              DropdownButtonFormField<String>(
                initialValue: _type,
                decoration: const InputDecoration(labelText: 'النوع'),
                items: itemTypes.entries
                    .map(
                      (type) => DropdownMenuItem(
                        value: type.key,
                        child: Text(type.value),
                      ),
                    )
                    .toList(),
                onChanged: editable
                    ? (value) => setState(() => _type = value!)
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _account,
                enabled: editable,
                maxLength: 254,
                decoration: const InputDecoration(
                  labelText: 'البريد أو اسم الحساب (اختياري)',
                ),
                textDirection: TextDirection.ltr,
              ),
              _secretField(
                _value,
                'القيمة السرّية',
                enabled: editable,
                validator: (value) {
                  if (value!.isEmpty) return 'أدخل القيمة السرّية.';
                  return utf8.encode(value).length > 65536
                      ? 'القيمة أطول من الحد المسموح.'
                      : null;
                },
              ),
              TextButton.icon(
                onPressed: editable ? _paste : null,
                icon: const Icon(Icons.content_paste),
                label: const Text('لصق القيمة كاملة'),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(
              _saving
                  ? 'جارٍ الحفظ…'
                  : _pending == null
                  ? 'حفظ'
                  : 'إعادة المحاولة',
            ),
          ),
        ],
      ),
    );
  }
}

TextFormField _secretField(
  TextEditingController controller,
  String label, {
  required bool enabled,
  String? Function(String?)? validator,
}) => TextFormField(
  controller: controller,
  decoration: InputDecoration(labelText: label),
  enabled: enabled,
  textDirection: TextDirection.ltr,
  obscureText: true,
  autocorrect: false,
  enableSuggestions: false,
  enableIMEPersonalizedLearning: false,
  validator: validator ?? (value) => value!.isEmpty ? 'هذا الحقل مطلوب.' : null,
);
