import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safe/model/vault.dart';
import 'package:safe/ui/entry_screen.dart';

import '../support/session_fixture.dart';

/// Une synchronisation peut modifier le coffre pendant qu'une fiche est
/// ouverte. Rien ne doit être écrasé en silence.
void main() {
  testWidgets('une fiche modifiée ailleurs pendant la saisie garde les deux', (
    tester,
  ) async {
    final session = await makeUnlockedSession(keys: ['gmail']);
    await tester.pumpWidget(
      wrapScreen(
        EntryScreen(session: session, entry: session.vault!.entries.single),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Texte brut'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('raw')), 'la mienne');
    await tester.pump();

    await session.mutate(
      (v) => v
          .upsert(VaultEntry.now(key: 'gmail', value: 'la leur'))
          .upsert(VaultEntry.now(key: 'ailleurs', value: 'x')),
      background: true,
    );
    await tester.pump();
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();

    final vault = session.vault!;
    expect(vault.find('gmail')!.value, 'la mienne');
    expect(vault.find('ailleurs'), isNotNull);
    expect(vault.entries.map((e) => e.value), contains('la leur'));
    expect(vault.entries, hasLength(3));
    session.lock();
    await tester.pumpAndSettle();
  });

  testWidgets('une fiche au repos suit le coffre', (tester) async {
    final session = await makeUnlockedSession(keys: ['gmail']);
    await tester.pumpWidget(
      wrapScreen(
        EntryScreen(session: session, entry: session.vault!.entries.single),
      ),
    );
    await session.mutate(
      (v) =>
          v.upsert(VaultEntry.now(key: 'gmail', value: 'note venue ailleurs')),
      background: true,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('note venue ailleurs'), findsWidgets);
    session.lock();
    await tester.pumpAndSettle();
  });
}
