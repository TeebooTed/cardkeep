import 'package:card_organizer/core/solid/rdf.dart';
import 'package:flutter_test/flutter_test.dart';

const vcard = 'http://www.w3.org/2006/vcard/ns#';

void main() {
  const base = 'https://pod.example/contacts/Person/a1/index.ttl';

  test('reads a SolidOS contact document', () {
    final g = parseTurtle('''
@prefix : <#>.
@prefix vcard: <http://www.w3.org/2006/vcard/ns#>.
@prefix dct: <http://purl.org/dc/terms/>.
@prefix XML: <http://www.w3.org/2001/XMLSchema#>.

:this
    a vcard:Individual;
    vcard:fn "Dana Reyes";
    vcard:hasEmail :id1612, :id1613;
    vcard:hasTelephone [ a vcard:Cell; vcard:value <tel:+16025550142> ];
    dct:created "2026-12-01T10:00:00Z"^^XML:dateTime;
    vcard:note """Met at the "expo".
Second line""".
:id1612 a vcard:Work; vcard:value <mailto:dana@harborpine.com>.
:id1613 a vcard:Home ; vcard:value <mailto:dana@example.org> .
''', base: base);
    const me = Iri('$base#this');
    expect(g.isA(me, '${vcard}Individual'), isTrue);
    expect(g.text(me, '${vcard}fn'), 'Dana Reyes');
    expect(g.objects(me, '${vcard}hasEmail'), hasLength(2));
    expect(g.text(const Iri('$base#id1612'), '${vcard}value'), 'mailto:dana@harborpine.com');
    final tel = g.object(me, '${vcard}hasTelephone')!;
    expect(tel, isA<BlankNode>());
    expect(g.text(tel, '${vcard}value'), 'tel:+16025550142');
    expect(g.text(me, '${vcard}note'), 'Met at the "expo".\nSecond line');
    expect((g.object(me, 'http://purl.org/dc/terms/created')! as Literal).datatype, xsdDateTime);
  });

  test('relative IRIs, numbers, booleans, languages, escapes, collections, SPARQL-style prefixes', () {
    final g = parseTurtle(r'''
PREFIX ex: <http://ex.org/ns#>
BASE <https://pod.example/contacts/>
<index.ttl#this> ex:count 42; ex:ratio 1.5; ex:big 1e3; ex:neg -7.
<people.ttl> ex:ok true; ex:label "Kontakte"@de, 'single \'quoted\''.
<#x> ex:list (1 "two" <three>); ex:u "café \U0001F600"; ex:tab "a\tb".
[] ex:anon "subject blank".
[ ex:inner "only a blank" ] .
_:b1 ex:name "labelled"; ex:name "again".
<a> ex:empty () ;.
''', base: 'https://pod.example/x/y.ttl');
    const ns = 'http://ex.org/ns#';
    const index = Iri('https://pod.example/contacts/index.ttl#this');
    expect(g.object(index, '${ns}count'), Literal.int(42));
    expect((g.object(index, '${ns}ratio')! as Literal).datatype, xsdDecimal);
    expect((g.object(index, '${ns}big')! as Literal).datatype, xsdDouble);
    expect((g.object(index, '${ns}neg')! as Literal).asInt, -7);
    const people = Iri('https://pod.example/contacts/people.ttl');
    expect((g.object(people, '${ns}ok')! as Literal).lexical, 'true');
    expect(g.objects(people, '${ns}label'), contains(const Literal('Kontakte', lang: 'de')));
    expect(g.objects(people, '${ns}label'), contains(const Literal("single 'quoted'")));
    const x = Iri('https://pod.example/contacts/#x');
    expect(g.text(x, '${ns}u'), 'café 😀');
    expect(g.text(x, '${ns}tab'), 'a\tb');
    final list = g.object(x, '${ns}list')!;
    expect(g.object(list, '${rdfNs}first'), Literal.int(1));
    expect(g.triples.where((t) => t.p.value == '${ns}name'), hasLength(2));
    expect(g.text(const Iri('https://pod.example/contacts/a'), '${ns}empty'), rdfNil);
    expect(g.triples.where((t) => t.p.value == '${ns}inner'), hasLength(1));
  });

  test('what CSS writes for a profile reads back', () {
    final g = parseTurtle('''
@prefix foaf: <http://xmlns.com/foaf/0.1/>.
@prefix solid: <http://www.w3.org/ns/solid/terms#>.

<>
    a foaf:PersonalProfileDocument;
    foaf:primaryTopic <http://localhost:3000/alice/profile/card#me>.

<http://localhost:3000/alice/profile/card#me>
    
    solid:oidcIssuer <http://localhost:3000/>;
    
    a foaf:Person.
''', base: 'http://localhost:3000/alice/profile/card');
    expect(
      g.text(const Iri('http://localhost:3000/alice/profile/card#me'), 'http://www.w3.org/ns/solid/terms#oidcIssuer'),
      'http://localhost:3000/',
    );
  });

  test('writes Turtle that reads back to the same graph', () {
    final g = Graph()
      ..add(const Iri('$base#this'), rdfType, const Iri('${vcard}Individual'))
      ..add(const Iri('$base#this'), '${vcard}fn', const Literal('Ann "Annie" O\'Neil\nline 2\\'))
      ..add(const Iri('$base#this'), '${vcard}hasEmail', const Iri('$base#e1'))
      ..add(const Iri('$base#e1'), '${vcard}value', const Iri('mailto:ann@example.org'))
      ..add(const Iri('$base#this'), 'https://cardkeep.example/ns#count', Literal.int(-3))
      ..add(
        const Iri('$base#this'),
        'https://cardkeep.example/ns#when',
        const Literal('2026-01-01', datatype: xsdDateTime),
      )
      ..add(const Iri('https://elsewhere.example/a b'), '${vcard}fn', const Literal('spaced', lang: 'en'));
    final text = writeTurtle(g, base: base, prefixes: {'vcard': vcard, 'ck': 'https://cardkeep.example/ns#'});
    expect(text, contains('@prefix vcard:'));
    expect(text, contains('<#this>'));
    final back = parseTurtle(text, base: base);
    expect(back.triples.toSet(), g.triples.toSet());
  });

  test('broken Turtle says where', () {
    expect(() => parseTurtle('<a> <b> "open', base: base), throwsA(isA<TurtleException>()));
    expect(() => parseTurtle('nope:x <b> <c>.', base: base), throwsA(isA<TurtleException>()));
  });
}
