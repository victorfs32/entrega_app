import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';

/// Uma conta a pagar (aluguel, luz, cartão...) ou uma entrada de dinheiro
/// que não vem das entregas (outra renda, benefício...), dentro de um mês.
/// É o orçamento pessoal do motorista: separado dos lançamentos de entrega,
/// que entram nas contas do mês só como soma (ver ContasDoMesPage).
class ContaMes {
  final String id;

  /// Mês no formato yyyy-MM.
  final String mes;

  /// 'saida' (conta a pagar), 'entrada', ou 'quinzena': o valor da
  /// quinzena confirmado pelo chefe no fechamento ([dia] 1 = 1ª quinzena,
  /// 16 = 2ª), que substitui o valor calculado pelos lançamentos.
  final String tipo;
  final String descricao;
  final double valor;
  final String categoria;

  /// Dia do vencimento (ou do recebimento), 1..31. `null` se não informado.
  final int? dia;

  /// Repete todo mês: aparece no botão de trazer as contas fixas pro mês
  /// seguinte.
  final bool fixa;
  final bool pago;

  const ContaMes({
    this.id = '',
    required this.mes,
    required this.tipo,
    required this.descricao,
    required this.valor,
    required this.categoria,
    this.dia,
    this.fixa = false,
    this.pago = false,
  });

  bool get ehSaida => tipo == 'saida';

  ContaMes copyWith({String? id, String? mes, bool? pago}) => ContaMes(
    id: id ?? this.id,
    mes: mes ?? this.mes,
    tipo: tipo,
    descricao: descricao,
    valor: valor,
    categoria: categoria,
    dia: dia,
    fixa: fixa,
    pago: pago ?? this.pago,
  );

  factory ContaMes.fromMap(Map<String, dynamic> d, {String id = ''}) {
    return ContaMes(
      id: id,
      mes: (d['mes'] ?? '').toString(),
      tipo: const ['entrada', 'quinzena'].contains(d['tipo'])
          ? d['tipo'] as String
          : 'saida',
      descricao: (d['descricao'] ?? '').toString(),
      valor: (d['valor'] as num?)?.toDouble() ?? 0,
      categoria: (d['categoria'] ?? 'Outros').toString(),
      dia: (d['dia'] as num?)?.toInt(),
      fixa: d['fixa'] == true,
      pago: d['pago'] == true,
    );
  }

  Map<String, dynamic> toMap(String motoristaId) => {
    'motoristaId': motoristaId,
    'mes': mes,
    'tipo': tipo,
    'descricao': descricao,
    'valor': valor,
    'categoria': categoria,
    'dia': dia,
    'fixa': fixa,
    'pago': pago,
    'atualizadoEm': Timestamp.now(),
  };
}

const List<String> categoriasSaida = [
  'Moradia',
  'Luz, água e gás',
  'Internet e celular',
  'Alimentação',
  'Moto e combustível',
  'Saúde',
  'Educação',
  'Filhos',
  'Cartão de crédito',
  'Empréstimos e dívidas',
  'Lazer',
  'Assinaturas',
  'Outros',
];

const List<String> categoriasEntrada = [
  'Salário',
  'Renda extra',
  'Benefício',
  'Outros',
];

class ContasService {
  ContasService._();

  static final DateFormat _formatoMes = DateFormat('yyyy-MM');

  static String chaveDoMes(DateTime data) => _formatoMes.format(data);

  static CollectionReference<Map<String, dynamic>> get _colecao =>
      FirebaseFirestore.instance.collection('contas');

  /// Todas as contas do motorista logado. Filtra só por motoristaId
  /// (igualdade simples, sem índice composto); o filtro por mês é feito no
  /// cliente — a lista cresce umas poucas dezenas por mês.
  static Stream<List<ContaMes>> ouvir() {
    final usuario = FirebaseAuth.instance.currentUser;
    if (usuario == null) return Stream.value(const []);

    return _colecao
        .where('motoristaId', isEqualTo: usuario.uid)
        .snapshots()
        .map(
          (snap) => snap.docs
              .map((doc) => ContaMes.fromMap(doc.data(), id: doc.id))
              .toList(),
        );
  }

  /// Cria ([ContaMes.id] vazio) ou atualiza uma conta. Devolve o id.
  static Future<String> salvar(ContaMes conta) async {
    final usuario = FirebaseAuth.instance.currentUser;
    if (usuario == null) throw Exception('Faça login novamente.');

    final dados = conta.toMap(usuario.uid);
    if (conta.id.isEmpty) {
      final ref = await _colecao.add(dados);
      return ref.id;
    }
    await _colecao.doc(conta.id).set(dados);
    return conta.id;
  }

  static Future<void> marcarPago(String id, bool pago) {
    return _colecao.doc(id).update({
      'pago': pago,
      'atualizadoEm': Timestamp.now(),
    });
  }

  /// Id fixo do valor confirmado de uma quinzena — um por quinzena, então
  /// confirmar de novo só troca o valor.
  static String? idQuinzena(String mes, int diaInicio) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;
    return '${uid}_quinzena_${mes}_${diaInicio == 1 ? 1 : 2}';
  }

  /// Guarda o valor que o chefe passou para a quinzena que começa em
  /// [diaInicio] (1 ou 16) do [mes] (yyyy-MM).
  static Future<void> confirmarQuinzena(
    String mes,
    int diaInicio,
    double valor,
  ) async {
    final id = idQuinzena(mes, diaInicio);
    if (id == null) throw Exception('Faça login novamente.');
    await salvar(
      ContaMes(
        id: id,
        mes: mes,
        tipo: 'quinzena',
        descricao: 'Quinzena confirmada',
        valor: valor,
        categoria: 'Quinzena',
        dia: diaInicio,
      ),
    );
  }

  /// Volta a usar o valor calculado pelos lançamentos.
  static Future<void> desfazerQuinzena(String mes, int diaInicio) async {
    final id = idQuinzena(mes, diaInicio);
    if (id != null) await apagar(id);
  }

  static Future<void> apagar(String id) async {
    if (id.isEmpty) return;
    await _colecao.doc(id).delete();
  }
}
