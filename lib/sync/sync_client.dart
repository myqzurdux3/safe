import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../storage/blob_store.dart';
import 'sync_key.dart';

/// Ce que le serveur a répondu d'autre qu'un succès.
enum SyncRefusal {
  /// Compte absent ou jeton refusé: le serveur ne distingue pas les deux.
  notFound,

  /// Invitation fausse, périmée ou déjà utilisée.
  invitation,

  /// Quelqu'un a publié entre-temps.
  conflict,

  /// Le coffre a été remplacé par un ordre d'effacement.
  wiped,

  /// Plus de place, ou objet trop gros.
  full,

  /// Trop d'échecs depuis cette adresse.
  throttled,

  /// Réponse qui n'a pas de sens.
  invalid,
}

class SyncException implements Exception {
  const SyncException(this.refusal);
  final SyncRefusal refusal;

  @override
  String toString() => 'SyncException(${refusal.name})';
}

/// Parle au serveur. Ne voit passer que des octets déjà scellés.
class SyncClient {
  SyncClient(
    String host,
    this._secrets, {
    // Réservé aux tests, et à la boucle locale.
    bool insecureLoopback = false,
    this.timeout = const Duration(minutes: 5),
  }) : _base = Uri.parse('${insecureLoopback ? 'http' : 'https'}://$host') {
    if (insecureLoopback && _base.host != '127.0.0.1') {
      throw ArgumentError('HTTP réservé à la boucle locale');
    }
    _http
      ..userAgent = null
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 15);
  }

  final Uri _base;
  final SyncSecrets _secrets;
  final Duration timeout;
  final HttpClient _http = HttpClient();

  /// Au-delà, la réponse est abandonnée: un serveur hostile ne doit pas pouvoir
  /// épuiser la mémoire.
  static const int maxResponse = 32 * 1024 * 1024;

  String get _vault => '/v1/vaults/${_secrets.vaultIdHex}';

  void close() => _http.close(force: true);

  /// Crée le compte et publie la révision 1.
  Future<void> create(String invite, Uint8List body) async {
    await _call(
      'POST',
      '/v1/vaults',
      body: body,
      headers: {'x-safe-vault': _secrets.vaultIdHex, 'x-safe-invite': invite},
    );
  }

  /// Rend `null` si le serveur en est toujours à [known].
  Future<(int, Uint8List)?> fetch({int? known}) async {
    final (status, revision, bytes) = await _call(
      'GET',
      _vault,
      headers: {if (known != null) 'if-none-match': '"$known"'},
    );
    if (status == HttpStatus.notModified) {
      return null;
    }
    if (revision == null || revision < 1) {
      throw const SyncException(SyncRefusal.invalid);
    }
    return (revision, bytes);
  }

  Future<void> publish(int expected, Uint8List body) =>
      _call('PUT', _vault, body: body, headers: {'if-match': '"$expected"'});

  Future<void> wipe(int expected, Uint8List body) => _call(
    'POST',
    '$_vault/wipe',
    body: body,
    headers: {'if-match': '"$expected"'},
  );

  Future<void> remove() => _call('DELETE', _vault);

  Future<Set<String>> blobIds() async {
    final (_, _, bytes) = await _call('GET', '$_vault/blobs');
    try {
      return {
        for (final id in jsonDecode(utf8.decode(bytes)) as List<Object?>)
          checkBlobId(id! as String),
      };
    } catch (_) {
      throw const SyncException(SyncRefusal.invalid);
    }
  }

  Future<Uint8List> readBlob(String id) async =>
      (await _call('GET', '$_vault/blobs/${checkBlobId(id)}')).$3;

  Future<void> writeBlob(String id, Uint8List body) =>
      _call('PUT', '$_vault/blobs/${checkBlobId(id)}', body: body);

  Future<void> deleteBlob(String id) =>
      _call('DELETE', '$_vault/blobs/${checkBlobId(id)}');

  Future<(int, int?, Uint8List)> _call(
    String method,
    String path, {
    Uint8List? body,
    Map<String, String> headers = const {},
  }) async {
    HttpClientRequest? request;
    try {
      return await () async {
        final opened = request = await _http.openUrl(
          method,
          _base.replace(path: path),
        );
        opened
          // Une redirection enverrait le jeton ailleurs.
          ..followRedirects = false
          ..headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer ${_secrets.tokenHex}',
          );
        headers.forEach(opened.headers.set);
        opened.contentLength = body?.length ?? 0;
        if (body != null) {
          opened.add(body);
        }
        final response = await opened.close();
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          bytes.add(chunk);
          if (bytes.length > maxResponse) {
            throw const SyncException(SyncRefusal.invalid);
          }
        }
        _check(response.statusCode);
        final etag = response.headers.value(HttpHeaders.etagHeader) ?? '';
        return (
          response.statusCode,
          int.tryParse(etag.replaceAll(RegExp('^W/|"'), '')),
          bytes.takeBytes(),
        );
      }().timeout(timeout);
    } catch (_) {
      request?.abort();
      rethrow;
    }
  }

  static void _check(int status) {
    switch (status) {
      case HttpStatus.ok ||
          HttpStatus.created ||
          HttpStatus.noContent ||
          HttpStatus.notModified:
        return;
      case HttpStatus.notFound || HttpStatus.unauthorized:
        throw const SyncException(SyncRefusal.notFound);
      case HttpStatus.forbidden:
        throw const SyncException(SyncRefusal.invitation);
      case HttpStatus.preconditionFailed:
        throw const SyncException(SyncRefusal.conflict);
      case HttpStatus.gone:
        throw const SyncException(SyncRefusal.wiped);
      case HttpStatus.insufficientStorage || HttpStatus.requestEntityTooLarge:
        throw const SyncException(SyncRefusal.full);
      case HttpStatus.tooManyRequests:
        throw const SyncException(SyncRefusal.throttled);
      default:
        throw const SyncException(SyncRefusal.invalid);
    }
  }
}
