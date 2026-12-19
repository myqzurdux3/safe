// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class LFr extends L {
  LFr([String locale = 'fr']) : super(locale);

  @override
  String get appTitle => 'safe';

  @override
  String get cancel => 'Annuler';

  @override
  String get delete => 'Supprimer';

  @override
  String get save => 'Enregistrer';

  @override
  String get close => 'Fermer';

  @override
  String get add => 'Ajouter';

  @override
  String get back => 'Retour';

  @override
  String get copy => 'Copier';

  @override
  String get copied => 'Copié';

  @override
  String get copyAction => 'copier';

  @override
  String get copyFailed => 'Copie impossible';

  @override
  String get vaultLocked => 'Coffre verrouillé';

  @override
  String get unlockWelcome => 'Bienvenue.';

  @override
  String get unlockWelcomeBack => 'Content de te revoir.';

  @override
  String get unlockCreateSubtitle =>
      'Ce mot de passe est la seule clef du coffre. S\'il est perdu, il n\'y a aucun moyen de récupérer son contenu.';

  @override
  String get unlockSubtitle => 'Ton coffre est fermé.';

  @override
  String get unlockPasswordHint => 'Mot de passe maître';

  @override
  String get unlockConfirmHint => 'Confirmation';

  @override
  String get unlockCreate => 'Créer le coffre';

  @override
  String get unlockOpen => 'Déverrouiller';

  @override
  String get unlockShow => 'Afficher';

  @override
  String get unlockHide => 'Masquer';

  @override
  String unlockTooShort(int count) {
    return 'Le mot de passe doit faire au moins $count caractères';
  }

  @override
  String get unlockMismatch => 'Les mots de passe ne correspondent pas';

  @override
  String get unlockWrongPassword => 'Mot de passe incorrect';

  @override
  String unlockOpenFailed(String error) {
    return 'Impossible d\'ouvrir le coffre: $error';
  }

  @override
  String unlockAutoLockFooter(String delay) {
    return 'Verrouillage auto après $delay.';
  }

  @override
  String delayMinutes(int count) {
    return '$count min';
  }

  @override
  String delaySeconds(int count) {
    return '$count s';
  }

  @override
  String get tabVault => 'Coffre';

  @override
  String get tabGenerator => 'Générateur';

  @override
  String get homeNewEntry => 'Nouvelle fiche';

  @override
  String get homeLock => 'Verrouiller';

  @override
  String get homeSettings => 'Réglages';

  @override
  String get searchHint => 'Rechercher';

  @override
  String get vaultEmpty => 'Aucune fiche pour l\'instant.';

  @override
  String get searchEmpty => 'Aucun résultat.';

  @override
  String attachmentCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count pièces jointes',
      one: '$count pièce jointe',
    );
    return '$_temp0';
  }

  @override
  String get generatorRegenerate => 'Régénérer';

  @override
  String get generatorLength => 'LONGUEUR';

  @override
  String get generatorHistory => 'GÉNÉRÉ AVANT';

  @override
  String get generatorHistoryNote =>
      'Effacé au verrouillage. Jamais écrit sur le disque.';

  @override
  String get generatorSetLetters => 'Lettres';

  @override
  String get generatorSetDigits => '+ chiffres';

  @override
  String get generatorSetSymbols => '+ symboles';

  @override
  String get entryTabReading => 'Lecture';

  @override
  String get entryTabRaw => 'Texte brut';

  @override
  String get entryRawHint => 'Colle ou tape ici. Tout est accepté.';

  @override
  String get entryEmpty =>
      'Cette fiche est vide.\nPassez en « Texte brut » pour la remplir.';

  @override
  String entryBlockCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count blocs',
      one: '$count bloc',
    );
    return '$_temp0';
  }

  @override
  String entryLineCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lignes',
      one: '$count ligne',
    );
    return '$_temp0';
  }

  @override
  String get entryCopyBlock => 'copier le bloc';

  @override
  String get entryNameEmpty => 'Le nom ne peut pas être vide';

  @override
  String get entryNameTaken => 'Ce nom existe déjà';

  @override
  String get entrySaveFailed => 'Enregistrement impossible';

  @override
  String get entrySaved => 'Enregistré';

  @override
  String get entryDeleteTitle => 'Supprimer cette fiche ?';

  @override
  String entryDeleteBody(String name) {
    return 'La fiche « $name », son texte et ses pièces jointes seront définitivement retirés du coffre.';
  }

  @override
  String get entryDeleteFailed => 'Suppression impossible';

  @override
  String get newEntryTitle => 'Nouvelle fiche';

  @override
  String get newEntryNameHint => 'Nom de la fiche';

  @override
  String get newEntryBodyHint => 'Colle ou tape ici.\nTout est accepté.';

  @override
  String get newEntryPaste => 'Coller';

  @override
  String get newEntrySaveFailed => 'Enregistrement impossible: réessayez';

  @override
  String get newEntryLockedDiscarded =>
      'Le coffre s\'est verrouillé: la saisie a été effacée';

  @override
  String get newEntryLockedNotSaved =>
      'Le coffre s\'est verrouillé: rien n\'a été enregistré';

  @override
  String get syntaxLink => 'Syntaxe';

  @override
  String get syntaxUnderstood => 'Compris';

  @override
  String get syntaxOpensBlock => 'ouvre un bloc';

  @override
  String get syntaxEmptyLine => '(ligne vide)';

  @override
  String get syntaxClosesBlock => 'le referme';

  @override
  String get syntaxPlainText => 'texte seul';

  @override
  String get syntaxStaysComment => 'reste un commentaire, à sa place';

  @override
  String get discardTitle => 'Abandonner les modifications ?';

  @override
  String get discardBody => 'La saisie en cours ne sera pas enregistrée.';

  @override
  String get discardKeepEditing => 'Continuer la saisie';

  @override
  String get discardConfirm => 'Abandonner';

  @override
  String get attachmentsTitle => 'Pièces jointes';

  @override
  String get attachmentsSaveFirst =>
      'Enregistrez l\'entrée pour pouvoir y joindre des photos ou des documents.';

  @override
  String attachmentsEmpty(String size) {
    return 'Aucune pièce jointe. Maximum $size par fichier.';
  }

  @override
  String get attachmentAdd => 'Pièce jointe';

  @override
  String attachmentTooBig(String size, String max) {
    return 'Fichier trop gros ($size); maximum $max';
  }

  @override
  String get attachmentAddFailed => 'Impossible de joindre ce fichier';

  @override
  String get attachmentReadFailed =>
      'Lecture impossible: pièce jointe absente ou coffre verrouillé';

  @override
  String get attachmentUnreadable =>
      'Illisible: fichier absent, ou chiffré par un ancien mot de passe';

  @override
  String attachmentSavedPlain(String path) {
    return 'Enregistré en clair dans $path';
  }

  @override
  String get attachmentExportFailed =>
      'Export impossible: pièce jointe absente ou coffre verrouillé';

  @override
  String get attachmentDeleteTitle => 'Supprimer cette pièce jointe ?';

  @override
  String attachmentDeleteBody(String name) {
    return '« $name » sera effacée définitivement.';
  }

  @override
  String get attachmentDeleteFailed =>
      'Suppression impossible: le coffre s\'est peut-être verrouillé';

  @override
  String attachmentExportLabel(String name) {
    return 'Exporter « $name » en clair';
  }

  @override
  String attachmentDeleteLabel(String name) {
    return 'Supprimer « $name »';
  }

  @override
  String sizeBytes(int count) {
    return '$count o';
  }

  @override
  String sizeKilobytes(double value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPatternDigits(
          locale: localeName,
          decimalDigits: 1,
        );
    final String valueString = valueNumberFormat.format(value);

    return '$valueString ko';
  }

  @override
  String sizeMegabytes(double value) {
    final intl.NumberFormat valueNumberFormat =
        intl.NumberFormat.decimalPatternDigits(
          locale: localeName,
          decimalDigits: 1,
        );
    final String valueString = valueNumberFormat.format(value);

    return '$valueString Mo';
  }

  @override
  String get settingsTitle => 'Réglages';

  @override
  String get settingsChangePassword => 'Changer le mot de passe maître';

  @override
  String get settingsChangePasswordSubtitle =>
      'Le coffre est entièrement ré-chiffré';

  @override
  String get settingsLockNow => 'Verrouiller maintenant';

  @override
  String get settingsLockNowSubtitle =>
      'Referme le coffre et efface la clef de la mémoire';

  @override
  String get settingsAutoLock => 'Verrouillage automatique';

  @override
  String settingsAutoLockSubtitle(String delay) {
    return 'Après $delay sans activité';
  }

  @override
  String get settingsLanguage => 'Langue';

  @override
  String get settingsLanguageSubtitle => 'Suit la langue de l\'appareil';

  @override
  String get settingsLanguageForced =>
      'Choisie, quelle que soit celle de l\'appareil';

  @override
  String get settingsLanguageSystem => 'Système';

  @override
  String get settingsBlockScreenshots => 'Bloquer les captures d\'écran';

  @override
  String get settingsBlockScreenshotsOn =>
      'Captures d\'écran refusées, et vignette vide dans les applications récentes';

  @override
  String get settingsBlockScreenshotsOff =>
      'Captures d\'écran autorisées: le contenu du coffre apparaîtra aussi dans les applications récentes';

  @override
  String get settingsBlockRefused =>
      'Blocage refusé par le système: les captures restent possibles';

  @override
  String get settingsNotSaved =>
      'Réglage non enregistré: le fichier n\'a pas pu être écrit';

  @override
  String get settingsRestore => 'Restaurer la sauvegarde précédente';

  @override
  String get settingsRestoreSubtitle =>
      'Revient à l\'état d\'avant la dernière modification';

  @override
  String get settingsExport => 'Exporter le coffre';

  @override
  String get settingsExportSubtitle =>
      'Fichier chiffré: inutilisable sans le mot de passe. Les pièces jointes ne sont pas incluses';

  @override
  String get settingsImport => 'Importer un coffre';

  @override
  String get settingsImportSubtitle =>
      'Remplace le coffre actuel après vérification';

  @override
  String get settingsNote =>
      'Le mot de passe maître ne peut pas être récupéré. Gardez une copie exportée du coffre en lieu sûr: elle reste chiffrée.\n\nL\'export ne contient que le nom et le texte de chaque fiche. Les pièces jointes vivent dans des fichiers séparés: exportez-les une par une depuis la fiche concernée.';

  @override
  String get settingsPasswordChanged => 'Mot de passe maître changé';

  @override
  String get settingsChangeFailed =>
      'Changement impossible: le coffre n\'a pas pu être ré-chiffré';

  @override
  String get settingsNewPasswordTitle => 'Nouveau mot de passe maître';

  @override
  String get settingsNewPasswordHint => 'Nouveau mot de passe';

  @override
  String get settingsConfirmHint => 'Confirmation';

  @override
  String get settingsChange => 'Changer';

  @override
  String settingsPasswordTooShort(int count) {
    return 'Au moins $count caractères';
  }

  @override
  String get settingsNoBackup =>
      'Aucune sauvegarde exploitable à côté du coffre';

  @override
  String get settingsRestoreTitle => 'Restaurer la sauvegarde ?';

  @override
  String settingsRestoreBody(int backup, int current) {
    return 'La sauvegarde contient $backup entrée(s); le coffre actuel en a $current.\n\nLe coffre actuel devient à son tour la sauvegarde: cette opération est donc annulable en la refaisant.\n\nLes pièces jointes ne sont pas concernées; celles qui ne seraient plus référencées partent dans le dossier des orphelins.';
  }

  @override
  String get settingsRestored => 'Sauvegarde restaurée';

  @override
  String get settingsRestoreFailed =>
      'Restauration impossible: la sauvegarde n\'a pas pu être lue';

  @override
  String get settingsExportSave => 'Enregistrer un fichier';

  @override
  String get settingsExportSaveSubtitle => 'Tu choisis le dossier';

  @override
  String get settingsExportShare => 'Partager';

  @override
  String get settingsExportShareSubtitle =>
      'Passer le fichier à une application';

  @override
  String settingsExported(String name) {
    return 'Coffre exporté vers $name';
  }

  @override
  String get settingsExportFailed =>
      'Export impossible: le fichier n\'a pas pu être écrit';

  @override
  String get settingsImportPasswordTitle => 'Mot de passe du coffre importé';

  @override
  String get settingsImportPasswordHint => 'Mot de passe';

  @override
  String get settingsImported =>
      'Coffre importé — déverrouillez-le avec son mot de passe';

  @override
  String get settingsImportNotAVault => 'Ce fichier n\'est pas un coffre safe';

  @override
  String get settingsImportWrongPassword =>
      'Import refusé: mot de passe incorrect ou fichier abîmé';

  @override
  String get settingsImportFailed =>
      'Import impossible: le coffre n\'a pas pu être remplacé';

  @override
  String get syncTitle => 'Synchronisation';

  @override
  String get syncOff => 'Éteinte: rien ne quitte cet appareil';

  @override
  String get syncSyncing => 'Synchronisation en cours…';

  @override
  String get syncUpToDate => 'À jour';

  @override
  String get syncOffline =>
      'Serveur injoignable; le coffre local marche normalement';

  @override
  String get syncNeedsPassword =>
      'Le mot de passe maître a changé sur un autre appareil';

  @override
  String get syncDisconnected =>
      'Le serveur ne connaît plus ce coffre. Rien n\'est effacé ici';

  @override
  String get syncRejected =>
      'Contenu refusé: le serveur présente une version altérée ou périmée';

  @override
  String get syncFull => 'Plus de place sur le serveur';

  @override
  String get syncFailed => 'La synchronisation a échoué';

  @override
  String get syncIntro =>
      'Garde le même coffre sur plusieurs appareils, par un serveur que tu héberges ou auquel on t\'a invité.\n\nTout est chiffré avant de partir. Le serveur voit seulement des adresses IP, des heures, des tailles approchées et le nombre de pièces jointes.';

  @override
  String get syncSetUp => 'Activer avec une invitation';

  @override
  String get syncJoin => 'Rejoindre avec une clef longue';

  @override
  String get syncJoinExisting => 'J\'ai déjà un coffre synchronisé';

  @override
  String get syncHost => 'Adresse du serveur';

  @override
  String get syncInvite => 'Invitation';

  @override
  String get syncActivate => 'Activer';

  @override
  String get syncLongKey => 'Clef longue';

  @override
  String get syncMasterPassword => 'Mot de passe maître';

  @override
  String get syncSetUpBody =>
      'Le coffre et ses pièces jointes seront envoyés, chiffrés, à ce serveur.';

  @override
  String get syncJoinBody =>
      'Le mot de passe demandé est celui du coffre synchronisé.';

  @override
  String get syncJoinMergeBody =>
      'Le contenu de cet appareil et celui du coffre synchronisé seront réunis. Deux fiches de même nom qui diffèrent sont gardées toutes les deux.\n\nLe mot de passe maître du coffre synchronisé deviendra celui de cet appareil. Pour garder une copie de l\'état actuel, exporte d\'abord le coffre.';

  @override
  String get syncJoinConfirm => 'Rejoindre';

  @override
  String get syncNow => 'Synchroniser maintenant';

  @override
  String syncLast(String time) {
    return 'Dernière synchronisation à $time';
  }

  @override
  String get syncShowKey => 'Afficher la clef longue';

  @override
  String get syncShowKeySubtitle => 'Pour connecter un autre appareil';

  @override
  String get syncKeyBody =>
      'À coller sur l\'autre appareil, avec le mot de passe maître. Sans lui, cette clef ne permet pas de lire le coffre, mais elle permet d\'effacer la copie du serveur.';

  @override
  String get syncKeyCopy => 'Copier';

  @override
  String get syncEnterPassword => 'Entrer le nouveau mot de passe';

  @override
  String get syncEnterPasswordBody =>
      'Le mot de passe choisi sur l\'autre appareil deviendra aussi celui de cet appareil.';

  @override
  String get syncValidate => 'Valider';

  @override
  String get syncDisconnect => 'Déconnecter cet appareil';

  @override
  String get syncDisconnectSubtitle => 'Le coffre reste ici et sur le serveur';

  @override
  String get syncDisconnectBody =>
      'Cet appareil oubliera la clef longue. Sans elle, notée ailleurs ou gardée par un autre appareil, la copie du serveur ne pourra plus être rejointe.';

  @override
  String get syncEraseServer => 'Effacer du serveur';

  @override
  String get syncEraseServerSubtitle => 'Les coffres restent sur les appareils';

  @override
  String get syncEraseServerBody =>
      'Le coffre, les pièces jointes et le compte sont effacés du serveur. Aucun appareil ne perd son coffre.\n\nLes sauvegardes que l\'hébergeur aurait faites sont hors d\'atteinte; elles restent illisibles sans la clef longue et le mot de passe.';

  @override
  String get syncServerErased => 'Effacé du serveur';

  @override
  String get syncEraseAll => 'Effacer partout';

  @override
  String get syncEraseAllSubtitle => 'Serveur, cet appareil et tous les autres';

  @override
  String get syncEraseAllBody =>
      'Définitif. Le coffre est détruit sur le serveur, sur cet appareil, et sur chaque autre appareil la prochaine fois qu\'il sera déverrouillé et connecté, dans les 90 jours.\n\nUn téléphone perdu et resté verrouillé garde son coffre chiffré. Les fichiers exportés ne sont pas atteints.';

  @override
  String get syncEraseWord => 'EFFACER';

  @override
  String syncEraseWordHint(String word) {
    return 'Taper $word';
  }

  @override
  String syncEraseWordWrong(String word) {
    return 'Taper $word pour confirmer';
  }

  @override
  String get syncErase => 'Effacer';

  @override
  String get syncEraseOnlyHereBody =>
      'Le serveur ne peut pas transmettre l\'ordre: il ne connaît plus ce coffre, ou présente un contenu refusé. Les autres appareils ne seront pas effacés. Effacer celui-ci seulement ?';

  @override
  String get syncEraseOnlyHere => 'Effacer ici';

  @override
  String get syncErrorPassword => 'Mot de passe incorrect';

  @override
  String get syncErrorKey => 'Clef longue mal recopiée ou incomplète';

  @override
  String get syncErrorHost => 'Adresse invalide. Exemple: sync.exemple.fr';

  @override
  String get syncErrorInvite =>
      'Invitation refusée: fausse, périmée ou déjà utilisée';

  @override
  String get syncErrorNotFound => 'Le serveur ne connaît pas ce coffre';

  @override
  String get syncErrorErased => 'Ce coffre a été effacé partout';

  @override
  String get syncErrorThrottled => 'Trop d\'essais. Réessayer dans dix minutes';

  @override
  String get syncErrorOffline => 'Serveur injoignable: rien n\'a été changé';

  @override
  String get syncErrorUncertain =>
      'Ordre envoyé, mais sans confirmation. Rien n\'est effacé ici pour l\'instant; l\'ordre a pu atteindre le serveur et peut encore effacer tous les appareils. Réessayer pour le confirmer. Pour garder le coffre, l\'exporter maintenant';

  @override
  String get syncErrorFailed => 'Échec: rien n\'a été confirmé';

  @override
  String get settingsImportedSyncOff =>
      'Coffre importé, synchronisation coupée sur cet appareil. Déverrouiller avec le mot de passe du coffre importé';
}
