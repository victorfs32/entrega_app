import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'services/contas_service.dart';
import 'services/lancamentos_service.dart';
import 'utils/quinzena.dart' as quinzena;

/// Contas do mês: o que entra (ganho das entregas + outras rendas) menos as
/// contas a pagar, pra ver quanto sobra ou falta no mês.
class ContasDoMesPage extends StatefulWidget {
  const ContasDoMesPage({super.key});

  @override
  State<ContasDoMesPage> createState() => _ContasDoMesPageState();
}

const _chaveContarEntregas = 'contas_contar_ganho_entregas';

/// Aceita "1.234,56", "1234,56", "1234.56" e "1.100".
double? lerValorEmReais(String texto) {
  var s = texto.replaceAll(RegExp(r'[R$\s]'), '');
  if (s.contains(',') || RegExp(r'^\d{1,3}(\.\d{3})+$').hasMatch(s)) {
    s = s.replaceAll('.', '').replaceAll(',', '.');
  }
  final v = double.tryParse(s);
  return v != null && v > 0 ? v : null;
}

final _brl = NumberFormat.currency(locale: 'pt_BR', symbol: r'R$');
String _dinheiro(double v) => _brl.format(v);

class _ContasDoMesPageState extends State<ContasDoMesPage> {
  // Streams criados uma vez só (um novo a cada build re-assinaria o
  // Firestore e piscaria a tela).
  final Stream<List<ContaMes>> _contas = ContasService.ouvir();
  final Stream<List<Lancamento>> _lancamentos = LancamentosService.ouvir();

  late DateTime _mes;
  bool _contarEntregas = true;

  @override
  void initState() {
    super.initState();
    final agora = DateTime.now();
    _mes = DateTime(agora.year, agora.month);
    SharedPreferences.getInstance().then((p) {
      final v = p.getBool(_chaveContarEntregas);
      if (v != null && mounted) setState(() => _contarEntregas = v);
    });
  }

  Future<void> _setContarEntregas(bool v) async {
    setState(() => _contarEntregas = v);
    final p = await SharedPreferences.getInstance();
    await p.setBool(_chaveContarEntregas, v);
  }

  String get _chaveMes => ContasService.chaveDoMes(_mes);

  // Nomes fixos: o app não carrega os dados de data do pt_BR
  // (initializeDateFormatting), então DateFormat('MMMM', 'pt_BR') quebraria.
  static const _meses = [
    'janeiro',
    'fevereiro',
    'março',
    'abril',
    'maio',
    'junho',
    'julho',
    'agosto',
    'setembro',
    'outubro',
    'novembro',
    'dezembro',
  ];

  String _soMes(DateTime m) => _meses[m.month - 1];

  String _nomeMes(DateTime m) {
    final t = _soMes(m);
    return '${t[0].toUpperCase()}${t.substring(1)} de ${m.year}';
  }

  void _mudarMes(int n) =>
      setState(() => _mes = DateTime(_mes.year, _mes.month + n));

