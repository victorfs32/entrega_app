import 'package:entrega_app/assinatura_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final agora = DateTime(2026, 12, 28, 12);
  String dias(int n) => agora.add(Duration(days: n)).toUtc().toIso8601String();
  const ligada = {'assinaturaAtiva': true, 'diasTesteGratis': 0};

  test('sem Pix confirmado, não entra', () {
    expect(acessoLiberado(ligada, {'criadoEm': dias(0)}, agora), isFalse);
    expect(acessoLiberado(ligada, {'pagoAte': dias(-1)}, agora), isFalse);
    expect(acessoLiberado(ligada, null, agora), isFalse);
  });

  test('com Pix em dia, entra', () {
    expect(acessoLiberado(ligada, {'pagoAte': dias(3)}, agora), isTrue);
  });

  test('admin e cobrança desligada liberam', () {
    expect(acessoLiberado(ligada, {'admin': true}, agora), isTrue);
    expect(acessoLiberado({'assinaturaAtiva': false}, {}, agora), isTrue);
  });

  test('teste grátis só vale se configurado, contando do cadastro', () {
    const comTeste = {'assinaturaAtiva': true, 'diasTesteGratis': 7};
    expect(acessoLiberado(comTeste, {'criadoEm': dias(-6)}, agora), isTrue);
    expect(acessoLiberado(comTeste, {'criadoEm': dias(-8)}, agora), isFalse);
  });
}
