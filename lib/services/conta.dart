import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'dados.dart';
import 'servidor.dart';

/// Erro de login ou cadastro com a mensagem pronta pra mostrar na tela.
class ErroDeConta implements Exception {
  final String mensagem;
  const ErroDeConta(this.mensagem);

  @override
  String toString() => mensagem;
}

/// Login do motorista.
class Conta {
  Conta._();

  static GoTrueClient get _auth => Supabase.instance.client.auth;

  static String? get uid => _auth.currentUser?.id;
  static String? get email => _auth.currentUser?.email;

  /// Prepara o servidor e abre o que está guardado no celular. Funciona sem
  /// internet: quem já tinha entrado continua dentro.
  static Future<void> iniciar() async {
    await Supabase.initialize(url: supabaseUrl, publishableKey: supabaseChave);

    final pasta = await getApplicationSupportDirectory();
    Dados.instance = Dados(
      ServidorSupabase(Supabase.instance.client),
      Directory('${pasta.path}/dados'),
    );
    await Dados.instance.iniciar();
    await Dados.instance.abrir(uid);
  }

  static Future<void> entrar(String email, String senha) => _tentar(() async {
    await _auth.signInWithPassword(email: email, password: senha);
    await Dados.instance.abrir(uid);
  });

  /// O perfil do motorista é criado pelo próprio banco junto com o login.
  static Future<void> cadastrar({
    required String nome,
    required String telefone,
    required String email,
    required String senha,
  }) => _tentar(() async {
    final resposta = await _auth.signUp(
      email: email,
      password: senha,
      data: {'nome': nome, 'telefone': telefone},
    );
    if (resposta.session == null) {
      throw const ErroDeConta(
        'Conta criada. Confirme pelo link enviado ao seu e-mail e depois '
        'faça login.',
      );
    }
    await Dados.instance.abrir(uid);
  });

  /// Sai só deste celular. O que ainda estiver na fila continua guardado e é
  /// enviado quando o mesmo motorista entrar de novo.
  static Future<void> sair() async {
    try {
      await _auth.signOut();
    } catch (_) {
      // Sem internet o servidor não fica sabendo, mas o celular já saiu.
    }
    await Dados.instance.abrir(null);
  }

  static Future<void> _tentar(Future<void> Function() acao) async {
    try {
      await acao();
    } on AuthRetryableFetchException {
      throw const ErroDeConta(
        'Sem conexão. Verifique a internet e tente de novo.',
      );
    } on AuthException catch (e) {
      throw ErroDeConta(mensagemDoErro(e.code));
    }
  }

  static String mensagemDoErro(String? codigo) => switch (codigo) {
    'invalid_credentials' => 'E-mail ou senha incorretos.',
    'email_not_confirmed' => 'Confirme seu e-mail antes de entrar.',
    'user_already_exists' ||
    'email_exists' => 'Esse e-mail já está cadastrado.',
    'email_address_invalid' || 'validation_failed' => 'E-mail inválido.',
    'weak_password' => 'Senha muito fraca.',
    'over_request_rate_limit' || 'over_email_send_rate_limit' =>
      'Muitas tentativas. Espere um pouco e tente de novo.',
    _ => 'Não foi possível continuar. Tente novamente.',
  };
}