  void _aviso(String texto, {SnackBarAction? acao}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(texto), action: acao));
  }

  Future<void> _abrirFormulario({
    ContaMes? conta,
    String tipo = 'saida',
  }) async {
    final resultado = await showModalBottomSheet<ContaMes>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _FormularioConta(
        conta: conta,
        tipoInicial: conta?.tipo ?? tipo,
        mes: conta?.mes ?? _chaveMes,
      ),
    );
    if (resultado == null) return;
    try {
      await ContasService.salvar(resultado);
      if (!mounted) return;
      _aviso(
        conta == null ? '${resultado.descricao} adicionado.' : 'Alterado.',
      );
    } catch (e) {
      if (mounted) _aviso('Não deu pra salvar: $e');
    }
  }

  Future<void> _apagar(ContaMes conta) async {
    try {
      await ContasService.apagar(conta.id);
      if (!mounted) return;
      _aviso(
        '${conta.descricao} apagado.',
        acao: SnackBarAction(
          label: 'Desfazer',
          onPressed: () => ContasService.salvar(conta),
        ),
      );
    } catch (e) {
      if (mounted) _aviso('Não deu pra apagar: $e');
    }
  }

  Future<void> _trazerFixas(List<ContaMes> faltam) async {
    for (final c in faltam) {
      await ContasService.salvar(
        c.copyWith(id: '', mes: _chaveMes, pago: false),
      );
    }
    if (!mounted) return;
    _aviso(
      faltam.length == 1
          ? '1 conta fixa trazida.'
          : '${faltam.length} contas fixas trazidas.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Contas do mês')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _abrirFormulario(),
        icon: const Icon(Icons.add),
        label: const Text('Nova conta'),
      ),
      body: StreamBuilder<List<Lancamento>>(
        stream: _lancamentos,
        builder: (context, lancSnap) {
          return StreamBuilder<List<ContaMes>>(
            stream: _contas,
            builder: (context, snap) {
              if (snap.hasError) {
                return _Mensagem(
                  icone: Icons.cloud_off,
                  texto: 'Não consegui abrir suas contas.\n${snap.error}',
                );
              }
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              return _conteudo(snap.data!, lancSnap.data ?? const []);
            },
          );
        },
      ),
    );
  }

  Widget _conteudo(List<ContaMes> todas, List<Lancamento> lancamentos) {
    final colors = Theme.of(context).colorScheme;
    final sem = context.semanticColors;
    final hoje = DateTime.now();
    final ehMesAtual = _mes.year == hoje.year && _mes.month == hoje.month;

    final doMes = todas.where((c) => c.mes == _chaveMes).toList();
    final saidas = doMes.where((c) => c.ehSaida).toList()
      ..sort((a, b) {
        if (a.pago != b.pago) return a.pago ? 1 : -1;
        return (a.dia ?? 99).compareTo(b.dia ?? 99);
      });
    final entradas = doMes.where((c) => c.tipo == 'entrada').toList()
      ..sort((a, b) => (a.dia ?? 99).compareTo(b.dia ?? 99));

    // O ganho das entregas é pago por quinzena: o mês conta as suas duas
    // (dia 1 a 15 e dia 16 ao fim), cada uma com o que já foi lançado.
    final confirmadas = {
      for (final c in doMes.where((c) => c.tipo == 'quinzena'))
        if (c.dia != null) c.dia!: c.valor,
    };
    final quinzenas = _quinzenasDoMes(lancamentos, confirmadas);
    final ganhoQuinzenas = quinzenas.fold<double>(0, (s, q) => s + q.ganho);
    final ganhoEntregas = _contarEntregas ? ganhoQuinzenas : 0.0;

    final entra =
        ganhoEntregas + entradas.fold<double>(0, (s, c) => s + c.valor);
    final contas = saidas.fold<double>(0, (s, c) => s + c.valor);
    final pago = saidas
        .where((c) => c.pago)
        .fold<double>(0, (s, c) => s + c.valor);
    final aPagar = contas - pago;
    final saldo = entra - contas;

    final atrasadas = ehMesAtual
        ? saidas
              .where((c) => !c.pago && c.dia != null && c.dia! < hoje.day)
              .toList()
        : <ContaMes>[];

    final porCategoria = <String, double>{};
    for (final c in saidas) {
      porCategoria[c.categoria] = (porCategoria[c.categoria] ?? 0) + c.valor;
    }
    final categorias = porCategoria.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final mesAnterior = DateTime(_mes.year, _mes.month - 1);
    final chaveAnterior = ContasService.chaveDoMes(mesAnterior);
    bool jaTem(ContaMes f) => doMes.any(
      (c) =>
          c.tipo == f.tipo &&
          c.descricao.toLowerCase() == f.descricao.toLowerCase(),
    );
    final fixasFaltando = todas
        .where((c) => c.mes == chaveAnterior && c.fixa && !jaTem(c))
        .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 104),
      children: [
        Row(
          children: [
            IconButton.outlined(
              tooltip: 'Mês anterior',
              onPressed: () => _mudarMes(-1),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text(
                _nomeMes(_mes),
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            IconButton.outlined(
              tooltip: 'Próximo mês',
              onPressed: () => _mudarMes(1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _CartaoSaldo(
          saldo: saldo,
          entra: entra,
          contas: contas,
          pago: pago,
          aPagar: aPagar,
          vazio: entra == 0 && contas == 0,
          nomeMes: _soMes(_mes),
          qtdPagas: saidas.where((c) => c.pago).length,
          qtdContas: saidas.length,
        ),
        if (atrasadas.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(
            color: sem.danger,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: sem.onDanger),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '${atrasadas.length == 1 ? '1 conta atrasada' : '${atrasadas.length} contas atrasadas'}: '
                      '${atrasadas.map((c) => c.descricao).join(', ')} '
                      '(${_dinheiro(atrasadas.fold<double>(0, (s, c) => s + c.valor))})',
                      style: TextStyle(
                        color: sem.onDanger,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (fixasFaltando.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${fixasFaltando.length == 1 ? '1 item fixo' : '${fixasFaltando.length} itens fixos'} '
                    'de ${_soMes(mesAnterior)} ainda não '
                    '${fixasFaltando.length == 1 ? 'está' : 'estão'} neste mês: '
                    '${fixasFaltando.map((c) => c.descricao).take(4).join(', ')}'
                    '${fixasFaltando.length > 4 ? '…' : ''}',
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: () => _trazerFixas(fixasFaltando),
                    icon: const Icon(Icons.content_copy),
                    label: Text('Trazer para ${_soMes(_mes)}'),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        _Titulo(
          'Contas a pagar',
          saidas.isEmpty ? null : '${_dinheiro(aPagar)} a pagar',
        ),
        if (saidas.isEmpty)
          const _Vazio(
            'Nenhuma conta neste mês',
            'Toque em "Nova conta": aluguel, luz, água, internet, cartão…',
          )
        else
          Card(
            child: Column(
              children: [
                for (final c in saidas)
                  _LinhaConta(
                    conta: c,
                    prazo: _prazo(c, ehMesAtual, hoje),
                    onPago: (v) => ContasService.marcarPago(c.id, v),
                    onEditar: () => _abrirFormulario(conta: c),
                    onApagar: () => _apagar(c),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        _Titulo('Entradas', entra == 0 ? null : _dinheiro(entra)),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                value: _contarEntregas,
                onChanged: _setContarEntregas,
                secondary: Icon(Icons.local_shipping, color: colors.primary),
                title: Text('Quinzenas de ${_soMes(_mes)}'),
                subtitle: Text(
                  '${_dinheiro(ganhoQuinzenas)} das entregas lançadas',
                ),
              ),
              for (final q in quinzenas)
                ListTile(
                  dense: true,
                  onTap: () => _confirmarQuinzena(q),
                  contentPadding: const EdgeInsets.only(left: 72, right: 4),
                  title: Text(q.nome),
                  subtitle: Text(
                    q.confirmado != null
                        ? 'Valor confirmado pelo chefe · '
                              'o app tinha calculado ${_dinheiro(q.calculado)}'
                        : '${q.pacotes} pacotes · '
                              '${q.jaCaiu ? 'caiu' : 'cai'} por volta de ${DateFormat('dd/MM').format(q.pagamento)}'
                              '${q.aberta ? ' · quinzena ainda aberta, o valor vai subir' : ''}'
                              ' · toque para pôr o valor do chefe',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (q.confirmado != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Icon(
                            Icons.verified,
                            size: 18,
                            color: context.semanticColors.success,
                          ),
                        ),
                      Text(
                        _dinheiro(q.ganho),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const Icon(Icons.edit_outlined, size: 18),
                    ],
                  ),
                ),
              for (final c in entradas) ...[
                const Divider(height: 1),
                _LinhaConta(
                  conta: c,
                  prazo: c.dia == null ? '' : 'dia ${c.dia}',
                  onEditar: () => _abrirFormulario(conta: c),
                  onApagar: () => _apagar(c),
                ),
              ],
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('Outra entrada de dinheiro'),
                onTap: () => _abrirFormulario(tipo: 'entrada'),
              ),
            ],
          ),
        ),
        if (categorias.isNotEmpty) ...[
          const SizedBox(height: 20),
          const _Titulo('Para onde vai o dinheiro', null),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  for (var i = 0; i < categorias.length; i++)
                    _BarraCategoria(
                      nome: categorias[i].key,
                      valor: categorias[i].value,
                      total: contas,
                      maior: categorias.first.value,
                      destaque: i == 0,
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        const _Titulo('Dicas para equilibrar', null),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final d in _dicas(
                  entra,
                  contas,
                  saldo,
                  porCategoria,
                  categorias,
                ))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.lightbulb_outline,
                          size: 20,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: Text(d)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// As duas quinzenas do mês selecionado, com o ganho lançado em cada uma
  /// e a data prevista do pagamento.
  List<_QuinzenaPaga> _quinzenasDoMes(
    List<Lancamento> lancamentos,
    Map<int, double> confirmadas,
  ) {
    final hoje = DateTime.now();
    final lista = <_QuinzenaPaga>[];
    for (final inicio in [
      DateTime(_mes.year, _mes.month, 1),
      DateTime(_mes.year, _mes.month, 16),
    ]) {
      final fim = quinzena.fimDaQuinzena(inicio);
      final pagamento = quinzena.previsaoPagamento(fim);
      final r = LancamentosService.somar(lancamentos, inicio: inicio, fim: fim);
      lista.add(
        _QuinzenaPaga(
          nome:
              '${inicio.day == 1 ? '1ª' : '2ª'} quinzena de ${_soMes(inicio)}',
          diaInicio: inicio.day,
          pacotes: r.totalPacotes,
          calculado: r.ganho,
          confirmado: confirmadas[inicio.day],
          pagamento: pagamento,
          jaCaiu: !pagamento.isAfter(DateTime(hoje.year, hoje.month, hoje.day)),
          aberta:
              !hoje.isAfter(fim.add(const Duration(days: 1))) &&
              !hoje.isBefore(inicio),
        ),
      );
    }
    return lista;
  }

  /// Anota (ou tira) o valor da quinzena que o chefe mandou no fechamento.
  Future<void> _confirmarQuinzena(_QuinzenaPaga q) async {
    final campo = TextEditingController(
      text: q.confirmado == null
          ? ''
          : q.confirmado!.toStringAsFixed(2).replaceAll('.', ','),
    );
    final acao = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(q.nome),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'O app calculou ${_dinheiro(q.calculado)} pelos '
              '${q.pacotes} pacotes lançados. Se o seu chefe passou outro '
              'valor, coloque aqui.',
            ),
            const SizedBox(height: 14),
            TextField(
              controller: campo,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Valor que o chefe passou',
                prefixText: r'R$ ',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          if (q.confirmado != null)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'desfazer'),
              child: const Text('Usar o calculado'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'salvar'),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    final texto = campo.text;
    campo.dispose();
    if (acao == null || !mounted) return;
    try {
      if (acao == 'desfazer') {
        await ContasService.desfazerQuinzena(_chaveMes, q.diaInicio);
        if (mounted) _aviso('Voltou a usar o valor calculado.');
        return;
      }
      final valor = lerValorEmReais(texto);
      if (valor == null) {
        _aviso('Valor inválido. Ex.: 1500 ou 1.500,00');
        return;
      }
      await ContasService.confirmarQuinzena(_chaveMes, q.diaInicio, valor);
      if (mounted) _aviso('${q.nome}: ${_dinheiro(valor)} confirmado.');
    } catch (e) {
      if (mounted) _aviso('Não deu pra salvar: $e');
    }
  }

  String _prazo(ContaMes c, bool ehMesAtual, DateTime hoje) {
    final dia = c.dia;
    if (dia == null) return '';
    if (c.pago || !ehMesAtual) return 'vence dia $dia';
    final d = dia - hoje.day;
    if (d < 0) return 'atrasada (dia $dia)';
    if (d == 0) return 'vence hoje';
    if (d <= 5) return 'vence em $d dia${d > 1 ? 's' : ''}';
    return 'vence dia $dia';
  }

  List<String> _dicas(
    double entra,
    double contas,
    double saldo,
    Map<String, double> porCategoria,
    List<MapEntry<String, double>> categorias,
  ) {
    final d = <String>[];
    if (entra == 0 && contas > 0) {
      d.add(
        'Anote o que entra no mês (ou ligue as quinzenas) para ver se as contas cabem.',
      );
    }
    if (saldo < 0) {
      d.add(
        'Faltam ${_dinheiro(-saldo)}. Comece pela maior categoria'
        '${categorias.isEmpty ? '' : ' (${categorias.first.key})'}: é onde um corte pequeno faz mais diferença.',
      );
    }
    final cartao = porCategoria['Cartão de crédito'] ?? 0;
    if (entra > 0 && cartao / entra > .3) {
      d.add(
        'O cartão passa de 30% do que entra. Evite parcelar compras novas até a fatura baixar.',
      );
    }
    if (entra > 0 && saldo >= 0 && saldo / entra < .1) {
      d.add(
        'Sobra menos de 10% do que entra. Qualquer imprevisto aperta: tente guardar um pouco assim que o pagamento da quinzena cair.',
      );
    }
    if (entra > 0 && saldo / entra >= .1) {
      d.add(
        'Boa! Sobram ${(saldo / entra * 100).round()}% do que entra. Separe uma parte para uma reserva de emergência (manutenção da moto, por exemplo).',
      );
    }
    final assinaturas = porCategoria['Assinaturas'] ?? 0;
    if (assinaturas > 0) {
      d.add(
        'Você gasta ${_dinheiro(assinaturas)} em assinaturas. Cancele as que não usou no último mês.',
      );
    }
    if (d.isEmpty) {
      d.add(
        'Uma regra simples: até 50% do que entra para o essencial (moradia, contas, comida), 30% para o resto e 20% para guardar ou quitar dívidas.',
      );
    }
    return d;
  }
}

class _QuinzenaPaga {
  final String nome;
  final int diaInicio;
  final int pacotes;

  /// Soma dos lançamentos da quinzena.
  final double calculado;

  /// Valor que o chefe passou no fechamento, quando o motorista anotou.
  final double? confirmado;

  double get ganho => confirmado ?? calculado;
  final DateTime pagamento;
  final bool jaCaiu;

  /// Ainda dentro da quinzena: os lançamentos dos próximos dias somam.
  final bool aberta;

  const _QuinzenaPaga({
    required this.nome,
    required this.diaInicio,
    required this.pacotes,
    required this.calculado,
    this.confirmado,
    required this.pagamento,
    required this.jaCaiu,
    required this.aberta,
  });
}

class _CartaoSaldo extends StatelessWidget {
  final double saldo, entra, contas, pago, aPagar;
  final bool vazio;
  final String nomeMes;
  final int qtdPagas, qtdContas;

  const _CartaoSaldo({
    required this.saldo,
    required this.entra,
    required this.contas,
    required this.pago,
    required this.aPagar,
    required this.vazio,
    required this.nomeMes,
    required this.qtdPagas,
    required this.qtdContas,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final sem = context.semanticColors;
    final negativo = saldo < 0;
    final total = entra > contas ? entra : contas;
    int flex(double v) => total <= 0 ? 0 : (v / total * 1000).round();
    final corSobra = sem.success;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              vazio
                  ? 'Saldo do mês'
                  : (negativo ? 'Falta no mês' : 'Sobra no mês'),
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                _dinheiro(saldo.abs()),
                style: Theme.of(context).textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: negativo ? sem.danger : (vazio ? null : corSobra),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              vazio
                  ? 'Anote suas contas e o que entra para ver quanto sobra.'
                  : negativo
                  ? 'As contas passam do que entra. Veja onde cortar lá embaixo.'
                  : 'É o que sobra depois de pagar todas as contas de $nomeMes.',
            ),
            if (!vazio) ...[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  height: 22,
                  child: Row(
                    children: [
                      if (flex(pago) > 0)
                        Expanded(
                          flex: flex(pago),
                          child: Container(color: colors.primary),
                        ),
                      if (flex(aPagar) > 0)
                        Expanded(
                          flex: flex(aPagar),
                          child: Container(
                            color: colors.primary.withValues(alpha: .35),
                          ),
                        ),
                      if (!negativo && flex(saldo) > 0)
                        Expanded(
                          flex: flex(saldo),
                          child: Container(color: corSobra),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  _Legenda(colors.primary, 'Já pago'),
                  _Legenda(colors.primary.withValues(alpha: .35), 'A pagar'),
                  if (!negativo) _Legenda(corSobra, 'Sobra'),
                ],
              ),
            ],
            const Divider(height: 28),
            Row(
              children: [
                _Numero('Entra', _dinheiro(entra), null),
                _Numero(
                  'Contas',
                  _dinheiro(contas),
                  entra > 0
                      ? '${(contas / entra * 100).round()}% do que entra'
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _Numero('Já pago', _dinheiro(pago), '$qtdPagas de $qtdContas'),
                _Numero('Falta pagar', _dinheiro(aPagar), null),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Legenda extends StatelessWidget {
  final Color cor;
  final String texto;
  const _Legenda(this.cor, this.texto);

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: cor,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      const SizedBox(width: 6),
      Text(texto, style: const TextStyle(fontSize: 13)),
    ],
  );
}

class _Numero extends StatelessWidget {
  final String rotulo, valor;
  final String? apoio;
  const _Numero(this.rotulo, this.valor, this.apoio);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            rotulo,
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              valor,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
          if (apoio != null)
            Text(
              apoio!,
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

class _Titulo extends StatelessWidget {
  final String texto;
  final String? apoio;
  const _Titulo(this.texto, this.apoio);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8, left: 4, right: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            texto,
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
        if (apoio != null)
          Text(
            apoio!,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    ),
  );
}

class _Vazio extends StatelessWidget {
  final String titulo, texto;
  const _Vazio(this.titulo, this.texto);

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(texto),
        ],
      ),
    ),
  );
}

class _Mensagem extends StatelessWidget {
  final IconData icone;
  final String texto;
  const _Mensagem({required this.icone, required this.texto});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icone, size: 48),
          const SizedBox(height: 12),
          Text(texto, textAlign: TextAlign.center),
        ],
      ),
    ),
  );
}

class _LinhaConta extends StatelessWidget {
  final ContaMes conta;
  final String prazo;
  final ValueChanged<bool>? onPago;
  final VoidCallback onEditar;
  final VoidCallback onApagar;

  const _LinhaConta({
    required this.conta,
    required this.prazo,
    this.onPago,
    required this.onEditar,
    required this.onApagar,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final sem = context.semanticColors;
    final alerta =
        prazo.startsWith('atrasada') ||
        prazo.startsWith('vence hoje') ||
        prazo.startsWith('vence em');
    final partes = [
      conta.categoria,
      if (conta.fixa) 'fixa',
      if (prazo.isNotEmpty) prazo,
    ];

    return ListTile(
      onTap: onEditar,
      contentPadding: const EdgeInsets.only(left: 8, right: 0),
      leading: onPago == null
          ? SizedBox(
              width: 48,
              child: Icon(Icons.add_circle_outline, color: sem.success),
            )
          : Checkbox(value: conta.pago, onChanged: (v) => onPago!(v ?? false)),
      title: Text(
        conta.descricao,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          decoration: conta.pago ? TextDecoration.lineThrough : null,
          color: conta.pago ? colors.onSurfaceVariant : null,
        ),
      ),
      subtitle: Text(
        partes.join(' · '),
        style: TextStyle(
          color: alerta ? sem.danger : null,
          fontWeight: alerta ? FontWeight.w600 : null,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _dinheiro(conta.valor),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          IconButton(
            tooltip: 'Apagar',
            onPressed: onApagar,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

class _BarraCategoria extends StatelessWidget {
  final String nome;
  final double valor, total, maior;
  final bool destaque;

  const _BarraCategoria({
    required this.nome,
    required this.valor,
    required this.total,
    required this.maior,
    required this.destaque,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cor = destaque ? context.semanticColors.warning : colors.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(nome)),
              Text(
                '${_dinheiro(valor)} · ${total > 0 ? (valor / total * 100).round() : 0}%',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: maior > 0 ? valor / maior : 0,
              minHeight: 10,
              color: cor,
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }
}

/// Formulário (bottom sheet) de nova conta / entrada, ou de edição.
/// Devolve a conta preenchida; quem chama é que salva.
class _FormularioConta extends StatefulWidget {
  final ContaMes? conta;
  final String tipoInicial;
  final String mes;

  const _FormularioConta({
    this.conta,
    required this.tipoInicial,
    required this.mes,
  });

  @override
  State<_FormularioConta> createState() => _FormularioContaState();
}

class _FormularioContaState extends State<_FormularioConta> {
  final _form = GlobalKey<FormState>();
  late String _tipo = widget.tipoInicial;
  late final _descricao = TextEditingController(text: widget.conta?.descricao);
  late final _valor = TextEditingController(
    text: widget.conta == null
        ? ''
        : widget.conta!.valor.toStringAsFixed(2).replaceAll('.', ','),
  );
  late int? _diaSel = widget.conta?.dia;
  late final _dia = TextEditingController(text: _textoDia(_diaSel));

  (int, int) get _anoMes {
    final p = widget.mes.split('-');
    return (int.parse(p[0]), int.parse(p[1]));
  }

  String _textoDia(int? dia) {
    if (dia == null) return '';
    final (_, mes) = _anoMes;
    return '${dia.toString().padLeft(2, '0')}/${mes.toString().padLeft(2, '0')}';
  }

  /// Calendário do mês da conta; guarda só o dia (a conta é mensal).
  Future<void> _escolherDia() async {
    FocusScope.of(context).unfocus();
    final (ano, mes) = _anoMes;
    final primeiro = DateTime(ano, mes);
    final ultimo = DateTime(ano, mes + 1, 0);
    final hoje = DateTime.now();
    final inicial = _diaSel != null
        ? DateTime(ano, mes, _diaSel!.clamp(1, ultimo.day))
        : (hoje.year == ano && hoje.month == mes ? hoje : primeiro);
    final data = await showDatePicker(
      context: context,
      initialDate: inicial,
      firstDate: primeiro,
      lastDate: ultimo,
      helpText: _tipo == 'saida'
          ? 'Dia do vencimento'
          : 'Dia que o dinheiro cai',
      cancelText: 'Cancelar',
      confirmText: 'OK',
    );
    if (data == null || !mounted) return;
    setState(() {
      _diaSel = data.day;
      _dia.text = _textoDia(data.day);
    });
  }

  late String _categoria = widget.conta?.categoria ?? _categorias.first;
  late bool _fixa = widget.conta?.fixa ?? true;

  List<String> get _categorias =>
      _tipo == 'saida' ? categoriasSaida : categoriasEntrada;

  @override
  void dispose() {
    _descricao.dispose();
    _valor.dispose();
    _dia.dispose();
    super.dispose();
  }

  static double? lerValor(String texto) => lerValorEmReais(texto);

  void _salvar() {
    if (!_form.currentState!.validate()) return;
    final dia = _diaSel;
    Navigator.pop(
      context,
      ContaMes(
        id: widget.conta?.id ?? '',
        mes: widget.mes,
        tipo: _tipo,
        descricao: _descricao.text.trim(),
        valor: lerValor(_valor.text)!,
        categoria: _categoria,
        dia: dia != null && dia >= 1 && dia <= 31 ? dia : null,
        fixa: _fixa,
        pago: _tipo == 'saida' && (widget.conta?.pago ?? false),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final saida = _tipo == 'saida';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.conta == null ? 'Nova' : 'Editar',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'saida',
                    label: Text('Conta a pagar'),
                    icon: Icon(Icons.receipt_long),
                  ),
                  ButtonSegment(
                    value: 'entrada',
                    label: Text('Entrada'),
                    icon: Icon(Icons.savings),
                  ),
                ],
                selected: {_tipo},
                onSelectionChanged: (s) => setState(() {
                  _tipo = s.first;
                  if (!_categorias.contains(_categoria)) {
                    _categoria = _categorias.first;
                  }
                }),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _descricao,
                textCapitalization: TextCapitalization.sentences,
                maxLength: 60,
                decoration: InputDecoration(
                  labelText: 'Descrição',
                  hintText: saida
                      ? 'Ex.: Aluguel, Luz, Cartão'
                      : 'Ex.: Bico, Auxílio',
                  border: const OutlineInputBorder(),
                ),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Escreva o nome da conta' : null,
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      controller: _valor,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Valor',
                        prefixText: r'R$ ',
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          lerValor(v ?? '') == null ? 'Valor inválido' : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _dia,
                      readOnly: true,
                      onTap: _escolherDia,
                      decoration: InputDecoration(
                        labelText: saida ? 'Vence dia' : 'Cai dia',
                        border: const OutlineInputBorder(),
                        suffixIcon: _diaSel == null
                            ? const Icon(Icons.calendar_month)
                            : IconButton(
                                tooltip: 'Tirar o dia',
                                icon: const Icon(Icons.close),
                                onPressed: () => setState(() {
                                  _diaSel = null;
                                  _dia.clear();
                                }),
                              ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _categoria,
                key: ValueKey(_tipo),
                decoration: const InputDecoration(
                  labelText: 'Categoria',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final c in _categorias)
                    DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (v) => setState(() => _categoria = v ?? _categoria),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _fixa,
                onChanged: (v) => setState(() => _fixa = v),
                title: const Text('Repete todo mês'),
                subtitle: const Text(
                  'Dá pra trazer para o mês seguinte com um toque',
                ),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: _salvar,
                child: Text(
                  widget.conta == null ? 'Adicionar' : 'Salvar alteração',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
