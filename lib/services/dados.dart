import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'servidor.dart';

/// Uma gravação feita no celular que ainda não foi confirmada pelo servidor.
class _Gravacao {
  final String uid;
  final String tabela;
  final String acao; // criar | alterar | apagar
  final String id;
  final Linha dados;
  String? erro; // preenchido quando o servidor recusou

  /// Completa quando o servidor responde, aceitando ou recusando.
  final Completer<void> resolvida = Completer<void>();

  _Gravacao(this.uid, this.tabela, this.acao, this.id, this.dados, {this.erro});

  factory _Gravacao.deJson(Linha j) => _Gravacao(
    j['uid'] as String,
    j['tabela'] as String,
    j['acao'] as String,
    j['id'] as String,
    Linha.from(j['dados'] as Map),
    erro: j['erro'] as String?,
  );

  Linha paraJson() => {
    'uid': uid,
    'tabela': tabela,
    'acao': acao,
    'id': id,
    'dados': dados,
    if (erro != null) 'erro': erro,
  };
}

/// Dados do motorista logado, com cópia no celular.
///
/// Leitura: as telas veem na hora o que está guardado no aparelho e recebem
/// as novidades do servidor quando chegam.
///
/// Gravação: vai primeiro pra uma fila em arquivo e já aparece na tela. Se
/// houver internet, é enviada em seguida; se não, espera na fila — mesmo que
/// o app seja fechado — e sai sozinha quando a conexão voltar.
class Dados {
  final Servidor _servidor;
  final Directory _pasta;

  /// Quanto as telas esperam a confirmação do servidor antes de seguir com a
  /// gravação só na fila.
  final Duration esperaConfirmacao;
  final Duration intervaloTentativas;

  Dados(
    this._servidor,
    this._pasta, {
    this.esperaConfirmacao = const Duration(seconds: 5),
    this.intervaloTentativas = const Duration(seconds: 20),
  });

  static late Dados instance;

  /// Coluna que diz de quem é a linha, por tabela.
  static const Map<String, String> _donos = {
    'motoristas': 'id',
    'entregas': 'motoristaId',
    'lancamentos': 'motoristaId',
    'pagamentos': 'motoristaId',
    'contas': 'motoristaId',
  };

  String? _uid;
  Map<String, Map<String, Linha>> _guardado = {};
  final Set<String> _carregadas = {};
  final Map<String, DateTime> _cargaCompleta = {};
  final Map<String, Future<bool>> _atualizando = {};

  /// O que mudou enquanto uma busca estava em andamento: a resposta pode ter
  /// saído do servidor antes da mudança, então ela é aplicada de novo.
  final Map<String, List<void Function(Map<String, Linha>)>> _durante = {};
  final StreamController<String> _avisos = StreamController.broadcast();

  List<_Gravacao> _fila = [];
  bool _enviando = false;
  Timer? _novaTentativa;
  Future<void> Function()? _pararDeOuvir;

  /// Gravações do motorista logado que o servidor não aceitou. Ficam
  /// guardadas até alguém tentar de novo ou descartar.
  final ValueNotifier<int> recusadas = ValueNotifier(0);

  /// Gravações do motorista logado esperando internet.
  final ValueNotifier<int> pendentes = ValueNotifier(0);

  // ───── Abertura ─────

  Future<void> iniciar() async {
    await _pasta.create(recursive: true);
    _fila = await _lerFila();
    await _abrirCopia('configuracoes');
  }

  /// Passa a mostrar os dados do motorista [uid] (`null` = ninguém logado).
  Future<void> abrir(String? uid) async {
    if (uid == _uid && _pararDeOuvir != null) return;

    await _pararDeOuvir?.call();
    _pararDeOuvir = null;
    _uid = uid;

    final config = _guardado['configuracoes'];
    _guardado = {'configuracoes': ?config};
    _carregadas.removeWhere((t) => t != 'configuracoes');
    _cargaCompleta.clear();
    _atualizando.clear();
    _durante.clear();

    if (uid != null) {
      await Future.wait(_donos.keys.map(_abrirCopia));
    }
    _contar();

    final tabelas = ['configuracoes', if (uid != null) ..._donos.keys];
    _pararDeOuvir = _servidor.ouvir(
      tabelas,
      aoMudar: _receber,
      // Ao conectar ou reconectar: envia o que ficou na fila e busca o que
      // mudou enquanto estava sem internet.
      aoConectar: () {
        unawaited(enviarFila());
        for (final t in tabelas) {
          unawaited(atualizar(t));
        }
      },
    );

    // Não depende do tempo real conectar.
    for (final t in tabelas) {
      unawaited(atualizar(t));
    }
    unawaited(enviarFila());
  }

