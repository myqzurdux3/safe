# safe — synchronisation facultative, chiffrée de bout en bout

Date: 2026-12-19
Statut: approuvé par le propriétaire

## 1. But

Garder le même coffre sur plusieurs appareils, en passant par un serveur que le
propriétaire héberge, sans que ce serveur ne puisse jamais lire quoi que ce
soit, et pouvoir tout effacer. La synchronisation est **éteinte par défaut**:
tant qu'on ne l'active pas, l'application n'ouvre aucune connexion.

Décisions du propriétaire:

- un nouvel appareil demande la **clef longue et le mot de passe maître**;
- deux effacements distincts: **le serveur seul**, ou **partout**;
- le serveur accueille le propriétaire et **les personnes qu'il invite**;
- il est joint par un **domaine public en HTTPS**.

Hors périmètre: révoquer un seul appareil, changer la clef longue en un geste
(effacer du serveur puis recommencer avec une nouvelle invitation), QR code,
coffres partagés, synchronisation coffre verrouillé.

## 2. Approches écartées

- **WebDAV, Syncthing, dossier partagé**: aucun code serveur, mais pas
  d'écriture conditionnelle fiable, donc des modifications perdues, et aucun
  ordre d'effacement authentifié.
- **Clef longue seule**: plus simple, mais une seule chaîne photographiée
  ouvrirait tout.
- **Marqueurs de suppression**: évitent de garder une base de fusion, mais
  conservent le nom de ce qui a été supprimé. Contraire au but.

## 3. Clefs

`S` = 32 octets aléatoires, tirés par l'application. La clef longue est
`safe1:<hôte[:port]>:<base32 Crockford de S || contrôle>`, où le contrôle est
les 4 premiers octets de BLAKE2b(`hôte || 0 || S`): une faute de frappe, hôte
compris, est refusée avant toute connexion.

Dérivées de `S` par `crypto_kdf` (contexte `safesync`):

| N° | Taille | Usage |
|---|---|---|
| 1 | 16 | `vaultId`, nom du compte sur le serveur |
| 2 | 32 | `authToken`, présenté au serveur, qui n'en garde que le SHA-256 |
| 3 | 32 | `outerKey`, couche extérieure |

## 4. Formats

Objet envoyé au serveur:

```
8   magic "SAFESYN1"
24  nonce
n   XChaCha20-Poly1305(outerKey, complément(contenu))
```

Données associées: `magic || vaultId || type || idObjet || révision`. `type`
vaut 1 pour le coffre (idObjet nul), 2 pour une pièce jointe (révision nulle).
Le serveur ne peut donc ni intervertir deux objets, ni présenter une version
sous le numéro d'une autre.

Complément: un octet `0x80`, puis des zéros jusqu'à la taille Padmé, 1024
octets au minimum.

Le contenu du type 1 est soit `vault.safe` tel quel, déjà scellé par le mot de
passe maître, soit un **ordre d'effacement**:

```
8   magic "SAFEWIP1"
62  en-tête de coffre (paramètres Argon2id, sel, nonce)
n   XChaCha20-Poly1305(clef du mot de passe, vaultId)
```

État local `sync.safe`, scellé par la clef de session: clef longue, dernière
révision vue, base de fusion, dernier sel publié, clef précédente après un
changement de mot de passe, blobs à effacer du serveur. Pendant un changement
de mot de passe, `sync.safe.next` est écrit d'abord, puis le coffre, puis
renommé; le déverrouillage essaie les deux.

## 5. Fusion

À trois, par fiche, sur `canonicalKey`. Changée d'un côté: ce côté. Changée des
deux: les deux sont gardées, la moins récente sous « nom (conflit date) ».
Supprimée d'un côté et modifiée de l'autre: la modification l'emporte. Pièces
jointes: à trois, par identifiant. Sans base, c'est une union: une suppression
peut revenir, rien ne disparaît.

Publication par `If-Match`; sur 412, relire, refusionner, recommencer, cinq fois
au plus. Les blobs partent avant le coffre qui les cite.

## 6. Ce que le serveur voit et peut faire

Il voit: adresses IP, heures, tailles approchées, nombre de pièces jointes.
Il peut: refuser le service, perdre sa copie, présenter à un appareil **neuf**
une ancienne version. Un appareil déjà connecté refuse toute révision
antérieure à la dernière qu'il a vue.
Il ne peut pas: lire, modifier, ni fabriquer un ordre d'effacement.

Qui détient la clef longue **sans** le mot de passe peut effacer ou remplacer la
copie du serveur, pas la lire, ni altérer les coffres locaux.

## 7. Effacement

- **Du serveur**: coffre, blobs et compte. Les autres appareils reçoivent un 404
  et se disent déconnectés. Un 404 ou un 401 n'efface **jamais** rien.
- **Partout**: l'ordre remplace le coffre, les blobs partent aussitôt. Un
  appareil ne s'efface qu'après avoir authentifié l'ordre avec les deux secrets.

Limites:

- l'ordre (environ 1 Ko, illisible) expire après 90 jours; un appareil absent
  plus longtemps n'est pas effacé;
- un appareil n'obéit que **déverrouillé** et connecté: un téléphone volé et
  verrouillé garde son coffre chiffré;
- les fichiers exportés et les instantanés de l'hébergeur sont hors d'atteinte;
- une mémoire flash ne garantit pas l'effacement physique. Il peut rester du
  chiffré, jamais du clair écrit par la synchronisation.
