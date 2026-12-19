import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

import '../model/vault.dart';

/// Levée quand le déchiffrement échoue.
///
/// Un tag AEAD invalide ne dit pas *pourquoi* il est invalide: mauvais mot de
/// passe ou fichier altéré donnent la même erreur, et l'interface ne doit pas
/// prétendre distinguer les deux.
class WrongPasswordException implements Exception {
  const WrongPasswordException();

  @override
  String toString() => 'WrongPasswordException';
}

/// Paramètres de dérivation Argon2id, stockés dans l'en-tête du fichier pour
/// qu'un coffre ancien reste lisible après un durcissement des valeurs par
/// défaut.
class KdfParams {
  const KdfParams({required this.opsLimit, required this.memLimit});

  /// 3 passes sur 128 Mio: résistance mémoire réelle, sans l'allocation de
  /// 256 Mio du preset `moderate` de libsodium qui expose l'app à une mise à
  /// mort par Android sur appareil bas de gamme.
  static const KdfParams defaults = KdfParams(
    opsLimit: 3,
    memLimit: 128 * 1024 * 1024,
  );

  final int opsLimit;
  final int memLimit;
}

/// En-tête en clair du fichier coffre, également utilisé comme données
/// associées de l'AEAD: le modifier invalide le tag.
class VaultHeader {
  const VaultHeader({
    required this.version,
    required this.params,
    required this.salt,
    required this.nonce,
  });

  /// Relit l'en-tête des [bytes] d'un fichier coffre.
  ///
  /// Lève une [FormatException] si le fichier est trop court, si le magic ne
  /// correspond pas, ou si la version ou l'identifiant de KDF sont inconnus.
  factory VaultHeader.parse(Uint8List bytes) {
    if (bytes.length < length + 16) {
      throw const FormatException('Fichier coffre tronqué');
    }
    final magicBytes = bytes.sublist(0, magic.length);
    if (utf8.decode(magicBytes, allowMalformed: true) != magic) {
      throw const FormatException('Ce fichier n\'est pas un coffre safe');
    }
    final view = ByteData.sublistView(bytes, 0, length);
    final version = view.getUint8(8);
    if (version != formatVersion) {
      throw FormatException('Version de coffre inconnue: $version');
    }
    final kdfId = view.getUint8(9);
    if (kdfId != argon2idKdfId) {
      throw FormatException('Fonction de dérivation inconnue: $kdfId');
    }
    final opsLimit = view.getUint32(10, Endian.little);
    final memLimit = view.getUint64(14, Endian.little);
    // Les paramètres viennent d'un fichier qui peut être hostile: sans bornes,
    // un memLimit de plusieurs Tio ferait tomber l'app à la simple ouverture.
    if (opsLimit < minOpsLimit || opsLimit > maxOpsLimit) {
      throw FormatException('Paramètre opsLimit hors bornes: $opsLimit');
    }
    if (memLimit < minMemLimit || memLimit > maxMemLimit) {
      throw FormatException('Paramètre memLimit hors bornes: $memLimit');
    }
    return VaultHeader(
      version: version,
      params: KdfParams(opsLimit: opsLimit, memLimit: memLimit),
      salt: Uint8List.sublistView(bytes, 22, 38),
      nonce: Uint8List.sublistView(bytes, 38, length),
    );
  }

  static const String magic = 'SAFEVLT1';
  static const int formatVersion = 1;
  static const int argon2idKdfId = 1;
  static const int saltLength = 16;
  static const int nonceLength = 24;

  /// 8 magic + 1 version + 1 kdf + 4 opsLimit + 8 memLimit, puis sel et nonce.
  ///
  /// Calculée, pas écrite en dur: une taille figée dériverait silencieusement
  /// de la disposition réelle des champs si l'une d'elles changeait.
  static const int length = 22 + saltLength + nonceLength;

