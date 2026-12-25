import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Endereço e chave pública do projeto no Supabase. Essa chave é feita pra
/// ficar dentro do app: quem protege os dados são as regras do banco.
const String supabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://tjkvqyuuauzdwtacwbnz.supabase.co',
);
const String supabaseChave = String.fromEnvironment(
  'SUPABASE_KEY',
  defaultValue: 'sb_publishable_w02bFsAV7EqbLBPIDXsISg_qV3HP9cE',
);

typedef Linha = Map<String, dynamic>;

/// O servidor respondeu e não aceitou a gravação (sem permissão, valor
/// inválido...). Tentar de novo igual não resolve — diferente de falta de
/// internet, em que a gravação fica na fila.
class GravacaoRecusada implements Exception {
  final String mensagem;
  const GravacaoRecusada(this.mensagem);

  @override
  String toString() => mensagem;
}

/// Mudança avisada pelo servidor em tempo real.
class Mudanca {
  final String tabela;
  final Linha linha;
  final bool apagou;
  const Mudanca(this.tabela, this.linha, {this.apagou = false});
}

/// O que a camada de dados precisa do servidor. Separado pra testar a fila
/// sem internet.
abstract class Servidor {
  /// Linhas em que [coluna] = [valor]; com [desde], só as alteradas a partir
  /// dessa data (só tabelas com atualizado_em).
  Future<List<Linha>> buscar(
    String tabela,
    String coluna,
    String valor, {
    DateTime? desde,
  });

  /// Repetir com o mesmo id não duplica.
  Future<void> criar(String tabela, Linha linha);

  /// Devolve a linha alterada ou `null` se ela não existe mais.
  Future<Linha?> alterar(String tabela, String id, Linha dados);
  Future<void> apagar(String tabela, String id);

  /// [aoConectar] roda a cada conexão ou reconexão.
  Future<void> Function() ouvir(
    List<String> tabelas, {
    required void Function(Mudanca) aoMudar,
    required void Function() aoConectar,
  });
}

class ServidorSupabase implements Servidor {
  final SupabaseClient _cliente;
  ServidorSupabase(this._cliente);

  static const int _pagina = 1000; // máximo por consulta no Supabase
  static const Duration _limite = Duration(seconds: 20);

  static String _chave(String tabela) =>
      tabela == 'configuracoes' ? 'chave' : 'id';

  @override
  Future<List<Linha>> buscar(
    String tabela,
    String coluna,
    String valor, {
    DateTime? desde,
  }) async {
    final linhas = <Linha>[];

    while (true) {
      var consulta = _cliente.from(tabela).select().eq(coluna, valor);
      if (desde != null) {
        consulta = consulta.gte(
          'atualizado_em',
          desde.toUtc().toIso8601String(),
        );
      }

      final pagina = await consulta
          .order(_chave(tabela), ascending: true)
          .range(linhas.length, linhas.length + _pagina - 1)
          .timeout(_limite);

      linhas.addAll(pagina);
      if (pagina.length < _pagina) return linhas;
    }
  }

  @override
  Future<void> criar(String tabela, Linha linha) => _gravar(
    () => _cliente
        .from(tabela)
        .upsert(linha, onConflict: 'id', ignoreDuplicates: true)
        .timeout(_limite),
  );

  @override
  Future<Linha?> alterar(String tabela, String id, Linha dados) =>
      _gravar(() async {
        final linhas = await _cliente
            .from(tabela)
            .update(dados)
            .eq('id', id)
            .select()
            .timeout(_limite);
        return linhas.firstOrNull;
      });

  @override
  Future<void> apagar(String tabela, String id) => _gravar(
    () => _cliente.from(tabela).delete().eq('id', id).timeout(_limite),
  );

  Future<T> _gravar<T>(Future<T> Function() acao) async {
    // Sem login, o banco recusaria por falta de permissão. Não é recusa de
    // verdade: a gravação espera o motorista entrar de novo.
    if (_cliente.auth.currentSession == null) {
      throw StateError('Sem login');
    }

    try {
      return await acao();
    } on PostgrestException catch (e) {
      if (ehRecusa(e.code)) throw GravacaoRecusada(e.message);
      rethrow;
    }
  }

  /// Códigos em que o banco entendeu o pedido e disse não. Queda de rede,
  /// servidor fora do ar (5xx) e login vencido (PGRST3xx) não entram: esses
  /// passam, e a gravação espera na fila.
  static bool ehRecusa(String? codigo) =>
      codigo != null &&
      RegExp(r'^((22|23|42|P0)[0-9A-Z]{3}|PGRST[12]\d\d)$').hasMatch(codigo);

  @override
  Future<void> Function() ouvir(
    List<String> tabelas, {
    required void Function(Mudanca) aoMudar,
    required void Function() aoConectar,
  }) {
    var canal = _cliente.channel(
      'app-${DateTime.now().microsecondsSinceEpoch}',
    );

    for (final tabela in tabelas) {
      canal = canal.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: tabela,
        callback: (p) {
          final apagou = p.eventType == PostgresChangeEvent.delete;
          aoMudar(
            Mudanca(tabela, apagou ? p.oldRecord : p.newRecord, apagou: apagou),
          );
        },
      );
    }

    canal.subscribe((estado, _) {
      if (estado == RealtimeSubscribeStatus.subscribed) aoConectar();
    });

    return () async {
      await _cliente.removeChannel(canal);
    };
  }
}
