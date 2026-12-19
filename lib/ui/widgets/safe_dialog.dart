import 'package:flutter/material.dart';

import '../theme/safe_theme.dart';

/// Le paragraphe de glose de la refonte.
///
/// La même linéale de 13,5 px sur 1,6 que l'écran de déverrouillage, qui est
/// le seul autre endroit où l'application explique quelque chose en plusieurs
/// phrases. [SafeText] ne lui donne pas de nom; le reprendre au caractère près
/// vaut mieux qu'inventer une taille de plus.
const TextStyle safeParagraph = TextStyle(
  fontFamily: safeSans,
  fontWeight: FontWeight.w400,
  fontSize: 13.5,
  height: 1.6,
);

/// La forme commune aux trois boîtes de cet écran.
///
/// Elles gardent leurs mots, leurs clefs et leur ordre — annuler à gauche,
/// valider à droite; seuls la carte du handoff, ses polices et ses deux
/// pilules remplacent l'habillage Material par défaut.
AlertDialog safeDialog(
  BuildContext context, {
  required String title,
  required Widget content,
  required Widget cancel,
  required Widget confirm,
}) {
  final tokens = SafeTokens.of(context);
  return AlertDialog(
    backgroundColor: tokens.cardSurface,
    // Sans quoi Material repose un voile de teinte sur la carte blanche.
    surfaceTintColor: tokens.cardSurface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(SafeMetrics.cardRadius),
    ),
    titleTextStyle: SafeText.wordmark.copyWith(color: tokens.ink),
    contentTextStyle: safeParagraph.copyWith(color: tokens.secondaryText),
    title: Text(title),
    content: content,
    actionsPadding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
    actions: [
      // Les deux pilules côte à côte, à parts égales: `actions` est une
      // `OverflowBar`, qui ne sait pas partager sa largeur — la rangée le
      // fait à sa place, et les libellés sont courts.
      Row(
        children: [
          Expanded(child: cancel),
          const SizedBox(width: 10),
          Expanded(child: confirm),
        ],
      ),
    ],
  );
}

/// Le champ masqué des deux boîtes, dessiné comme celui du déverrouillage.
///
/// Chasse fixe et lettres espacées: c'est un mot de passe qu'on relit
/// caractère par caractère, et le filet remplace la boîte de Material — le
/// handoff ne dessine pas de boîte.
Widget safeField(
  SafeTokens tokens, {
  required Key key,
  required TextEditingController controller,
  required String label,
  bool autofocus = false,
  bool obscure = true,
}) => TextField(
  key: key,
  controller: controller,
  obscureText: obscure,
  // Le dictionnaire du clavier n'a pas à apprendre ce qui se tape ici.
  autocorrect: false,
  enableSuggestions: false,
  autofocus: autofocus,
  style: TextStyle(
    fontFamily: safeMono,
    fontWeight: FontWeight.w500,
    fontSize: 16,
    letterSpacing: obscure ? 2.56 : 0,
    color: tokens.ink,
  ),
  cursorColor: tokens.accent,
  cursorWidth: 2,
  decoration: InputDecoration(
    labelText: label,
    labelStyle: safeParagraph.copyWith(color: tokens.hintText),
    floatingLabelStyle: SafeText.meta.copyWith(color: tokens.tertiaryText),
    enabledBorder: UnderlineInputBorder(
      borderSide: BorderSide(color: tokens.controlBorder, width: 1.5),
    ),
    focusedBorder: UnderlineInputBorder(
      borderSide: BorderSide(color: tokens.ink, width: 1.5),
    ),
  ),
);
