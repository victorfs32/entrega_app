import '../model/pacote.dart';
import 'dados.dart';
import 'servidor.dart';

/// Baixas do motorista logado. Tudo funciona sem internet: a baixa fica
/// guardada no celular e é enviada depois.
class EntregasService {
  EntregasService._();

  static Dados get _dados => Dados.instance;

  static Future<Linha?> _porCodigo(String codigo) async {
    final entregas = await _dados.buscar('entregas');
    return entregas.where((e) => e['codigo'] == codigo).firstOrNull;
  }

  /// Checagem compartilhada entre o scanner individual e o de lote: impede
  /// que o motorista bipe de novo um pacote que ele mesmo já entregou.
  static Future<bool> jaEntregue(String codigo) async =>
      (await _porCodigo(codigo))?['entregue'] == true;

  /// Registra a baixa: completa a entrega que já existe com esse código ou
  /// cria uma nova.
  static Future<void> registrar({
    required String codigo,
    required String transportadora,
    required String recebedor,
    required String fotoPath,
    String? fotoPath2,
    double? lat,
    double? lng,
  }) async {
    final agora = DateTime.now();

    final baixa = <String, dynamic>{
      'codigo': codigo,
      'transportadora': transportadora,
      'recebedor': recebedor,
      'entregue': true,
      'fotoPath': fotoPath,
      'fotoUrl': null,
      'fotoServerPath': null,
      'fotoSincronizada': false,
      if (fotoPath2 != null) ...{
        'fotoPath2': fotoPath2,
        'fotoUrl2': null,
        'fotoServerPath2': null,
        'fotoSincronizada2': false,
      },
      'lat': lat,
      'lng': lng,
      'dataEntrega': agora,
    };

    final existente = await _porCodigo(codigo);
    if (existente != null) {
      await _dados.alterar('entregas', existente['id'] as String, baixa);
    } else {
      await _dados.criar('entregas', {...baixa, 'dataLeitura': agora});
    }
  }

  /// Da leitura mais recente pra mais antiga.
  static List<Pacote> paraPacotes(List<Linha> entregas) =>
      entregas.map(_paraPacote).toList()
        ..sort((a, b) => b.dataLeitura.compareTo(a.dataLeitura));

  static Pacote _paraPacote(Linha e) => Pacote(
    codigo: e['codigo'] ?? '',
    userId: e['motoristaId'],
    transportadora: e['transportadora'] ?? '',
    dataLeitura: Dados.data(e['dataLeitura']) ?? DateTime.now(),
    nomeRecebedor: e['recebedor'] ?? '',
    fotoPath: e['fotoPath'],
    fotoUrl: e['fotoUrl'],
    fotoViewUrl: e['fotoViewUrl'],
    fotoDownloadUrl: e['fotoDownloadUrl'],
    fotoPath2: e['fotoPath2'],
    fotoUrl2: e['fotoUrl2'],
    fotoViewUrl2: e['fotoViewUrl2'],
    fotoDownloadUrl2: e['fotoDownloadUrl2'],
    lat: (e['lat'] as num?)?.toDouble(),
    lng: (e['lng'] as num?)?.toDouble(),
    entregue: e['entregue'] ?? true,
  );
}