  /// Bornes acceptées pour les paramètres lus dans un fichier.
  ///
  /// Argon2id tourne avec les paramètres du fichier **avant** que le tag AEAD
  /// ne soit vérifié: un fichier hostile pourrait donc demander une allocation
  /// qui tue le processus à la simple tentative d'ouverture. Le plafond est
  /// celui qu'un téléphone modeste encaisse, pas celui que la bibliothèque
  /// accepte — le double du défaut, ce qui laisse de la marge pour un
  /// durcissement futur du format.
  static const int minOpsLimit = 1;
  static const int maxOpsLimit = 8;
  static const int minMemLimit = 8 * 1024 * 1024;
  static const int maxMemLimit = 256 * 1024 * 1024;

  final int version;
  final KdfParams params;
  final Uint8List salt;
  final Uint8List nonce;

  /// Rend les octets de l'en-tête, tels qu'écrits en tête de fichier.
  Uint8List toBytes() {
    final bytes = Uint8List(length);
    bytes.setRange(0, magic.length, utf8.encode(magic));
    final view = ByteData.sublistView(bytes);
    view.setUint8(8, version);
    view.setUint8(9, argon2idKdfId);
    view.setUint32(10, params.opsLimit, Endian.little);
    view.setUint64(14, params.memLimit, Endian.little);
    bytes.setRange(22, 38, salt);
    bytes.setRange(38, length, nonce);
    return bytes;
  }
}

/// En-tête d'une pièce jointe chiffrée.
///
/// Plus court que celui du coffre: la clé vient de la session, il n'y a donc ni
/// sel ni paramètres de dérivation à transporter. Le magic distinct empêche de
/// confondre un blob avec un coffre.
class BlobHeader {
  const BlobHeader({required this.nonce});

  /// Relit l'en-tête des [bytes] d'un blob.
  factory BlobHeader.parse(Uint8List bytes) {
    if (bytes.length < length + 16) {
      throw const FormatException('Pièce jointe tronquée');
    }
    if (utf8.decode(bytes.sublist(0, magic.length), allowMalformed: true) !=
        magic) {
      throw const FormatException(
        'Ce fichier n\'est pas une pièce jointe safe',
      );
    }
    final version = bytes[8];
    if (version != formatVersion) {
      throw FormatException('Version de pièce jointe inconnue: $version');
    }
    return BlobHeader(nonce: Uint8List.sublistView(bytes, 9, length));
  }

  static const String magic = 'SAFEBLB1';
  static const int formatVersion = 1;

  /// 8 magic + 1 version + 24 nonce.
  static const int length = 33;

  final Uint8List nonce;

  Uint8List toBytes() {
    final bytes = Uint8List(length);
    bytes.setRange(0, magic.length, utf8.encode(magic));
    bytes[8] = formatVersion;
    bytes.setRange(9, length, nonce);
    return bytes;
  }
}

/// Dérivation exécutée dans un isolat neuf.
///
/// Fonction de premier niveau: `Isolate.run` ne peut pas emporter d'objet natif,
/// donc libsodium est ré-initialisée ici. Le coût de cette initialisation est
/// négligeable devant celui d'Argon2id.
Future<Uint8List> _deriveInIsolate(
  String password,
  Uint8List salt,
  int opsLimit,
  int memLimit,
  int outLen,
) async {
  final sodium = await SodiumSumoInit.init();
  final passwordBytes = Int8List.fromList(utf8.encode(password));
  final SecureKey key;
  try {
    key = sodium.crypto.pwhash(
      outLen: outLen,
      password: passwordBytes,
      salt: salt,
      opsLimit: opsLimit,
      memLimit: memLimit,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );
  } finally {
    passwordBytes.fillRange(0, passwordBytes.length, 0);
  }
  try {
    return key.extractBytes();
  } finally {
    key.dispose();
  }
}

/// Chiffrement du coffre: Argon2id pour la dérivation, XChaCha20-Poly1305 pour
/// le contenu.
///
/// Ne touche jamais au disque: elle prend et rend des octets. C'est ce qui la
/// rend testable sans système de fichiers, et lisible d'un seul tenant.
class VaultCrypto {
  VaultCrypto(this._sodium, {this.useIsolate = true});

  final SodiumSumo _sodium;

