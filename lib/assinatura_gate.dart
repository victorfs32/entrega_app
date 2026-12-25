import 'package:flutter/material.dart';

import 'assinatura_page.dart';
import 'services/conta.dart';
import 'services/dados.dart';

/// Checa se o motorista pode usar as funcionalidades que exigem assinatura
/// em dia (bipar/registrar entrega) — admin, app com cobrança desligada e
/// quem ainda está no período de teste grátis sempre liberam. Se estiver
/// bloqueado, mostra um aviso com atalho pra tela de pagamento e retorna
/// `false`; quem chamar não deve prosseguir com a ação nesse caso.
Future<bool> verificarAcessoLiberado(BuildContext context) async {
  if (Conta.uid == null) return true;

  bool testeJaTerminou = false;

  try {
    final config = await Dados.instance.configuracaoAtual();

    final assinaturaAtiva = config?['assinaturaAtiva'] == true;
    if (!assinaturaAtiva) return true;

    final dados = await Dados.instance.perfilAtual();
    if (dados?['admin'] == true) return true;

    final pagoAte = Dados.data(dados?['pagoAte']);
    final emDia = pagoAte != null && pagoAte.isAfter(DateTime.now());
    if (emDia) return true;

    // Teste grátis: conta a partir do cadastro do motorista, não da data
    // que a cobrança foi ligada — assim quem já estava usando o app antes
    // não ganha um teste "de graça" retroativo só porque o admin acabou de
    // ativar a assinatura.
    final diasTeste = (config?['diasTesteGratis'] as num?)?.toInt() ?? 0;
    final criadoEm = Dados.data(dados?['criadoEm']);

    if (diasTeste > 0 && criadoEm != null) {
      final fimDoTeste = criadoEm.add(Duration(days: diasTeste));
      if (DateTime.now().isBefore(fimDoTeste)) return true;
      testeJaTerminou = true;
    }
  } catch (_) {
    // Sem conseguir confirmar por um problema de rede, não bloqueia —
    // igual ao resto do app, prefere deixar passar a travar o motorista
    // por uma falha momentânea de conexão.
    return true;
  }

  if (!context.mounted) return false;

  final irPagar = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Text('Assinatura necessária'),
      content: Text(
        testeJaTerminou
            ? 'Seu período de teste grátis acabou. Pra continuar bipando e '
                'registrando entregas, ative sua assinatura semanal. Você '
                'ainda pode ver a tela inicial normalmente.'
            : 'Pra bipar e registrar entregas, sua assinatura semanal '
                'precisa estar em dia. Você ainda pode ver a tela inicial '
                'normalmente.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Depois'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Pagar agora'),
        ),
      ],
    ),
  );

  if (irPagar == true && context.mounted) {
    final uid = Conta.uid;

    if (uid != null) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AssinaturaPage(
            motoristaId: uid,
            email: Conta.email,
            venceuEm: null,
          ),
        ),
      );
    }
  }

  return false;
}
