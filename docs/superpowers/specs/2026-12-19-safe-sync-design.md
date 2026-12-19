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

Le contenu du type 1 est une version du coffre ou un **ordre d'effacement**,
scellé par la clef du mot de passe maître:

```
8   magic "SAFEVER1" (version) ou "SAFEWIP1" (ordre)
62  en-tête de coffre (paramètres Argon2id, sel, nonce)
n   XChaCha20-Poly1305(clef du mot de passe, contenu)
```

Données associées: `magic || en-tête || vaultId || révision`. La révision est
donc authentifiée par le mot de passe aussi: avec la clef longue seule, on ne
peut pas re-publier une vieille version sous un numéro neuf.

- **Version**: nombre d'ancêtres (2 octets), identifiants aléatoires de 16
  octets, celui de cette version d'abord, 1000 au plus, puis le coffre.
- **Ordre**: sa date (8 octets). Refusé au-delà de 91 jours.

État local `sync.safe`, scellé par la clef de session: clef longue, dernière
révision vue, base de fusion, dernier sel publié, clef précédente après un
changement de mot de passe, blobs à effacer du serveur, ascendance de la base. Quand la clef du coffre
change, `sync.safe.next` est écrit d'abord, puis le coffre, puis renommé. Il
porte l'empreinte du fichier coffre qu'il accompagne: après une coupure, le
déverrouillage ne l'adopte que si ce coffre a bien été écrit.

## 5. Fusion

À trois, par fiche, sur `canonicalKey`. Changée d'un côté: ce côté. Changée des
deux: les deux sont gardées, la moins récente sous « nom (conflit date) ».
Supprimée d'un côté et modifiée de l'autre: la modification l'emporte. Pièces
jointes: à trois, par identifiant. Sans base, c'est une union: une suppression
peut revenir, rien ne disparaît.

Une fiche renommée d'un côté et modifiée de l'autre donne deux fiches. Une pièce
jointe supprimée ailleurs, et dont le fichier n'est jamais arrivé sur cet
appareil, n'est pas ranimée par une modification locale du texte: plus personne
n'a le fichier.

Une version reçue dont l'ascendance ne contient pas la dernière vue vient d'une
autre branche (sauvegarde du serveur restaurée, serveur menteur): elle est
fusionnée sans base, donc par union.

Publication par `If-Match`; sur 412, relire, refusionner, recommencer, cinq fois
au plus. Les blobs partent avant le coffre qui les cite.

## 6. Ce que le serveur voit et peut faire

Il voit: adresses IP, heures, tailles approchées, nombre de pièces jointes.
Il peut: refuser le service, perdre sa copie, présenter à un appareil **neuf**
une ancienne version. Un appareil déjà connecté refuse toute révision
antérieure à la dernière qu'il a vue, et fusionne par union une autre branche
(§5).

Après la restauration d'une sauvegarde du serveur, si tous les appareils ont
dépassé la révision restaurée, tous la refusent: rien n'est perdu, mais plus
rien ne se synchronise. Il faut effacer du serveur, puis recommencer avec une
nouvelle invitation.
Il ne peut pas: lire, modifier, ni fabriquer un ordre d'effacement.

Qui détient la clef longue **sans** le mot de passe peut effacer ou remplacer la
copie du serveur, pas la lire, ni altérer les coffres locaux.

## 7. Effacement

- **Du serveur**: coffre, blobs et compte. Les autres appareils reçoivent un 404
  et se disent déconnectés. Un 404 ou un 401 n'efface **jamais** rien.
- **Partout**: l'ordre remplace le coffre, les blobs partent aussitôt. Un
  appareil ne s'efface qu'après avoir authentifié l'ordre avec les deux secrets.
  Celui qui l'envoie ne s'efface qu'une fois l'ordre confirmé; un ordre déjà
  présent est vérifié avant d'être cru.

Limites:

- un ordre parti sans confirmation peut encore prendre effet: le serveur peut
  l'avoir gardé. Il ne vaut que pour sa révision, et devient sans effet sur un
  appareil qui a vu cette révision ou une suivante. L'application le dit;
- l'ordre (environ 1 Ko, illisible) expire après 90 jours; un appareil absent
  plus longtemps n'est pas effacé;
- un appareil n'obéit que **déverrouillé** et connecté: un téléphone volé et
  verrouillé garde son coffre chiffré;
- les fichiers exportés et les instantanés de l'hébergeur sont hors d'atteinte;
- une mémoire flash ne garantit pas l'effacement physique. Il peut rester du
  chiffré, jamais du clair écrit par la synchronisation.
