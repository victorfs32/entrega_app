import 'dart:async';

import 'package:flutter/material.dart';

import 'assinatura_page.dart';
import 'services/conta.dart';
import 'services/dados.dart';

/// Pode usar o app? Com a cobrança ligada, só quem tem Pix confirmado pelo
/// Mercado Pago em dia (ou ainda está no teste grátis, se o admin configurou
/// algum). O admin e o app com a cobrança desligada sempre liberam.
///
/// Quem grava [perfil] 'pagoAte' é o servidor, e o banco não deixa o
/// motorista mudar esse campo.
bool acessoLiberado(
  Map<String, dynamic>? configuracao,
  Map<String, dynamic>? perfil,
  DateTime agora,
) {
  if (configuracao?['assinaturaAtiva'] != true) return true;
  if (perfil?['admin'] == true) return true;

  final pagoAte = Dados.data(perfil?['pagoAte']);
  if (pagoAte != null && pagoAte.isAfter(agora)) return true;

  final diasTeste = (configuracao?['diasTesteGratis'] as num?)?.toInt() ?? 0;
  final criadoEm = Dados.data(perfil?['criadoEm']);
  return diasTeste > 0 &&
      criadoEm != null &&
      agora.isBefore(criadoEm.add(Duration(days: diasTeste)));
}

/// Fica na entrada do app: mostra a tela de pagamento no lugar do app
/// enquanto a assinatura não estiver em dia, e libera sozinha quando o
/// pagamento é confirmado.
class PortaAssinatura extends StatefulWidget {
  final Widget child;
  const PortaAssinatura({super.key, required this.child});

  @override
  State<PortaAssinatura> createState() => _PortaAssinaturaState();
}

class _PortaAssinaturaState extends State<PortaAssinatura>
    with WidgetsBindingObserver {
  final _configuracao = Dados.instance.ouvirConfiguracao();
  final _perfil = Dados.instance.ouvirPerfil();
  Timer? _relogio;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Pega o vencimento com o app aberto.
    _relogio = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _relogio?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(Dados.instance.atualizar('configuracoes'));
    unawaited(Dados.instance.atualizar('motoristas'));
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Map<String, dynamic>?>(
      stream: _configuracao,
      builder: (context, config) => StreamBuilder<Map<String, dynamic>?>(
        stream: _perfil,
        builder: (context, perfil) {
          if (config.connectionState == ConnectionState.waiting ||
              perfil.connectionState == ConnectionState.waiting) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }

          final uid = Conta.uid;
          if (uid == null ||
              acessoLiberado(config.data, perfil.data, DateTime.now())) {
            return widget.child;
          }

          return AssinaturaPage(
            motoristaId: uid,
            email: Conta.email,
            venceuEm: Dados.data(perfil.data?['pagoAte']),
            naEntrada: true,
          );
        },
      ),
    );
  }
}

/// Mesma checagem na hora de bipar ou registrar, pra quem já estava com o
/// app aberto quando venceu. Devolve `false` se estiver bloqueado.
Future<bool> verificarAcessoLiberado(BuildContext context) async {
  final uid = Conta.uid;
  if (uid == null) return true;

  final configuracao = await Dados.instance.configuracaoAtual();
  final perfil = await Dados.instance.perfilAtual();
  if (acessoLiberado(configuracao, perfil, DateTime.now())) return true;

  if (!context.mounted) return false;

  final pagou = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => AssinaturaPage(
        motoristaId: uid,
        email: Conta.email,
        venceuEm: Dados.data(perfil?['pagoAte']),
      ),
    ),
  );
  return pagou == true;
}
