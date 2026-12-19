import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'store.dart';

/// Ralentit qui essaie des comptes ou des invitations au hasard. En mémoire
/// seulement: aucune adresse n'est écrite.
class FailureLimiter {
  FailureLimiter({
    this.max = 20,
    this.window = const Duration(minutes: 10),
    DateTime Function() now = DateTime.now,
  }) : _now = now;

  final int max;
  final Duration window;
  final DateTime Function() _now;
  final Map<String, (DateTime, int)> _failures = {};

  static const int _maxTracked = 10000;

  bool blocked(String address) {
    final entry = _failures[address];
    if (entry == null) {
      return false;
    }
    if (_now().difference(entry.$1) >= window) {
      _failures.remove(address);
      return false;
    }
    return entry.$2 >= max;
  }

  void record(String address) {
    final entry = _failures[address];
    if (entry != null && _now().difference(entry.$1) < window) {
      _failures[address] = (entry.$1, entry.$2 + 1);
      return;
    }
    if (_failures.length >= _maxTracked) {
      _failures.remove(_failures.keys.first);
    }
    _failures[address] = (_now(), 1);
  }
}

/// Sert [Store] en HTTP. Le chiffrement du transport est l'affaire du
/// mandataire placé devant; ce serveur n'écoute que la boucle locale.
class SafeServer {
  SafeServer(
    this.store, {
    this.maxBody = 32 * 1024 * 1024,
    this.bodyTimeout = const Duration(minutes: 10),
    FailureLimiter? limiter,
    void Function(String line)? log,
  }) : _limiter = limiter ?? FailureLimiter(),
       _log = log ?? stderr.writeln;

  final Store store;
  final int maxBody;
  final Duration bodyTimeout;
  final FailureLimiter _limiter;
  final void Function(String) _log;

  late final HttpServer _http;
  Timer? _sweeper;

  int get port => _http.port;

  Future<void> start({InternetAddress? address, int port = 8787}) async {
    await store.prepare();
    await store.clearTemporaries();
    await store.sweep();
    _http = await HttpServer.bind(
      address ?? InternetAddress.loopbackIPv4,
      port,
    );
    _http
      ..serverHeader = null
      ..autoCompress = false
      ..defaultResponseHeaders.clear()
      ..listen((request) => unawaited(_serve(request)));
    _sweeper = Timer.periodic(const Duration(hours: 1), (_) async {
      try {
        await store.sweep();
      } catch (error) {
        _log('ménage: ${error.runtimeType}');
      }
    });
  }

  Future<void> stop() async {
    _sweeper?.cancel();
    await _http.close(force: true);
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    final address = _client(request);
    try {
      if (_limiter.blocked(address)) {
        throw const Refusal(HttpStatus.tooManyRequests);
      }
      await _route(request);
    } on Refusal catch (refusal) {
      if (refusal is AccessRefusal) {
        _limiter.record(address);
      }
      response.statusCode = refusal.status;
    } catch (error) {
      // Le type seul: un message d'erreur contient souvent un chemin, donc un
      // identifiant de compte.
      _log('${request.method}: ${error.runtimeType}');
      try {
        response.statusCode = HttpStatus.internalServerError;
      } on StateError {
        // L'en-tête était déjà parti.
      }
    }
    try {
      await response.close();
    } catch (_) {
      // Le client a raccroché.
    }
  }

  /// L'adresse du client, pour le seul limiteur. L'en-tête n'est cru que s'il
  /// vient du mandataire local, et seul son dernier maillon l'est.
  String _client(HttpRequest request) {
    final peer = request.connectionInfo?.remoteAddress;
    if (peer != null && peer.isLoopback) {
      final forwarded = request.headers['x-forwarded-for'];
      if (forwarded != null && forwarded.isNotEmpty) {
        return forwarded.last.split(',').last.trim();
      }
    }
    return peer?.address ?? '';
  }

