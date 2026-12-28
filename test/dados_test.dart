import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:entrega_app/services/dados.dart';
import 'package:entrega_app/services/servidor.dart';
import 'package:flutter_test/flutter_test.dart';

/// Servidor de mentira, com botão de desligar a internet.
class ServidorFalso implements Servidor {
  final Map<String, Map<String, Linha>> banco = {};
  final List<String> pedidos = [];
  bool semInternet = false;
  String? recusar;
  Completer<void>? segurarBusca;
  late void Function(Mudanca) avisar;
  late void Function() conectar;

  void _rede() {
    if (semInternet) throw const SocketException('sem internet');
  }

  void _regra() {
    if (recusar != null) throw GravacaoRecusada(recusar!);
  }

  Map<String, Linha> t(String tabela) => banco[tabela] ??= {};

  @override
  Future<List<Linha>> buscar(
    String tabela,
    String coluna,
    String valor, {
    DateTime? desde,
  }) async {
    _rede();
    pedidos.add('buscar $tabela${desde == null ? '' : ' desde'}');
    final linhas = t(tabela).values
        .where((l) => l[coluna] == valor)
        .where(
          (l) =>
              desde == null ||
              !DateTime.parse(l['atualizado_em'] as String).isBefore(desde),
        )
        .map((l) => {...l})
        .toList();
    await segurarBusca?.future;
    return linhas;
  }

  @override
  Future<void> criar(String tabela, Linha linha) async {
    _rede();
    _regra();
    pedidos.add('criar $tabela');
    t(tabela).putIfAbsent(linha['id'] as String, () => linha);
  }

  @override
  Future<Linha?> alterar(String tabela, String id, Linha dados) async {
    _rede();
    _regra();
    pedidos.add('alterar $tabela');
    if (!t(tabela).containsKey(id)) return null;
    return t(tabela)[id] = {...t(tabela)[id]!, ...dados};
  }

  @override
  Future<void> apagar(String tabela, String id) async {
    _rede();
    _regra();
    pedidos.add('apagar $tabela');
    t(tabela).remove(id);
  }

  @override
  Future<void> Function() ouvir(
    List<String> tabelas, {
    required void Function(Mudanca) aoMudar,
    required void Function() aoConectar,
  }) {
    avisar = aoMudar;
    conectar = aoConectar;
    return () async {};
  }
}