  bool _fechado = false;

  /// Para tudo e espera a última escrita terminar. O app não precisa (vive
  /// até ser fechado); os testes sim.
  Future<void> fechar() async {
    await _pararDeOuvir?.call();
    // Termina o que já estava na fila de escrita antes de recusar novas.
    Future<void> ultima;
    do {
      ultima = _gravacaoArquivo;
      await ultima;
    } while (!identical(ultima, _gravacaoArquivo));
    _fechado = true;
    _novaTentativa?.cancel();
  }

  // ───── Leitura ─────

  /// Lista completa agora (se já houver cópia) e a cada mudança.
  Stream<List<Linha>> ouvir(String tabela) => Stream.multi((saida) {
    if (_carregadas.contains(tabela)) saida.add(_visiveis(tabela));
    final assinatura = _avisos.stream
        .where((t) => t == tabela)
        .listen((_) => saida.add(_visiveis(tabela)));
    saida.onCancel = assinatura.cancel;
  });

  Stream<Linha?> ouvirPerfil() => ouvir('motoristas').map(_primeira);

  Stream<Linha?> ouvirConfiguracao() =>
      ouvir('configuracoes').map((l) => _primeira(l)?['dados'] as Linha?);

  /// O que está no celular. Se ainda não há cópia, espera a primeira carga.
  Future<List<Linha>> buscar(String tabela) async {
    if (!_carregadas.contains(tabela)) await atualizar(tabela);
    return _visiveis(tabela);
  }

  /// Tenta trazer do servidor primeiro; sem internet, usa a cópia.
  Future<Linha?> perfilAtual() async {
    await atualizar('motoristas');
    return _primeira(_visiveis('motoristas'));
  }

  Future<Linha?> configuracaoAtual() async {
    await atualizar('configuracoes');
    return _primeira(_visiveis('configuracoes'))?['dados'] as Linha?;
  }

  static Linha? _primeira(List<Linha> lista) =>
      lista.isEmpty ? null : lista.first;

  /// Cópia do servidor com as gravações da fila aplicadas por cima.
  List<Linha> _visiveis(String tabela) {
    final linhas = {...?_guardado[tabela]};

    for (final g in _fila) {
      if (g.uid != _uid || g.tabela != tabela || g.erro != null) continue;
      _aplicar(linhas, g);
    }
    return linhas.values.map((l) => {...l}).toList();
  }

  static void _aplicar(Map<String, Linha> linhas, _Gravacao g) {
    switch (g.acao) {
      case 'criar':
        linhas.putIfAbsent(g.id, () => g.dados);
      case 'alterar':
        final atual = linhas[g.id];
        if (atual != null) linhas[g.id] = {...atual, ...g.dados};
      case 'apagar':
        linhas.remove(g.id);
    }
  }

  /// Traz a tabela do servidor. Devolve `false` se não conseguiu.
  Future<bool> atualizar(
    String tabela, {
    Duration limite = const Duration(seconds: 8),
  }) {
    final busca = _atualizando[tabela] ??= _atualizar(tabela).whenComplete(() {
      _atualizando.remove(tabela);
    });
    // Sinal ruim: a tela segue com a cópia e a busca continua por trás.
    return busca.timeout(
      limite,
      onTimeout: () {
        if (!_carregadas.contains(tabela)) _avisar(tabela);
        return false;
      },
    );
  }

