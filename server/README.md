# safe-server

Le dépôt qui sert à synchroniser [safe](../README.md). Il range des octets
chiffrés et ne sait pas les lire: ni le nom des fiches, ni leur contenu, ni le
sel du mot de passe.

## Ce qu'il voit

Les adresses IP et les heures de connexion (non enregistrées), la taille
approchée du coffre, le nombre et la taille approchée des pièces jointes. Rien
d'autre. La conception et ses limites:
[docs/superpowers/specs/2026-12-19-safe-sync-design.md](../docs/superpowers/specs/2026-12-19-safe-sync-design.md).

## Installer

Il faut un serveur Linux, un nom de domaine qui pointe dessus, et les ports 80
et 443 ouverts. Le port 8787 ne doit **pas** l'être: il ne parle pas HTTPS et
n'écoute que la boucle locale.

```bash
# Sur une machine qui a Dart, de même architecture que le serveur
cd server
dart pub get
dart compile exe bin/safe_server.dart -o safe-server
# Depuis une autre architecture: ajouter --target-os linux --target-arch arm64

# Sur le serveur
sudo useradd --system --home-dir /var/lib/safe-server --shell /usr/sbin/nologin safe-server
sudo install -m755 safe-server /usr/local/bin/
sudo install -m644 deploy/safe-server.service /etc/systemd/system/
sudo systemctl enable --now safe-server
```

Installer [Caddy](https://caddyserver.com/docs/install), mettre le nom de
domaine dans `deploy/Caddyfile`, le copier dans `/etc/caddy/Caddyfile`, puis
`sudo systemctl reload caddy`.

Vérifier: `curl -i https://sync.example.org/` doit répondre `404`.

### Sans nom de domaine, ou port 443 déjà pris

Caddy 2.11 ou plus récent (dépôt officiel, pas celui d'Ubuntu) sait obtenir un
certificat pour une adresse IP. Il dure six jours et se renouvelle par le port
80, qui doit rester ouvert:

```
https://203.0.113.10:8444 {
	tls {
		issuer acme {
			profile shortlived
			disable_tlsalpn_challenge
		}
	}
	request_body {
		max_size 33MB
	}
	reverse_proxy 127.0.0.1:8787
}
```

Dans l'application, l'adresse est alors `203.0.113.10:8444`. Elle fait partie de
la clef longue: changer d'adresse impose d'effacer du serveur et de recommencer.

## Inviter

```bash
sudo -u safe-server safe-server invite
```

Affiche une invitation valable 7 jours, pour **un** coffre. Elle se saisit dans
Réglages → Synchronisation → Activer avec une invitation. Les autres appareils
de la même personne n'en ont pas besoin: ils utilisent la clef longue.

## Administrer

```bash
sudo -u safe-server safe-server list          # comptes et espace occupé
sudo -u safe-server safe-server remove <id>   # efface un compte
journalctl -u safe-server                     # pannes, sans identifiant ni adresse
```

| Variable | Rôle | Défaut |
|---|---|---|
| `SAFE_DATA` | dossier des données | `/var/lib/safe-server` |
| `SAFE_QUOTA_MB` | espace par compte | `1024` |

## Effacer vraiment

Effacer depuis l'application supprime les fichiers aussitôt. Trois choses
échappent au programme:

- les **sauvegardes et instantanés de l'hébergeur**. Les désactiver pour cette
  machine, ou accepter qu'une copie chiffrée y survive;
- les blocs d'un SSD, qui ne s'effacent pas physiquement à la demande;
- après « Effacer partout », un ordre d'environ 1 Ko, illisible, reste 90 jours
  pour que chaque appareil puisse le recevoir.

Ce qui survit ainsi ne se lit qu'avec la clef longue **et** le mot de passe.

## Après une sauvegarde restaurée

Les appareils refusent une version plus ancienne que la leur et affichent une
erreur. Aucun coffre local n'est touché. Pour repartir: sur l'appareil le plus à
jour, « Effacer du serveur », puis activer avec une nouvelle invitation; sur les
autres, « Déconnecter cet appareil » puis « Rejoindre » avec la nouvelle clef
longue. Les contenus sont réunis.

## Tests

```bash
dart test
```