  Future<void> _route(HttpRequest request) async {
    final path = request.uri.path.split('/').skip(1).toList();
    if (path.length < 2 || path[0] != 'v1' || path[1] != 'vaults') {
      throw const Refusal(HttpStatus.notFound);
    }
    final response = request.response;
    final token = _token(request);
    final method = request.method;

    if (path.length == 2 && method == 'POST') {
      // Avant de lire le moindre octet du corps.
      final invite = request.headers.value('x-safe-invite') ?? '';
      await store.checkInvite(invite);
      await _withBody(
        request,
        (body) => store.create(
          id: request.headers.value('x-safe-vault') ?? '',
          token: token,
          invite: invite,
          body: body,
        ),
      );
      response.statusCode = HttpStatus.created;
      _etag(response, 1);
      return;
    }
    if (path.length < 3) {
      throw const Refusal(HttpStatus.notFound);
    }

    final id = path[2];
    // Avant de lire le moindre octet du corps.
    await store.authorize(id, token);

    switch ((method, path.length, path.length > 3 ? path[3] : '')) {
      case ('GET', 3, _):
        final known = _revision(request, HttpHeaders.ifNoneMatchHeader);
        if (known != null && await store.revision(id) == known) {
          response.statusCode = HttpStatus.notModified;
          _etag(response, known);
          return;
        }
        final (revision, bytes) = await store.readVault(id);
        _etag(response, revision);
        _send(response, bytes);
      case ('PUT', 3, _):
        final expected = _required(request);
        await _withBody(request, (body) async {
          _etag(response, await store.writeVault(id, expected, body));
        });
        response.statusCode = HttpStatus.noContent;
      case ('DELETE', 3, _):
        await store.remove(id);
        response.statusCode = HttpStatus.noContent;
      case ('POST', 4, 'wipe'):
        final expected = _required(request);
        await _withBody(request, (body) async {
          _etag(response, await store.wipe(id, expected, body));
        });
        response.statusCode = HttpStatus.noContent;
      case ('GET', 4, 'blobs'):
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(await store.blobIds(id)));
      case ('GET', 5, 'blobs'):
        _send(response, await store.readBlob(id, path[4]));
      case ('PUT', 5, 'blobs'):
        await _withBody(request, (body) => store.writeBlob(id, path[4], body));
        response.statusCode = HttpStatus.noContent;
      case ('DELETE', 5, 'blobs'):
        await store.deleteBlob(id, path[4]);
        response.statusCode = HttpStatus.noContent;
      default:
        throw const Refusal(HttpStatus.methodNotAllowed);
    }
  }

  void _send(HttpResponse response, List<int> bytes) {
    response.headers.contentType = ContentType.binary;
    response.contentLength = bytes.length;
    response.add(bytes);
  }

  /// Reçoit le corps dans un fichier, le passe à [use], puis l'efface s'il n'a
  /// pas été déplacé.
  Future<void> _withBody(
    HttpRequest request,
    Future<void> Function(File body) use,
  ) async {
    if (request.contentLength > maxBody) {
      throw const Refusal(HttpStatus.requestEntityTooLarge);
    }
    final file = store.newTemporary();
    try {
      final sink = file.openWrite();
      var size = 0;
      try {
        await sink.addStream(
          request.timeout(bodyTimeout).map((chunk) {
            size += chunk.length;
            if (size > maxBody) {
              throw const Refusal(HttpStatus.requestEntityTooLarge);
            }
            return chunk;
          }),
        );
        await sink.flush();
      } finally {
        await sink.close();
      }
      await use(file);
    } finally {
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  static String _token(HttpRequest request) {
    final value = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    return value.startsWith('Bearer ') ? value.substring(7) : '';
  }

  static int _required(HttpRequest request) =>
      _revision(request, HttpHeaders.ifMatchHeader) ??
      (throw const Refusal(HttpStatus.preconditionRequired));

  static int? _revision(HttpRequest request, String header) =>
      int.tryParse((request.headers.value(header) ?? '').replaceAll('"', ''));

  static void _etag(HttpResponse response, int revision) =>
      response.headers.set(HttpHeaders.etagHeader, '"$revision"');
}