  /// Dériver dans un isolat séparé, plutôt que sur place.
  ///
  /// `false` dans les tests de widgets: ils tournent sous une horloge simulée où
  /// un isolat ne rend jamais sa réponse. Le chemin isolat a ses propres tests,
  /// qui vérifient qu'il produit exactement la même clé.
  final bool useIsolate;

  Aead get _aead => _sodium.crypto.aeadXChaCha20Poly1305IETF;

  /// Tire un sel neuf pour une dérivation.
  Uint8List newSalt() => _sodium.randombytes.buf(VaultHeader.saltLength);

  /// Tire un identifiant de pièce jointe: 16 octets aléatoires en hexadécimal.
  ///
  /// Aléatoire et non dérivé du nom de fichier: le nom d'une pièce jointe est
  /// un secret, il ne doit pas se retrouver dans un nom de fichier en clair.
  String newBlobId() => _sodium.randombytes
      .buf(16)
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();

  /// Tire la clef propre à une pièce jointe, en base64.
  String newContentKey() =>
      base64.encode(_sodium.randombytes.buf(_aead.keyBytes));

  /// Chiffre une pièce jointe avec sa propre clef.
  Uint8List sealAttachment(Uint8List plaintext, String contentKey) =>
      _withContentKey(contentKey, (key) => sealBytes(plaintext, key));

  /// Déchiffre une pièce jointe avec sa propre clef. Mêmes erreurs que
  /// [openBytes].
  Uint8List openAttachment(Uint8List blobBytes, String contentKey) =>
      _withContentKey(contentKey, (key) => openBytes(blobBytes, key));

