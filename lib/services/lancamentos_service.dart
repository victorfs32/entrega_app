import 'package:intl/intl.dart';

import 'dados.dart';

/// Lançamento diário feito à mão pelo motorista: quantos pacotes entregou
/// em cada empresa naquele dia. É a fonte dos números de ganho do app —
/// as baixas bipadas (fotos/comprovante) são um registro à parte e não
/// entram nessa conta, pra não contar o mesmo pacote duas vezes.
///
/// Os valores por pacote ficam gravados no próprio lançamento (e não só no
/// perfil), então mudar o valor depois não reescreve o ganho de dias já
/// lançados.
class Lancamento {
  /// Id do documento — um dia pode ter vários lançamentos (ex.: rota da
  /// manhã e da tarde), então o dia sozinho não identifica o lançamento.
  final String id;
  final DateTime dia;
  final int anjun;
  final int imile;
  final double valorAnjun;
  final double valorImile;

  /// Rota do lançamento (ex.: Eusébio, Aquiraz), quando informada.
  final String? rota;

  const Lancamento({
    this.rota,
    this.id = '',
    required this.dia,
    required this.anjun,
    required this.imile,
    required this.valorAnjun,
    required this.valorImile,
  });

  int get totalPacotes => anjun + imile;

  double get ganho => anjun * valorAnjun + imile * valorImile;

  factory Lancamento.fromMap(Map<String, dynamic> dados, {String id = ''}) {
    final diaTexto = (dados['dia'] ?? '').toString();
    final dia =
        DateTime.tryParse(diaTexto) ?? DateTime.now();

    double numero(dynamic valor, double padrao) {
      return valor is num ? valor.toDouble() : padrao;
    }

    return Lancamento(
      id: id,
      dia: DateTime(dia.year, dia.month, dia.day),
      anjun: (dados['anjun'] as num?)?.toInt() ?? 0,
      imile: (dados['imile'] as num?)?.toInt() ?? 0,
      valorAnjun: numero(dados['valorAnjun'], 0),
      valorImile: numero(dados['valorImile'], 0),
      rota: (dados['rota'] as String?)?.isEmpty == true
          ? null
          : dados['rota'] as String?,
    );
  }
}

/// Rotas do motorista e o valor normal pago por pacote em cada uma. Escolher
/// a rota num lançamento já preenche o valor por pacote (dá pra ajustar
/// depois). Mesma tabela do dashboard (dashboard-entregas/src/utils/rotas.js).
const Map<String, double> valoresPorRota = {'Eusébio': 2.80, 'Aquiraz': 3.20};

/// Período de incentivo: dentro dele (datas inclusivas) o valor da rota muda.
class IncentivoRota {
  final DateTime inicio;
  final DateTime fim;
  final Map<String, double> valores;

  const IncentivoRota({
    required this.inicio,
    required this.fim,
    required this.valores,
  });
}

final List<IncentivoRota> incentivosRota = [
  // 2ª quinzena de novembro + as duas quinzenas de dezembro de 2026.
  IncentivoRota(
    inicio: DateTime(2026, 11, 16),
    fim: DateTime(2026, 12, 31),
    valores: const {'Eusébio': 2.85, 'Aquiraz': 3.25},
  ),
];

/// Valor por pacote da [rota] no [dia] — o de incentivo, se o dia cair num
/// período de incentivo, senão o normal. `null` se a rota não existe.
double? valorDaRota(String rota, DateTime dia) {
  final normal = valoresPorRota[rota];
  if (normal == null) return null;

  final d = DateTime(dia.year, dia.month, dia.day);
  for (final incentivo in incentivosRota) {
    if (!d.isBefore(incentivo.inicio) && !d.isAfter(incentivo.fim)) {
      return incentivo.valores[rota] ?? normal;
    }
  }
  return normal;
}

class LancamentosService {
  LancamentosService._();

  static final DateFormat _formatoDia = DateFormat('yyyy-MM-dd');

  static String chaveDoDia(DateTime dia) => _formatoDia.format(dia);

  /// Todos os lançamentos do motorista logado, do mais recente pro mais
  /// antigo. Poucos por dia, então a lista cresce devagar — dá pra ouvir
  /// tudo de uma vez.
  static Stream<List<Lancamento>> ouvir() =>
      Dados.instance.ouvir('lancamentos').map((linhas) {
        return linhas
            .map((l) => Lancamento.fromMap(l, id: l['id'] as String))
            .toList()
          ..sort((a, b) => b.dia.compareTo(a.dia));
      });

  /// Meta de ganho por quinzena, guardada no perfil do motorista (assim o
  /// dashboard enxerga a mesma meta). `null` quando não foi definida.
  static Stream<double?> ouvirMeta() =>
      Dados.instance.ouvirPerfil().map((perfil) {
        final meta = (perfil?['metaQuinzena'] as num?)?.toDouble();
        return meta != null && meta > 0 ? meta : null;
      });

  /// Define a meta da quinzena; `null` (ou 0) remove.
  static Future<void> definirMeta(double? meta) => Dados.instance.alterarPerfil(
    {'metaQuinzena': meta != null && meta > 0 ? meta : null},
  );

  /// Cria um lançamento novo ([id] nulo) ou corrige um existente. Um mesmo
  /// dia pode ter quantos lançamentos o motorista quiser; o ganho do dia é a
  /// soma deles.
  static Future<void> salvar({
    String? id,
    required DateTime dia,
    required int anjun,
    required int imile,
    required double valorAnjun,
    required double valorImile,
    String? rota,
  }) async {
    final dados = {
      'dia': chaveDoDia(dia),
      'anjun': anjun,
      'imile': imile,
      'valorAnjun': valorAnjun,
      'valorImile': valorImile,
      'rota': rota,
    };

    if (id == null || id.isEmpty) {
      await Dados.instance.criar('lancamentos', dados);
    } else {
      await Dados.instance.alterar('lancamentos', id, dados);
    }
  }

  static Future<void> apagar(String id) async {
    if (id.isEmpty) return;
    await Dados.instance.apagar('lancamentos', id);
  }

  /// Soma dos lançamentos cujo dia cai em [inicio]..[fim] (inclusive).
  static ResumoLancamentos somar(
    List<Lancamento> lancamentos, {
    DateTime? inicio,
    DateTime? fim,
  }) {
    var anjun = 0;
    var imile = 0;
    var ganho = 0.0;

    for (final l in lancamentos) {
      if (inicio != null && l.dia.isBefore(inicio)) continue;
      if (fim != null && l.dia.isAfter(fim)) continue;

      anjun += l.anjun;
      imile += l.imile;
      ganho += l.ganho;
    }

    return ResumoLancamentos(anjun: anjun, imile: imile, ganho: ganho);
  }
}

class ResumoLancamentos {
  final int anjun;
  final int imile;
  final double ganho;

  const ResumoLancamentos({
    required this.anjun,
    required this.imile,
    required this.ganho,
  });

  int get totalPacotes => anjun + imile;
}
