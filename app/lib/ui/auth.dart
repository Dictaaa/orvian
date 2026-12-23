import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api.dart';
import '../core/theme.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key, required this.onDone});
  final void Function(bool isNew) onDone;
  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _form = GlobalKey<FormState>();
  late final _server = TextEditingController(text: ref.read(apiProvider).server);
  final _email = TextEditingController(), _password = TextEditingController();
  bool _register = false, _busy = false, _showServer = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_server, _email, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (validateServer(_server.text) != null) setState(() => _showServer = true);
    if (!_form.currentState!.validate() || validateServer(_server.text) != null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(apiProvider).authenticate(_server.text, _email.text, _password.text, register: _register);
      widget.onDone(_register);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _showServer = _showServer || e.status == 0;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Form(
                  key: _form,
                  child: AutofillGroup(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Text(_register ? 'Encantado de conocerte.' : 'Bienvenido de nuevo.',
                          style: outfit(size: 30, weight: FontWeight.w300)),
                      const SizedBox(height: 8),
                      Text(_register ? 'Crea tu cuenta y empezamos.' : 'Soy Orvian. Identifícate y seguimos donde lo dejamos.',
                          style: const TextStyle(color: C.dim, fontSize: 16)),
                      const SizedBox(height: 32),
                      TextFormField(
                        controller: _email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email],
                        textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'Correo'),
                        validator: (v) => (v ?? '').contains('@') ? null : 'Escribe tu correo',
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _password, obscureText: true, onFieldSubmitted: (_) => _submit(),
                        autofillHints: [_register ? AutofillHints.newPassword : AutofillHints.password],
                        decoration: const InputDecoration(labelText: 'Contraseña'),
                        validator: (v) => (v ?? '').length >= 10 ? null : 'Al menos 10 caracteres',
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        child: _showServer
                            ? Padding(
                                padding: const EdgeInsets.only(top: 14),
                                child: TextFormField(
                                  controller: _server, keyboardType: TextInputType.url, autocorrect: false,
                                  decoration: const InputDecoration(labelText: 'Servidor de Orvian'),
                                  validator: (v) => validateServer(v ?? ''),
                                ))
                            : const SizedBox(width: double.infinity),
                      ),
                      if (_error != null)
                        Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text(_error!, style: const TextStyle(color: C.danger))),
                      const SizedBox(height: 24),
                      FilledButton(
                        onPressed: _busy ? null : _submit,
                        child: _busy
                            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(_register ? 'Crear cuenta' : 'Entrar'),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: () => setState(() {
                          _register = !_register;
                          _error = null;
                        }),
                        child: Text(_register ? 'Ya tengo cuenta' : 'Crear una cuenta'),
                      ),
                      if (!_showServer)
                        TextButton(
                          onPressed: () => setState(() => _showServer = true),
                          child: const Text('Cambiar servidor', style: TextStyle(color: C.dim)),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