  T _withContentKey<T>(String contentKey, T Function(SecureKey key) action) {
    final raw = base64.decode(contentKey);
    final SecureKey key;
    try {
      key = SecureKey.fromList(_sodium, raw);
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
    try {
      return action(key);
    } finally {
      key.dispose();
    }
  }

  /// Dérive la clé de chiffrement à partir du mot de passe maître.
  ///
  /// Opération volontairement coûteuse: c'est elle qui protège un fichier volé.
  SecureKey deriveKey(String password, Uint8List salt, KdfParams params) {
    final passwordBytes = Int8List.fromList(utf8.encode(password));
    try {
      return _sodium.crypto.pwhash(
        outLen: _aead.keyBytes,
        password: passwordBytes,
        salt: salt,
        opsLimit: params.opsLimit,
        memLimit: params.memLimit,
        alg: CryptoPwhashAlgorithm.argon2id13,
      );
    } finally {
      passwordBytes.fillRange(0, passwordBytes.length, 0);
    }
  }

  /// Dérive la clé sans bloquer l'isolat appelant.
  ///
  /// Argon2id à 128 Mio sur 3 passes prend de l'ordre d'une seconde et alloue
  /// 128 Mio: exécuté sur l'isolat qui dessine l'interface, il gèle l'écran et
  /// expose l'application à une mise à mort pour non-réponse par Android.
  ///
  /// Contrepartie assumée: les 32 octets de la clé traversent un port de
  /// message, donc du tas ordinaire, avant d'être recopiés dans la mémoire
  /// verrouillée d'une [SecureKey]. Le tampon de transit est remis à zéro juste
  /// après; sa copie côté isolat, elle, n'est pas effaçable. Rester sur l'isolat
  /// d'interface évitait cette exposition, au prix d'un gel d'une seconde à
  /// chaque déverrouillage — et d'un risque d'arrêt forcé pendant une écriture.
  Future<SecureKey> deriveKeyAsync(
    String password,
    Uint8List salt,
    KdfParams params,
  ) async {
    if (!useIsolate) {
      return deriveKey(password, salt, params);
    }
    final opsLimit = params.opsLimit;
    final memLimit = params.memLimit;
    final outLen = _aead.keyBytes;
    final raw = await Isolate.run(
      () => _deriveInIsolate(password, salt, opsLimit, memLimit, outLen),
    );
    try {
      return SecureKey.fromList(_sodium, raw);
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
  }

  /// Chiffre [vault] avec une clé déjà dérivée, en réutilisant [salt] et
  /// [params] pour l'en-tête. Un nonce neuf est tiré à chaque appel.
  Uint8List seal(Vault vault, SecureKey key, Uint8List salt, KdfParams params) {
    final header = VaultHeader(
      version: VaultHeader.formatVersion,
      params: params,
      salt: salt,
      nonce: _sodium.randombytes.buf(_aead.nonceBytes),
    );
    final headerBytes = header.toBytes();
    final plaintext = vault.toBytes();
    try {
      final cipherText = _aead.encrypt(
        message: plaintext,
        nonce: header.nonce,
        key: key,
        additionalData: headerBytes,
      );
      return Uint8List(headerBytes.length + cipherText.length)
        ..setRange(0, headerBytes.length, headerBytes)
        ..setRange(
          headerBytes.length,
          headerBytes.length + cipherText.length,
          cipherText,
        );
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
    }
  }

  /// Chiffre le contenu d'une pièce jointe avec [key].
  ///
  /// Chaque appel tire son propre nonce; l'en-tête sert de données associées,
  /// comme pour le coffre.
  Uint8List sealBytes(Uint8List plaintext, SecureKey key) {
    final header = BlobHeader(nonce: _sodium.randombytes.buf(_aead.nonceBytes));
    final headerBytes = header.toBytes();
    final cipherText = _aead.encrypt(
      message: plaintext,
      nonce: header.nonce,
      key: key,
      additionalData: headerBytes,
    );
    return Uint8List(headerBytes.length + cipherText.length)
      ..setRange(0, headerBytes.length, headerBytes)
      ..setRange(
        headerBytes.length,
        headerBytes.length + cipherText.length,
        cipherText,
      );
  }

  /// Déchiffre une pièce jointe.
  ///
  /// Lève [FormatException] si le fichier n'est pas une pièce jointe lisible,
  /// et [WrongPasswordException] si la clé ne convient pas ou si le contenu a
  /// été altéré.
  Uint8List openBytes(Uint8List blobBytes, SecureKey key) {
    final header = BlobHeader.parse(blobBytes);
    try {
      return _aead.decrypt(
        cipherText: Uint8List.sublistView(blobBytes, BlobHeader.length),
        nonce: header.nonce,
        key: key,
        additionalData: Uint8List.sublistView(blobBytes, 0, BlobHeader.length),
      );
    } on SodiumException {
      throw const WrongPasswordException();
    }
  }

  /// Scelle [plaintext] sous un [magic] de huit caractères.
  ///
  /// Le magic et [context] sont authentifiés: un objet scellé pour un usage ne
  /// s'ouvre pas pour un autre. Format: magic, nonce, chiffré.
  Uint8List sealLabeled(
    Uint8List plaintext,
    SecureKey key, {
    required String magic,
    Uint8List? context,
  }) {
    final label = utf8.encode(magic);
    final nonce = _sodium.randombytes.buf(_aead.nonceBytes);
    final cipherText = _aead.encrypt(
      message: plaintext,
      nonce: nonce,
      key: key,
      additionalData: Uint8List.fromList([...label, ...?context]),
    );
    return (BytesBuilder(copy: false)
          ..add(label)
          ..add(nonce)
          ..add(cipherText))
        .toBytes();
  }

  /// Ouvre ce que [sealLabeled] a scellé. Lève [FormatException] si ce n'en est
  /// pas, [WrongPasswordException] si la clef ou le contexte ne convient pas.
  Uint8List openLabeled(
    Uint8List bytes,
    SecureKey key, {
    required String magic,
    Uint8List? context,
  }) {
    final label = utf8.encode(magic);
    final start = label.length + _aead.nonceBytes;
    if (bytes.length < start + _aead.aBytes || !hasMagic(bytes, magic)) {
      throw FormatException('Objet $magic attendu');
    }
    try {
      return _aead.decrypt(
        cipherText: Uint8List.sublistView(bytes, start),
        nonce: Uint8List.sublistView(bytes, label.length, start),
        key: key,
        additionalData: Uint8List.fromList([...label, ...?context]),
      );
    } on SodiumException {
      throw const WrongPasswordException();
    }
  }

  /// Scelle [plaintext] par la clef du mot de passe, avec l'en-tête de coffre.
  ///
  /// L'en-tête permet à un appareil resté à l'ancien mot de passe de dériver la
  /// bonne clef. [magic] et [context] sont authentifiés avec lui.
  Uint8List sealWithHeader(
    Uint8List plaintext,
    SecureKey key,
    Uint8List salt,
    KdfParams params, {
    required String magic,
    required Uint8List context,
  }) {
    final header = VaultHeader(
      version: VaultHeader.formatVersion,
      params: params,
      salt: salt,
      nonce: _sodium.randombytes.buf(_aead.nonceBytes),
    );
    final clear = Uint8List.fromList([
      ...utf8.encode(magic),
      ...header.toBytes(),
    ]);
    try {
      return (BytesBuilder(copy: false)
            ..add(clear)
            ..add(
              _aead.encrypt(
                message: plaintext,
                nonce: header.nonce,
                key: key,
                additionalData: Uint8List.fromList([...clear, ...context]),
              ),
            ))
          .toBytes();
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
    }
  }

  /// L'en-tête d'un objet scellé par [sealWithHeader].
  static VaultHeader headerOf(Uint8List bytes, String magic) {
    if (!hasMagic(bytes, magic)) {
      throw FormatException('Objet $magic attendu');
    }
    return VaultHeader.parse(Uint8List.sublistView(bytes, magic.length));
  }

  /// Ouvre ce que [sealWithHeader] a scellé. Lève [WrongPasswordException] si
  /// la clef ou le contexte ne convient pas.
  Uint8List openWithHeader(
    Uint8List bytes,
    SecureKey key, {
    required String magic,
    required Uint8List context,
  }) {
    final header = headerOf(bytes, magic);
    final end = magic.length + VaultHeader.length;
    try {
      return _aead.decrypt(
        cipherText: Uint8List.sublistView(bytes, end),
        nonce: header.nonce,
        key: key,
        additionalData: Uint8List.fromList([
          ...bytes.sublist(0, end),
          ...context,
        ]),
      );
    } on SodiumException {
      throw const WrongPasswordException();
    }
  }

  /// Empreinte de [bytes], pour reconnaître un fichier.
  Uint8List fingerprint(Uint8List bytes) =>
      _sodium.crypto.genericHash(message: bytes, outLen: 32);

  SodiumSumo get sodium => _sodium;

  static bool hasMagic(Uint8List bytes, String magic) =>
      bytes.length >= magic.length &&
      utf8.decode(bytes.sublist(0, magic.length), allowMalformed: true) ==
          magic;

  /// Déchiffre un fichier coffre complet.
  ///
  /// Lève [FormatException] si le fichier n'est pas un coffre lisible, et
  /// [WrongPasswordException] si le tag AEAD ne passe pas.
  Vault open(Uint8List fileBytes, String password) {
    final header = VaultHeader.parse(fileBytes);
    final key = deriveKey(password, header.salt, header.params);
    try {
      return openWithKey(fileBytes, key);
    } finally {
      key.dispose();
    }
  }

  /// Déchiffre avec une clé déjà dérivée — évite de repayer Argon2id quand la
  /// session tient déjà la clé.
  Vault openWithKey(Uint8List fileBytes, SecureKey key) {
    final header = VaultHeader.parse(fileBytes);
    final cipherText = Uint8List.sublistView(fileBytes, VaultHeader.length);
    Uint8List plaintext;
    try {
      plaintext = _aead.decrypt(
        cipherText: cipherText,
        nonce: header.nonce,
        key: key,
        additionalData: Uint8List.sublistView(fileBytes, 0, VaultHeader.length),
      );
    } on SodiumException {
      throw const WrongPasswordException();
    }
    try {
      return Vault.fromBytes(plaintext);
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
    }
  }
}