  Future<bool> _atualizar(String tabela) async {
    final uid = _uid;
    final configuracao = tabela == 'configuracoes';
    if (!configuracao && uid == null) return false;

    // Entregas é a tabela grande: depois da carga completa do dia, busca só
    // o que mudou.
    DateTime? desde;
    final completa = _cargaCompleta[tabela];
    if (tabela == 'entregas' &&
        completa != null &&
        DateTime.now().difference(completa) < const Duration(hours: 24)) {
      desde = _ultimaAlteracao(tabela)?.subtract(const Duration(minutes: 5));
    }

    final durante = _durante[tabela] = [];

    try {
      final linhas = await _servidor.buscar(
        tabela,
        configuracao ? 'chave' : paraSnake(_donos[tabela]!),
        configuracao ? 'app' : uid!,
        desde: desde,
      );
      if (uid != _uid) return false;

      final novas = {for (final l in linhas.map(lerLinha)) _idDe(tabela, l): l};
      _guardado[tabela] = desde == null
          ? novas
          : {...?_guardado[tabela], ...novas};
      for (final mudar in durante) {
        mudar(_guardado[tabela]!);
      }
      if (desde == null) _cargaCompleta[tabela] = DateTime.now();

      _carregadas.add(tabela);
      _avisar(tabela);
      await _guardarCopia(tabela);
      return true;
    } catch (e) {
      debugPrint('Sem atualizar $tabela: $e');
      // Sem cópia nenhuma, a tela para de esperar e mostra o que há na fila.
      if (uid == _uid && !_carregadas.contains(tabela)) _avisar(tabela);
      return false;
    } finally {
      if (identical(_durante[tabela], durante)) _durante.remove(tabela);
    }
  }

  DateTime? _ultimaAlteracao(String tabela) {
    DateTime? ultima;
    for (final l in _guardado[tabela]?.values ?? const <Linha>[]) {
      final d = data(l['atualizadoEm']);
      if (d != null && (ultima == null || d.isAfter(ultima))) ultima = d;
    }
    return ultima;
  }

  void _mudarCopia(String tabela, void Function(Map<String, Linha>) mudar) {
    mudar(_guardado[tabela] ??= {});
    _durante[tabela]?.add(mudar);
  }

  void _receber(Mudanca m) {
    final linha = lerLinha(m.linha);
    final id = _idDe(m.tabela, linha);

    if (m.apagou) {
      // O aviso de exclusão chega pra todo mundo e só traz o id.
      final tinha = _guardado[m.tabela]?.containsKey(id) ?? false;
      _mudarCopia(m.tabela, (linhas) => linhas.remove(id));
      if (!tinha) return;
    } else {
      // O admin recebe avisos de todos; aqui só interessam os dele.
      final dono = _donos[m.tabela];
      if (dono == null ? id != 'app' : linha[dono] != _uid) return;
      _mudarCopia(
        m.tabela,
        (linhas) => linhas[id] = {...?linhas[id], ...linha},
      );
    }

    // Sem a primeira carga, a lista mostraria só o que mudou.
    if (!_carregadas.contains(m.tabela)) return;
    _avisar(m.tabela);
    unawaited(_guardarCopia(m.tabela));
  }

  static String _idDe(String tabela, Linha l) =>
      '${l[tabela == 'configuracoes' ? 'chave' : 'id']}';

  void _avisar(String tabela) => _avisos.add(tabela);

  // ───── Gravação ─────

  /// Cria uma linha do motorista logado e devolve o id dela.
  Future<String> criar(String tabela, Linha dados) async {
    final uid = _exigirLogin();
    final id = novoId();
    await _gravar(
      _Gravacao(uid, tabela, 'criar', id, {
        ..._semDatas(dados),
        'id': id,
        'motoristaId': uid,
      }),
    );
    return id;
  }

  Future<void> alterar(String tabela, String id, Linha dados) => _gravar(
    _Gravacao(_exigirLogin(), tabela, 'alterar', id, _semDatas(dados)),
  );

  Future<void> alterarPerfil(Linha dados) =>
      alterar('motoristas', _exigirLogin(), dados);

  Future<void> apagar(String tabela, String id) =>
      _gravar(_Gravacao(_exigirLogin(), tabela, 'apagar', id, const {}));

