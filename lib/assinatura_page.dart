import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'login_page.dart';
import 'services/conta.dart';
import 'services/dados.dart';

class AssinaturaPage extends StatefulWidget {
  final String motoristaId;
  final String? email;
  final DateTime? venceuEm;

  /// Mostrada no lugar do app (ver PortaAssinatura): não dá pra voltar, só
  /// pagar ou sair da conta.
  final bool naEntrada;

  const AssinaturaPage({
    super.key,
    required this.motoristaId,
    required this.email,
    required this.venceuEm,
    this.naEntrada = false,
  });

  @override
  State<AssinaturaPage> createState() => _AssinaturaPageState();
}

class _AssinaturaPageState extends State<AssinaturaPage> {
  static const String _servidorUrl =
      'https://servidor-fotos-entregas.vercel.app';

  final Dio _dio = Dio();
  final _configuracao = Dados.instance.ouvirConfiguracao();

  bool carregando = false;
  bool verificando = false;
  String? paymentId;
  Timer? _consulta;
  String? erro;
  String? copiaECola;
  Uint8List? qrCodeBytes;
  StreamSubscription<Map<String, dynamic>?>? _assinaturaSubscription;

  @override
  void initState() {
    super.initState();
    // Na entrada o Pix só é gerado quando o motorista pede, pra não criar uma
    // cobrança nova a cada vez que o app abre.
    if (!widget.naEntrada) _gerarCobranca();
    _ouvirConfirmacaoPagamento();
  }

  @override
  void dispose() {
    _assinaturaSubscription?.cancel();
    _consulta?.cancel();
    super.dispose();
  }

  // Fica ouvindo o próprio perfil do motorista: quando o webhook do
  // Mercado Pago confirma o Pix e grava pagoAte no futuro, fecha a tela
  // sozinha em vez de deixar o motorista preso em "Aguardando confirmação".
  void _ouvirConfirmacaoPagamento() {
    _assinaturaSubscription = Dados.instance.ouvirPerfil().listen((perfil) {
      final pagoAte = Dados.data(perfil?['pagoAte']);
      if (pagoAte != null && pagoAte.isAfter(DateTime.now())) {
        // Na entrada, quem troca a tela pelo app é a PortaAssinatura.
        if (!mounted || widget.naEntrada) return;
        Navigator.of(context).pop(true);
      }
    });
  }

  /// Pede pro servidor conferir o Pix no Mercado Pago. Se o aviso automático
  /// deles atrasar ou não chegar, o motorista que pagou não fica preso.
  Future<void> _conferirPagamento({bool avisar = false}) async {
    final id = paymentId;
    if (id == null || verificando) return;
    verificando = true;

    String? aviso;
    try {
      final resposta = await _dio.post(
        '$_servidorUrl/pagamento/conferir',
        data: {'paymentId': id, 'motoristaId': widget.motoristaId},
      );
      if ((resposta.data as Map)['aprovado'] == true) {
        _consulta?.cancel();
        await Dados.instance.atualizar('motoristas');
      } else {
        aviso = 'O Mercado Pago ainda não confirmou esse Pix.';
      }
    } catch (_) {
      aviso = 'Não foi possível conferir agora. Verifique a internet.';
    } finally {
      verificando = false;
    }

    if (!avisar || aviso == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(aviso)));
  }

  Future<void> _sair() async {
    await Conta.sair();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const LoginPage()),
      (_) => false,
    );
  }

  Future<void> _gerarCobranca() async {
    setState(() {
      carregando = true;
      erro = null;
    });

    try {
      final resposta = await _dio.post(
        '$_servidorUrl/pagamento/gerar',
        data: {'motoristaId': widget.motoristaId, 'email': widget.email},
      );

      final dados = resposta.data as Map<String, dynamic>;

      if (!mounted) return;

      setState(() {
        copiaECola = dados['copiaECola'] as String?;
        qrCodeBytes = dados['qrCodeBase64'] != null
            ? base64Decode(dados['qrCodeBase64'] as String)
            : null;
        paymentId = dados['paymentId']?.toString();
        carregando = false;
      });

      _consulta?.cancel();
      _consulta = Timer.periodic(
        const Duration(seconds: 10),
        (_) => _conferirPagamento(),
      );
    } catch (e) {
      if (!mounted) return;

      setState(() {
        erro = 'Não foi possível gerar a cobrança. Tente novamente.';
        carregando = false;
      });
    }
  }

  void _copiarCodigo() {
    if (copiaECola == null) return;

    Clipboard.setData(ClipboardData(text: copiaECola!));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Código Pix copiado.')));
  }

  @override
  Widget build(BuildContext context) {
    final venceuEm = widget.venceuEm;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Assinatura'),
        actions: [
          if (widget.naEntrada)
            TextButton(onPressed: _sair, child: const Text('Sair')),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              Icons.lock_clock,
              size: 64,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              venceuEm == null ? 'Assinatura pendente' : 'Assinatura vencida',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Pague pelo Pix para liberar 7 dias de uso. O app libera sozinho '
              'assim que o Mercado Pago confirmar o pagamento.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14),
            ),
            const SizedBox(height: 16),
            StreamBuilder<Map<String, dynamic>?>(
              stream: _configuracao,
              builder: (context, snapshot) {
                final valor = snapshot.data?['valorAssinatura'] as num?;
                if (valor == null) return const SizedBox.shrink();
                return Text(
                  'R\$ ${valor.toStringAsFixed(2).replaceAll('.', ',')} por semana',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                );
              },
            ),
            const SizedBox(height: 24),
            if (carregando)
              const Center(child: CircularProgressIndicator())
            else if (erro != null) ...[
              Text(
                erro!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.red),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _gerarCobranca,
                icon: const Icon(Icons.refresh),
                label: const Text('Tentar de novo'),
              ),
            ] else if (copiaECola == null)
              FilledButton.icon(
                onPressed: _gerarCobranca,
                icon: const Icon(Icons.pix),
                label: const Text('Gerar Pix'),
              )
            else ...[
              if (qrCodeBytes != null)
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.black12),
                    ),
                    child: Image.memory(qrCodeBytes!, width: 220, height: 220),
                  ),
                ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _copiarCodigo,
                icon: const Icon(Icons.copy),
                label: const Text('Copiar código Pix'),
              ),
              const SizedBox(height: 20),
              const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 10),
                  Text(
                    'Aguardando confirmação do pagamento...',
                    style: TextStyle(fontSize: 13),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => _conferirPagamento(avisar: true),
                child: const Text('Já paguei'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
