import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'scanner_page.dart';
import 'model/pacote.dart';
import 'entregas_page.dart';
import 'fotos_pendentes_page.dart';
import 'menu_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/atualizacao_service.dart';
import 'services/atualizacao_dialog.dart';
import 'services/sincronizacao_fotos_service.dart';
import 'app_theme.dart';
import 'login_page.dart';
import 'manutencao_page.dart';
import 'assinatura_gate.dart';
import 'entrega_em_massa_page.dart';
import 'financeiro_page.dart';
import 'lancamento_page.dart';
import 'relatorios_page.dart';
import 'services/conta.dart';
import 'services/dados.dart';
import 'services/entregas_service.dart';
import 'services/lancamentos_service.dart';
import 'ui/painel_financeiro.dart';
import 'utils/quinzena.dart' as quinzena;

List<Pacote> listaPacotes = [];

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Conta.iniciar();

  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  static final ValueNotifier<bool> darkMode = ValueNotifier(false);

  @override
  State<MyApp> createState() => _MyAppState();

  static Future<void> carregarTema() async {
    final prefs = await SharedPreferences.getInstance();
    darkMode.value = prefs.getBool('darkMode') ?? false;
  }

  static Future<void> salvarTema(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('darkMode', value);
    darkMode.value = value;
  }
}

class _MyAppState extends State<MyApp> {
  @override
  void initState() {
    super.initState();
    MyApp.carregarTema();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: MyApp.darkMode,
      builder: (context, isDark, child) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Baixa Fácil',
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          locale: const Locale('pt', 'BR'),
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
          home: const ManutencaoGate(),
        );
      },
    );
  }
}

// Checa em tempo real (não uma vez só) se o app está
// em modo de manutenção, ANTES até da tela de login — assim dá pra
// bloquear o acesso de todo mundo direto pelo dashboard, sem precisar
// gerar e reinstalar um novo APK em cada celular.
class ManutencaoGate extends StatefulWidget {
  const ManutencaoGate({super.key});

  @override
  State<ManutencaoGate> createState() => _ManutencaoGateState();
}

class _ManutencaoGateState extends State<ManutencaoGate> {
  final Stream<Map<String, dynamic>?> _configuracao = Dados.instance
      .ouvirConfiguracao();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Map<String, dynamic>?>(
      stream: _configuracao,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final dados = snapshot.data;

        if (dados?['manutencao'] == true) {
          return ManutencaoPage(mensagem: dados?['mensagemManutencao']);
        }

        return const AuthCheckPage();
      },
    );
  }
}

class AuthCheckPage extends StatefulWidget {
  const AuthCheckPage({super.key});

  @override
  State<AuthCheckPage> createState() => _AuthCheckPageState();
}

class _AuthCheckPageState extends State<AuthCheckPage> {
  late final Future<bool> _verificacao = _verificarAcesso();
  String? _mensagemBloqueio;

  // Uma sessão já aberta antes do motorista ser bloqueado por um admin
  // continua válida no celular — sem essa checagem, ele reabriria o
  // app direto na Home e só veria telas vazias (as regras do banco
  // negam a leitura, mas isso sozinho não é uma boa experiência).
  Future<bool> _verificarAcesso() async {
    if (Conta.uid == null) return false;

    // Sem internet vem a cópia do celular; as regras do banco continuam
    // protegendo os dados de qualquer forma.
    final perfil = await Dados.instance.perfilAtual();

    if (perfil?['ativo'] == false) {
      _mensagemBloqueio = 'Sua conta está bloqueada. Fale com o administrador.';
      await Conta.sair();
      return false;
    }

    // Não segura o carregamento do app por causa disso — é só um registro
    // pro admin ver quem realmente usa o app, não algo crítico.
    Dados.instance.alterarPerfil({'ultimoAcesso': DateTime.now()}).ignore();

    return true;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _verificacao,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (snapshot.data == true) {
          return const PortaAssinatura(child: HomePage());
        }

        return LoginPage(mensagemInicial: _mensagemBloqueio);
      },
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool carregando = true;