  String _exigirLogin() =>
      _uid ?? (throw const GravacaoRecusada('Faça login novamente.'));

  /// Volta quando o servidor confirmar ou, sem internet, assim que estiver
  /// guardada no celular. Só dá erro se o servidor recusar.
  Future<void> _gravar(_Gravacao g) async {
    _fila.add(g);
    try {
      await _guardarFila();
    } catch (_) {
      _fila.remove(g);
      rethrow;
    }
    _contar();
    _avisar(g.tabela);

    // O envio acaba na primeira falha de conexão, então sem internet a tela
    // não fica esperando à toa.
    await Future.any([
      g.resolvida.future,
      enviarFila(),
    ]).timeout(esperaConfirmacao, onTimeout: () {});

    final erro = g.erro;
    if (erro != null) {
      // Quem gravou ainda está na tela: vê o erro e corrige ali mesmo, então
      // não precisa ficar guardada como recusada.
      _fila.remove(g);
      _contar();
      _avisar(g.tabela);
      await _guardarFila();
      throw GravacaoRecusada(erro);
    }
  }

  Completer<void>? _fimDoEnvio;

  /// Envia a fila na ordem em que foi feita. Para na primeira falha de
  /// conexão, pra não gravar fora de ordem, e tenta de novo depois.
  Future<void> enviarFila() async {
    if (_fechado) return;
    if (_enviando) return _fimDoEnvio!.future;
    _enviando = true;
    final fim = _fimDoEnvio = Completer<void>();
    _novaTentativa?.cancel();

    try {
      while (true) {
        final g = _fila
            .where((g) => g.uid == _uid && g.erro == null)
            .firstOrNull;
        if (g == null) break;

        try {
          final confirmada = await _enviar(g);
          _fila.remove(g);
          _confirmar(g, confirmada);
          await _guardarCopia(g.tabela);
          await _guardarFila();
        } on GravacaoRecusada catch (e) {
          // Fica guardada como recusada, a não ser que quem gravou ainda
          // esteja na tela (ver _gravar).
          g.erro = e.mensagem;
          await _guardarFila();
        }
        if (!g.resolvida.isCompleted) g.resolvida.complete();
        _contar();
        _avisar(g.tabela);
      }
    } catch (e) {
      debugPrint('Fila esperando conexão: $e');
      if (!_fechado) _novaTentativa = Timer(intervaloTentativas, enviarFila);
    } finally {
      _enviando = false;
      fim.complete();
    }
  }

  Future<Linha?> _enviar(_Gravacao g) async {
    switch (g.acao) {
      case 'criar':
        await _servidor.criar(g.tabela, escreverLinha(g.dados));
        return g.dados;
      case 'alterar':
        final linha = await _servidor.alterar(
          g.tabela,
          g.id,
          escreverLinha(g.dados),
        );
        // Apagada em outro lugar enquanto isso: a exclusão vale.
        return linha == null ? null : lerLinha(linha);
      default:
        await _servidor.apagar(g.tabela, g.id);
        return null;
    }
  }

  void _confirmar(_Gravacao g, Linha? linha) {
    if (g.uid != _uid) return;
    _mudarCopia(g.tabela, (linhas) {
      if (linha == null) {
        linhas.remove(g.id);
      } else {
        linhas[g.id] = {...linha, if (g.acao == 'criar') ...?linhas[g.id]};
      }
    });
  }

  Iterable<_Gravacao> get _minhasRecusadas =>
      _fila.where((g) => g.uid == _uid && g.erro != null);

  /// Primeiro motivo de recusa, pra mostrar ao motorista.
  String? get motivoRecusa => _minhasRecusadas.firstOrNull?.erro;

  Future<void> tentarRecusadasDeNovo() async {
    for (final g in _minhasRecusadas) {
      g.erro = null;
    }
    _contar();
    await enviarFila();
  }

  Future<void> descartarRecusadas() async {
    _fila.removeWhere((g) => g.uid == _uid && g.erro != null);
    _contar();
    await _guardarFila();
  }