/// Espera acontecer, em vez de um tempo fixo que falha em máquina lenta.
Future<void> ate(bool Function() condicao) async {
  final limite = DateTime.now().add(const Duration(seconds: 15));
  while (!condicao() && DateTime.now().isBefore(limite)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory pasta;
  late ServidorFalso servidor;
  Dados? aberto;

  setUp(() async {
    pasta = await Directory.systemTemp.createTemp('dados_test');
    servidor = ServidorFalso();
  });
  tearDown(() async {
    await aberto?.fechar();
    aberto = null;
    await pasta.delete(recursive: true);
  });

  /// Fecha o app, se estava aberto, e abre de novo.
  Future<Dados> abrirApp({String? uid = 'ana'}) async {
    await aberto?.fechar();
    final dados = aberto = Dados(
      servidor,
      pasta,
      esperaConfirmacao: const Duration(seconds: 10),
      intervaloTentativas: const Duration(milliseconds: 50),
    );
    await dados.iniciar();
    await dados.abrir(uid);
    await pumpEventQueue(times: 50);
    return dados;
  }

  const lancamento = {'dia': '2026-12-24', 'anjun': 10, 'valorAnjun': 2.85};

  test('com internet, a gravação chega ao servidor em snake_case', () async {
    final dados = await abrirApp();
    final id = await dados.criar('lancamentos', lancamento);

    expect(servidor.t('lancamentos')[id], {
      'dia': '2026-12-24',
      'anjun': 10,
      'valor_anjun': 2.85,
      'id': id,
      'motorista_id': 'ana',
    });
    expect(dados.pendentes.value, 0);
  });

  test('sem internet aparece na tela, sobrevive ao fechamento do app e '
      'é enviada depois, sem duplicar', () async {
    servidor.semInternet = true;
    var dados = await abrirApp();
    final id = await dados.criar('lancamentos', lancamento);
    await dados.alterar('lancamentos', id, {'anjun': 12});

    expect((await dados.buscar('lancamentos')).single['anjun'], 12);
    expect(dados.pendentes.value, 2);

    dados = await abrirApp(); // app reaberto, ainda sem internet
    expect((await dados.buscar('lancamentos')).single['anjun'], 12);

    servidor.semInternet = false;
    await ate(() => dados.pendentes.value == 0);
    expect(dados.pendentes.value, 0);
    expect(servidor.t('lancamentos').length, 1);
    expect(servidor.t('lancamentos')[id]!['anjun'], 12);
    expect(
      jsonDecode(await File('${pasta.path}/fila.json').readAsString()),
      [],
    );
  });

  test('apagar sem internet some da tela e do servidor depois', () async {
    servidor.t('contas')['c1'] = {'id': 'c1', 'motorista_id': 'ana'};
    final dados = await abrirApp();
    servidor.semInternet = true;
    await dados.apagar('contas', 'c1');
    expect(await dados.buscar('contas'), isEmpty);
    expect(servidor.t('contas'), isNotEmpty);

    servidor.semInternet = false;
    await dados.enviarFila();
    expect(servidor.t('contas'), isEmpty);
  });

  test('recusa com a tela aberta mostra o erro e não fica na fila', () async {
    final dados = await abrirApp();
    servidor.recusar = 'valor inválido';

    await expectLater(
      dados.criar('lancamentos', lancamento),
      throwsA(isA<GravacaoRecusada>()),
    );
    expect(await dados.buscar('lancamentos'), isEmpty);
    expect(dados.recusadas.value, 0);
  });

  test('recusa de algo feito sem internet fica guardada, não trava a fila '
      'e pode ser tentada de novo', () async {
    final dados = await abrirApp();
    servidor.semInternet = true;
    await dados.criar('entregas', {'codigo': 'A'});

    servidor
      ..semInternet = false
      ..recusar = 'conta bloqueada';
    await dados.enviarFila();
    expect(dados.recusadas.value, 1);
    expect(dados.motivoRecusa, 'conta bloqueada');

    servidor.recusar = null;
    await dados.criar('entregas', {'codigo': 'B'});
    expect(servidor.t('entregas').values.single['codigo'], 'B');

    await dados.tentarRecusadasDeNovo();
    expect(servidor.t('entregas').length, 2);
    expect(dados.recusadas.value, 0);
  });

  test('cada motorista só vê e envia o que é dele', () async {
    servidor.semInternet = true;
    final dados = await abrirApp();
    await dados.criar('lancamentos', lancamento);

    await dados.abrir('beto');
    servidor.semInternet = false;
    await dados.enviarFila();
    expect(await dados.buscar('lancamentos'), isEmpty);
    expect(servidor.t('lancamentos'), isEmpty);

    servidor.avisar(
      const Mudanca('lancamentos', {'id': 'x', 'motorista_id': 'ana'}),
    );
    expect(await dados.buscar('lancamentos'), isEmpty);

    await dados.abrir('ana');
    await dados.enviarFila();
    expect(servidor.t('lancamentos').values.single['motorista_id'], 'ana');
  });

  test('busca que saiu antes da gravação não some com ela', () async {
    final dados = await abrirApp();
    servidor.segurarBusca = Completer();
    final busca = dados.atualizar('lancamentos');
    await dados.criar('lancamentos', lancamento);
    servidor.segurarBusca!.complete();
    await busca;
    expect((await dados.buscar('lancamentos')).length, 1);
  });

  test(
    'tempo real atualiza e apaga; reabrir sem internet mostra a cópia',
    () async {
      servidor.t('lancamentos')['l1'] = {
        'id': 'l1',
        'motorista_id': 'ana',
        'anjun': 5,
      };
      var dados = await abrirApp();
      final vistos = <int>[];
      final escuta = dados
          .ouvir('lancamentos')
          .listen((l) => vistos.add(l.length));

      servidor.avisar(
        const Mudanca('lancamentos', {'id': 'l2', 'motorista_id': 'ana'}),
      );
      servidor.avisar(const Mudanca('lancamentos', {'id': 'l1'}, apagou: true));
      await pumpEventQueue();
      expect(vistos.last, 1);
      await escuta.cancel();

      servidor.semInternet = true;
      dados = await abrirApp();
      expect((await dados.buscar('lancamentos')).single['id'], 'l2');
    },
  );

  test('entregas: depois da carga completa, busca só o que mudou', () async {
    servidor.t('entregas')['e1'] = {
      'id': 'e1',
      'motorista_id': 'ana',
      'atualizado_em': '2026-12-24T10:00:00+00:00',
    };
    await abrirApp();
    await aberto!.fechar();
    servidor.pedidos.clear();

    final dados = await abrirApp();
    expect(servidor.pedidos, contains('buscar entregas desde'));
    expect((await dados.buscar('entregas')).length, 1);
  });

  test(
    'sem cópia e sem internet, a tela não fica esperando pra sempre',
    () async {
      servidor.semInternet = true;
      final dados = await abrirApp(uid: null);
      final primeira = dados.ouvirConfiguracao().first;
      await dados.atualizar('configuracoes');
      expect(await primeira, isNull);
    },
  );

  test('só erro do banco conta como recusa', () {
    for (final c in ['42501', '23514', '22P02', 'PGRST204']) {
      expect(ServidorSupabase.ehRecusa(c), isTrue, reason: c);
    }
    for (final c in [null, '503', 'PGRST301', 'PGRST002', '57014', '40001']) {
      expect(ServidorSupabase.ehRecusa(c), isFalse, reason: '$c');
    }
  });
}