  // Criado uma vez só: um stream novo a cada build()
  // piscava os números do painel a cada rebuild.
  final Stream<List<Lancamento>> _lancamentos = LancamentosService.ouvir();
  final Stream<double?> _meta = LancamentosService.ouvirMeta();
  final Stream<Map<String, dynamic>?> _perfil = Dados.instance.ouvirPerfil();
  final Stream<Map<String, dynamic>?> _configuracao = Dados.instance
      .ouvirConfiguracao();
  late final StreamSubscription<List<Map<String, dynamic>>> _entregas;

  Future<void> _editarMeta(double? atual) async {
    final controller = TextEditingController(
      text: atual == null
          ? ''
          : atual.toStringAsFixed(2).replaceAll('.', ','),
    );

    final resultado = await showDialog<double?>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Meta da quinzena'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Quanto quer ganhar',
            prefixText: 'R\$ ',
            hintText: '3000',
          ),
        ),
        actions: [
          if (atual != null)
            TextButton(
              onPressed: () => Navigator.pop(context, 0.0),
              child: const Text('Remover'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () {
              // "3.000,50" (pt-BR) ou "3000.50" — só tira o ponto de
              // milhar quando há vírgula decimal.
              final texto = controller.text.trim();
              final valor = double.tryParse(
                texto.contains(',')
                    ? texto.replaceAll('.', '').replaceAll(',', '.')
                    : texto,
              );
              Navigator.pop(context, valor != null && valor > 0 ? valor : null);
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );

    controller.dispose();

    // null = cancelou (ou valor inválido); 0 = remover a meta.
    if (resultado == null) return;

    try {
      await LancamentosService.definirMeta(resultado);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não foi possível salvar a meta agora.')),
      );
    }
  }

  String _iniciais(String nome) {
    final partes = nome.trim().split(' ').where((e) => e.isNotEmpty).toList();

    if (partes.isEmpty) return 'U';
    if (partes.length == 1) return partes.first[0].toUpperCase();

    return '${partes.first[0]}${partes.last[0]}'.toUpperCase();
  }

  Widget _topoUsuario() {
    return StreamBuilder<Map<String, dynamic>?>(
      stream: _configuracao,
      builder: (context, configSnapshot) {
        final configDados = configSnapshot.data;
        final assinaturaAtiva = configDados?['assinaturaAtiva'] == true;
        final diasTeste =
            (configDados?['diasTesteGratis'] as num?)?.toInt() ?? 0;

        return _topoUsuarioConteudo(assinaturaAtiva, diasTeste);
      },
    );
  }

  Widget _topoUsuarioConteudo(bool assinaturaAtiva, int diasTeste) {
    return StreamBuilder<Map<String, dynamic>?>(
      stream: _perfil,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 60,
            child: Center(child: CircularProgressIndicator()),
          );
        }

        final dados = snapshot.data ?? const <String, dynamic>{};

        final nome = dados['nome'] ?? '';
        final ehAdmin = dados['admin'] == true;
        final cargo = ehAdmin ? 'Administrador' : 'Motorista';
        final pagoAte = Dados.data(dados['pagoAte']);
        final criadoEm = Dados.data(dados['criadoEm']);
        final colors = Theme.of(context).colorScheme;

        return Row(
          children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: colors.primaryContainer,
              foregroundColor: colors.onPrimaryContainer,
              child: Text(
                _iniciais(nome),
                style: TextStyle(
                  color: colors.onPrimaryContainer,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),

            const SizedBox(width: 12),

            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cargo,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),

                Text(
                  nome,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),

            if (!ehAdmin && assinaturaAtiva) ...[
              const Spacer(),
              _chipAssinatura(pagoAte, criadoEm, diasTeste),
            ],
          ],
        );
      },
    );
  }

  Widget _chipAssinatura(DateTime? pagoAte, DateTime? criadoEm, int diasTeste) {
    final semanticColors = context.semanticColors;

    final emDia = pagoAte != null && pagoAte.isAfter(DateTime.now());

    Color cor;
    String texto;

    if (!emDia && diasTeste > 0 && criadoEm != null) {
      final diasRestantesTeste = criadoEm
          .add(Duration(days: diasTeste))
          .difference(DateTime.now())
          .inDays;

      if (diasRestantesTeste >= 0) {
        cor = semanticColors.info;
        texto = diasRestantesTeste == 0
            ? 'Teste grátis: termina hoje'
            : 'Teste grátis: $diasRestantesTeste dia${diasRestantesTeste == 1 ? '' : 's'}';

        return _chipConteudo(cor, texto);
      }
    }

    if (pagoAte == null) {
      cor = semanticColors.danger;
      texto = 'Assinatura pendente';
    } else {
      final dias = pagoAte.difference(DateTime.now()).inDays;

      if (dias < 0) {
        cor = semanticColors.danger;
        texto = 'Assinatura vencida';
      } else if (dias == 0) {
        cor = semanticColors.warning;
        texto = 'Vence hoje';
      } else if (dias <= 2) {
        cor = semanticColors.warning;
        texto = 'Vence em $dias dia${dias == 1 ? '' : 's'}';
      } else {
        cor = semanticColors.success;
        texto = 'Vence em $dias dias';
      }
    }

    return _chipConteudo(cor, texto);
  }

  Widget _chipConteudo(Color cor, String texto) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cor.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        texto,
        style: TextStyle(color: cor, fontWeight: FontWeight.bold, fontSize: 11),
        textAlign: TextAlign.right,
      ),
    );
  }

  @override
  void initState() {
    super.initState();

    _entregas = Dados.instance.ouvir('entregas').listen((entregas) {
      listaPacotes = EntregasService.paraPacotes(entregas);
      if (mounted) setState(() => carregando = false);
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _verificarAtualizacao();
      _sincronizarFotosEmSegundoPlano();
    });
  }

  @override
  void dispose() {
    _entregas.cancel();
    super.dispose();
  }

  // Roda em segundo plano, sem diálogo nem snackbar: envia fotos de
  // entregas feitas offline assim que o motorista abre o app e tem
  // internet, sem precisar entrar no Menu e apertar "Sincronizar".
  Future<void> _sincronizarFotosEmSegundoPlano() async {
    await SincronizacaoFotosService.instance.sincronizar();
  }

  Future<void> _verificarAtualizacao() async {
    await Future.delayed(const Duration(seconds: 2));

    if (!mounted) return;

    final service = AtualizacaoService();
    final info = await service.verificarAtualizacao();

    if (!mounted || info == null || !info.temAtualizacao) return;

    await AtualizacaoDialog.mostrar(context, info);
  }

  Future<void> _atualizar() async {
    await Dados.instance.enviarFila();
    await Future.wait([
      for (final tabela in ['motoristas', 'entregas', 'lancamentos'])
        Dados.instance.atualizar(tabela),
    ]);
  }

  Future<void> _verRecusadas() async {
    final acao = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Registros não aceitos'),
        content: Text(
          'O servidor não aceitou alguns registros feitos neste celular. '
          'Eles continuam guardados aqui.\n\n'
          'Motivo: ${Dados.instance.motivoRecusa ?? 'não informado'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'descartar'),
            child: const Text('Descartar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'tentar'),
            child: const Text('Tentar de novo'),
          ),
        ],
      ),
    );

    if (acao == 'tentar') await Dados.instance.tentarRecusadasDeNovo();
    if (acao == 'descartar') await Dados.instance.descartarRecusadas();
  }

  /// Aviso do que ainda não chegou ao servidor. Some quando está tudo em dia.
  Widget _avisoFila() {
    final dados = Dados.instance;
    final cores = context.semanticColors;

    return ListenableBuilder(
      listenable: Listenable.merge([dados.pendentes, dados.recusadas]),
      builder: (context, _) {
        final pendentes = dados.pendentes.value;
        final recusadas = dados.recusadas.value;

        return Column(
          children: [
            if (recusadas > 0)
              _linhaResumo(
                icon: Icons.error_outline,
                texto: '$recusadas registro(s) não aceito(s) pelo servidor',
                color: cores.danger,
                onTap: _verRecusadas,
              ),
            if (pendentes > 0)
              _linhaResumo(
                icon: Icons.cloud_upload_outlined,
                texto:
                    '$pendentes registro(s) guardado(s) no celular, '
                    'esperando internet',
                color: cores.warning,
              ),
          ],
        );
      },
    );
  }

  Future<void> _abrirScanner() async {
    final liberado = await verificarAcessoLiberado(context);
    if (!liberado || !mounted) return;

    final codigo = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ScannerPage()),
    );

    if (codigo != null && mounted) {

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Baixa registrada: $codigo'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _abrirEntregas() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const EntregasPage()),
    );
  }

  void _abrirMenu() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const MenuPage()),
    );
  }

  Widget _linhaResumo({
    required IconData icon,
    required String texto,
    required Color color,
    VoidCallback? onTap,
  }) {
    final linha = Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(texto)),
          if (onTap != null)
            Icon(
              Icons.chevron_right,
              color: Theme.of(context).colorScheme.outline,
            ),
        ],
      ),
    );

    if (onTap == null) return linha;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: linha,
    );
  }

  Future<void> _abrirLancamento({DateTime? dia, Lancamento? lancamento}) async {
    final salvou = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => LancamentoPage(diaInicial: dia, lancamento: lancamento),
      ),
    );

    if (salvou == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Lançamento salvo.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _abrirFinanceiro() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const FinanceiroPage()),
    );
  }

  void _abrirRelatorios() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const RelatoriosPage()),
    );
  }

  Future<void> _abrirEntregaEmMassa() async {
    final liberado = await verificarAcessoLiberado(context);
    if (!liberado || !mounted) return;

    final quantidade = await Navigator.push<int>(
      context,
      MaterialPageRoute(builder: (_) => const EntregaEmMassaPage()),
    );

    if (!mounted) return;

    if (quantidade != null && quantidade > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$quantidade pacote(s) registrados no lote.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  static String _dinheiro(double valor) =>
      'R\$ ${valor.toStringAsFixed(2).replaceAll('.', ',')}';

  /// Chamada pra lançar o dia de hoje — ou o resumo dele, se já foi lançado.
  /// Hoje pode ter vários lançamentos; o total é a soma e cada um é editável.
  Widget _cartaoLancamentoHoje(List<Lancamento> hoje) {
    final colors = Theme.of(context).colorScheme;

    if (hoje.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Hoje ainda não foi lançado',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                'Informe quantos pacotes entregou em cada empresa.',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => _abrirLancamento(),
                icon: const Icon(Icons.add),
                label: const Text('Lançar o dia de hoje'),
              ),
            ],
          ),
        ),
      );
    }

    final totalGanho = hoje.fold<double>(0, (soma, l) => soma + l.ganho);

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            ListTile(
              leading: Icon(Icons.check_circle, color: colors.primary),
              title: Text('Hoje: ${_dinheiro(totalGanho)}'),
              subtitle: Text(
                hoje.length == 1
                    ? 'Anjun ${hoje.first.anjun} • iMile ${hoje.first.imile}'
                    : '${hoje.length} lançamentos',
              ),
              trailing: FilledButton.tonalIcon(
                onPressed: () => _abrirLancamento(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Outro'),
              ),
            ),
            for (var i = 0; i < hoje.length; i++)
              ListTile(
                dense: true,
                contentPadding: const EdgeInsets.only(left: 72, right: 16),
                title: Text(
                  '${i + 1}º • ${_dinheiro(hoje[i].ganho)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  'Anjun ${hoje[i].anjun} • iMile ${hoje[i].imile}',
                ),
                trailing: const Icon(Icons.edit_outlined, size: 18),
                onTap: () => _abrirLancamento(lancamento: hoje[i]),
              ),
          ],
        ),
      ),
    );
  }

  /// A baixa (bipar e guardar a foto/comprovante) continua aqui, mas como
  /// recurso de apoio — o ganho vem dos lançamentos diários, não dela.
  Widget _cartaoBaixas({
    required int totalBaixas,
    required int fotosPendentes,
  }) {
    final colors = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.qr_code_scanner, color: colors.secondary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Baixas e comprovantes',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Bipe pacotes e guarde a foto de cada entrega.',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _abrirScanner,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Escanear'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _abrirEntregaEmMassa,
                    icon: const Icon(Icons.dynamic_feed),
                    label: const Text('Em massa'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _linhaResumo(
              icon: Icons.list_alt,
              texto: '$totalBaixas baixas registradas',
              color: colors.primary,
              onTap: _abrirEntregas,
            ),
            _linhaResumo(
              icon: Icons.cloud_upload_outlined,
              texto: 'Fotos pendentes: $fotosPendentes',
              color: colors.secondary,
              onTap: fotosPendentes == 0
                  ? null
                  : () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const FotosPendentesPage(),
                        ),
                      );
                    },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalBaixas = listaPacotes.where((p) => p.entregue).length;
    final fotosPendentes = listaPacotes.where((p) {
      return p.entregue && p.fotoUrl == null;
    }).length;

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _atualizar,
        child: StreamBuilder<List<Lancamento>>(
          stream: _lancamentos,
          builder: (context, snapshot) {
            final lancamentos = snapshot.data ?? const <Lancamento>[];

            final agora = DateTime.now();
            final hoje = DateTime(agora.year, agora.month, agora.day);

            final resumoQuinzena = LancamentosService.somar(
              lancamentos,
              inicio: quinzena.inicioDaQuinzena(hoje),
              fim: quinzena.fimDaQuinzena(hoje),
            );
            final resumoHoje = LancamentosService.somar(
              lancamentos,
              inicio: hoje,
              fim: hoje,
            );
            final resumoMes = LancamentosService.somar(
              lancamentos,
              inicio: DateTime(hoje.year, hoje.month, 1),
              fim: DateTime(hoje.year, hoje.month + 1, 0),
            );

            final lancamentosHoje = lancamentos
                .where((l) => l.dia == hoje)
                .toList();

            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 20),

                  _topoUsuario(),

                  const SizedBox(height: 20),

                  _avisoFila(),

                  StreamBuilder<double?>(
                    stream: _meta,
                    builder: (context, metaSnapshot) => HeroQuinzena(
                      resumo: resumoQuinzena,
                      meta: metaSnapshot.data,
                      onEditarMeta: () => _editarMeta(metaSnapshot.data),
                    ),
                  ),

                  const SizedBox(height: 14),

                  LinhaMetricas(hoje: resumoHoje, mes: resumoMes),

                  const SizedBox(height: 14),

                  GraficoGanhos(lancamentos: lancamentos),

                  const SizedBox(height: 14),

                  _cartaoLancamentoHoje(lancamentosHoje),

                  const SizedBox(height: 8),

                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _abrirFinanceiro,
                          icon: const Icon(Icons.account_balance_wallet),
                          label: const Text('Financeiro'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _abrirRelatorios,
                          icon: const Icon(Icons.bar_chart),
                          label: const Text('Relatórios'),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  _cartaoBaixas(
                    totalBaixas: totalBaixas,
                    fotosPendentes: fotosPendentes,
                  ),
                ],
              ),
            );
          },
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _abrirLancamento(),
        icon: const Icon(Icons.add),
        label: const Text('Lançar o dia'),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: 0,
        onDestinationSelected: (index) {
          if (index == 1) {
            _abrirMenu();
          }
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Início',
          ),
          NavigationDestination(
            icon: Icon(Icons.menu_outlined),
            selectedIcon: Icon(Icons.menu),
            label: 'Menu',
          ),
        ],
      ),
    );
  }
}