  void _contar() {
    final minhas = _fila.where((g) => g.uid == _uid);
    recusadas.value = minhas.where((g) => g.erro != null).length;
    pendentes.value = minhas.where((g) => g.erro == null).length;
  }

  // ───── Arquivos ─────

  File _arquivo(String nome) => File('${_pasta.path}/$nome.json');

  String _nomeCopia(String tabela) =>
      tabela == 'configuracoes' ? tabela : '${_uid}_$tabela';

  Future<void> _gravacaoArquivo = Future.value();

  /// Escreve num arquivo ao lado e troca no fim: se o celular desligar no
  /// meio, o arquivo anterior continua inteiro. Um por vez, em ordem.
  Future<void> _escrever(String nome, Object Function() conteudo) {
    final proxima = _gravacaoArquivo.then((_) async {
      if (_fechado) return;
      final novo = File('${_arquivo(nome).path}.novo');
      await novo.writeAsString(jsonEncode(conteudo()), flush: true);
      await novo.rename(_arquivo(nome).path);
    });
    _gravacaoArquivo = proxima.catchError((_) {});
    return proxima;
  }

  Future<void> _guardarFila() =>
      _escrever('fila', () => _fila.map((g) => g.paraJson()).toList());

  Future<void> _guardarCopia(String tabela) async {
    if (!_carregadas.contains(tabela)) return;
    final copia = {
      'completa': _cargaCompleta[tabela]?.toIso8601String(),
      'linhas': [...?_guardado[tabela]?.values],
    };
    try {
      await _escrever(_nomeCopia(tabela), () => copia);
    } catch (e) {
      debugPrint('Sem guardar a cópia de $tabela: $e');
    }
  }

  Future<List<_Gravacao>> _lerFila() async {
    final arquivo = _arquivo('fila');
    if (!await arquivo.exists()) return [];
    try {
      final lista = jsonDecode(await arquivo.readAsString()) as List;
      return lista.map((j) => _Gravacao.deJson(Linha.from(j as Map))).toList();
    } catch (_) {
      // Não joga fora: guarda pra dar pra recuperar à mão.
      await arquivo.rename(
        '${arquivo.path}.ruim-${DateTime.now().millisecondsSinceEpoch}',
      );
      return [];
    }
  }

  Future<void> _abrirCopia(String tabela) async {
    try {
      final arquivo = _arquivo(_nomeCopia(tabela));
      if (!await arquivo.exists()) return;
      final copia = jsonDecode(await arquivo.readAsString()) as Linha;
      _guardado[tabela] = {
        for (final l in copia['linhas'] as List) _idDe(tabela, l as Linha): l,
      };
      final completa = data(copia['completa']);
      if (completa != null) _cargaCompleta[tabela] = completa;
      _carregadas.add(tabela);
      _avisar(tabela);
    } catch (_) {
      // Cópia estragada: o servidor manda de novo.
    }
  }

  // ───── Conversão ─────
  // As telas usam camelCase; o banco usa snake_case. As datas ficam em texto
  // (ISO, em UTC) dentro das linhas — use Dados.data() pra ler.

  /// Data de um campo, já no horário do celular.
  static DateTime? data(dynamic valor) =>
      valor is String ? DateTime.tryParse(valor)?.toLocal() : null;

  static String paraSnake(String s) =>
      s.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');

  static String _paraCamel(String s) =>
      s.replaceAllMapped(RegExp('_([a-z])'), (m) => m[1]!.toUpperCase());

  static Linha lerLinha(Linha l) =>
      l.map((coluna, valor) => MapEntry(_paraCamel(coluna), valor));

  static Linha escreverLinha(Linha l) =>
      l.map((campo, valor) => MapEntry(paraSnake(campo), valor));

  static Linha _semDatas(Linha l) => l.map(
    (campo, valor) => MapEntry(
      campo,
      valor is DateTime ? valor.toUtc().toIso8601String() : valor,
    ),
  );

  static final Random _sorteio = Random.secure();

  /// UUID v4.
  static String novoId() {
    final b = List.generate(16, (_) => _sorteio.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }
}
