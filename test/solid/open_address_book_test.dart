import 'package:card_organizer/core/solid/address_book.dart';
import 'package:card_organizer/core/solid/pod_client.dart';
import 'package:card_organizer/features/settings/solid_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../sync/sync_helpers.dart';
import 'fake_pod.dart';

/// "Use another address book": finding a book by the address the person pastes.
void main() {
  late FakePod pod;
  late AddressBooks books;

  setUp(() {
    pod = FakePod(World())..seedBook();
    // A second book in a folder CardKeep would never look in, titled with dct.
    pod.put('${FakePod.root}work/clients/index.ttl', '''
@prefix vcard: <http://www.w3.org/2006/vcard/ns#>.
@prefix dct: <http://purl.org/dc/terms/>.
<#this> a vcard:AddressBook; dct:title "Clients".
''');
    pod.put('${FakePod.root}notes/todo.ttl', '<#a> <http://example.org/p> "not a book".');
    pod.put('${FakePod.root}notes/page.html', '<!doctype html><p>hello</p>');
    books = AddressBooks(pod.podClient(), pod.client);
  });

  test('takes the folder, the folder without its slash, the index or the book itself', () async {
    const want = '${FakePod.root}work/clients/index.ttl#this';
    for (final typed in [
      '${FakePod.root}work/clients/',
      '${FakePod.root}work/clients',
      '${FakePod.root}work/clients/index.ttl',
      '  ${FakePod.root}work/clients/index.ttl#this ',
    ]) {
      final b = await books.open(typed);
      expect(b.url, want, reason: typed);
      expect(b.title, 'Clients');
      expect(b.folder, '${FakePod.root}work/clients/');
    }
    expect((await books.open(FakePod.folder)).title, 'Contacts', reason: 'dc:title, as SolidOS writes it');
  });

  test('says plainly when the address is not an address book', () async {
    Future<String> problem(String typed) async {
      try {
        await books.open(typed);
      } on PodException catch (e) {
        return e.message;
      }
      fail('$typed was taken as an address book');
    }

    expect(await problem('contacts'), contains('https://'));
    expect(await problem('ftp://pod.example/alice/contacts/'), contains('https://'));
    expect(await problem('${FakePod.root}nowhere/'), contains('There is no address book at'));
    expect(await problem('${FakePod.root}notes/todo.ttl'), contains('There is no address book at'));
    expect(await problem('${FakePod.root}notes/page.html'), contains('There is no address book at'));
  });

  testWidgets('the dialog hands back what was pasted, and Cancel hands back nothing', (tester) async {
    String? got = 'untouched';
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                got = await showDialog<String>(context: context, builder: (_) => const AddressBookAddressDialog()),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final use = find.widgetWithText(FilledButton, 'Use this');
    expect(tester.widget<FilledButton>(use).onPressed, isNull, reason: 'nothing typed yet');
    await tester.enterText(find.byType(TextField), ' https://pod.example/alice/work/clients/ ');
    await tester.pump();
    await tester.tap(use);
    await tester.pumpAndSettle();
    expect(got, 'https://pod.example/alice/work/clients/');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(got, isNull);
  });
}
