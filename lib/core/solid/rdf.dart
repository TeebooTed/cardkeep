/// A small RDF toolkit for the Solid pod connection: terms, a graph, a Turtle
/// reader (the W3C 2014 grammar, everything Solid servers and SolidOS write) and
/// a Turtle writer. Pure Dart, no dependencies.
library;

const rdfNs = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
const xsdNs = 'http://www.w3.org/2001/XMLSchema#';
const rdfType = '${rdfNs}type';
const rdfNil = '${rdfNs}nil';
const xsdString = '${xsdNs}string';
const xsdInteger = '${xsdNs}integer';
const xsdDecimal = '${xsdNs}decimal';
const xsdDouble = '${xsdNs}double';
const xsdBoolean = '${xsdNs}boolean';
const xsdDateTime = '${xsdNs}dateTime';
const rdfLangString = '${rdfNs}langString';

sealed class Term {
  const Term();
}

class Iri extends Term {
  final String value;
  const Iri(this.value);
  @override
  bool operator ==(Object other) => other is Iri && other.value == value;
  @override
  int get hashCode => value.hashCode;
  @override
  String toString() => '<$value>';
}

class BlankNode extends Term {
  final String id;
  const BlankNode(this.id);
  @override
  bool operator ==(Object other) => other is BlankNode && other.id == id;
  @override
  int get hashCode => id.hashCode ^ 0x5bd1e995;
  @override
  String toString() => '_:$id';
}

class Literal extends Term {
  final String lexical;

  /// The datatype IRI (xsd:string when plain, rdf:langString with a language).
  final String datatype;
  final String? lang;
  const Literal(this.lexical, {String? datatype, this.lang})
    : datatype = datatype ?? (lang == null ? xsdString : rdfLangString);

  factory Literal.int(int v) => Literal('$v', datatype: xsdInteger);

  int? get asInt => int.tryParse(lexical.trim());

  @override
  bool operator ==(Object other) =>
      other is Literal && other.lexical == lexical && other.datatype == datatype && other.lang == lang;
  @override
  int get hashCode => Object.hash(lexical, datatype, lang);
  @override
  String toString() =>
      '"$lexical"${lang != null
          ? '@$lang'
          : datatype == xsdString
          ? ''
          : '^^<$datatype>'}';
}

class Triple {
  final Term s;
  final Iri p;
  final Term o;
  const Triple(this.s, this.p, this.o);
  @override
  bool operator ==(Object other) => other is Triple && other.s == s && other.p == p && other.o == o;
  @override
  int get hashCode => Object.hash(s, p, o);
  @override
  String toString() => '$s $p $o .';
}

/// A set of triples with the lookups the pod code needs.
class Graph {
  final List<Triple> triples;
  Graph([Iterable<Triple>? t]) : triples = [...?t];

  void add(Term s, String p, Term o) {
    final t = Triple(s, Iri(p), o);
    if (!triples.contains(t)) triples.add(t);
  }

  void addAll(Iterable<Triple> ts) {
    for (final t in ts) {
      if (!triples.contains(t)) triples.add(t);
    }
  }

  Iterable<Term> objects(Term s, String p) => triples.where((t) => t.s == s && t.p.value == p).map((t) => t.o);
  Iterable<Term> subjects(String p, Term o) => triples.where((t) => t.p.value == p && t.o == o).map((t) => t.s);
  Iterable<Triple> about(Term s) => triples.where((t) => t.s == s);
  Term? object(Term s, String p) => objects(s, p).firstOrNull;
  String? text(Term s, String p) => switch (object(s, p)) {
    final Literal l => l.lexical,
    final Iri i => i.value,
    _ => null,
  };
  bool isA(Term s, String type) => objects(s, rdfType).contains(Iri(type));
  Set<Term> get subjectSet => {for (final t in triples) t.s};

  @override
  String toString() => triples.join('\n');
}

class TurtleException implements Exception {
  final String message;
  final int line;
  const TurtleException(this.message, this.line);
  @override
  String toString() => 'Turtle error on line $line: $message';
}

/// Reads Turtle. [base] is the document's own URL, for relative IRIs.
Graph parseTurtle(String text, {required String base}) => _TurtleParser(text, base).parse();

class _TurtleParser {
  final String s;
  String base;
  final prefixes = <String, String>{};
  final out = <Triple>[];
  int i = 0;
  int _blank = 0;
  final _labels = <String, BlankNode>{};

  _TurtleParser(this.s, this.base);

  int get line => '\n'.allMatches(s.substring(0, i.clamp(0, s.length))).length + 1;
  Never fail(String m) => throw TurtleException(m, line);
  bool get done => i >= s.length;
  String get ch => done ? '' : s[i];

  Graph parse() {
    ws();
    while (!done) {
      statement();
      ws();
    }
    return Graph(out);
  }

  void ws() {
    while (!done) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        i++;
      } else if (c == 0x23) {
        while (!done && s[i] != '\n') {
          i++;
        }
      } else {
        break;
      }
    }
  }

  bool lookingAtWord(String w) =>
      s.length >= i + w.length &&
      s.substring(i, i + w.length).toLowerCase() == w.toLowerCase() &&
      (s.length == i + w.length || !RegExp(r'[A-Za-z0-9_:\-]').hasMatch(s[i + w.length]));

  void expect(String c) {
    ws();
    if (ch != c) fail('expected "$c"');
    i++;
  }

  void statement() {
    if (ch == '@') {
      i++;
      if (lookingAtWord('prefix')) {
        i += 6;
        prefixDecl();
        expect('.');
      } else if (lookingAtWord('base')) {
        i += 4;
        ws();
        base = iriRef();
        expect('.');
      } else {
        fail('unknown directive');
      }
      return;
    }
    if (lookingAtWord('PREFIX')) {
      i += 6;
      prefixDecl();
      return;
    }
    if (lookingAtWord('BASE')) {
      i += 4;
      ws();
      base = iriRef();
      return;
    }
    final subject = this.subject();
    ws();
    if (subject is BlankNode && _justClosedPropertyList && ch == '.') {
      i++;
      return;
    }
    predicateObjectList(subject);
    expect('.');
  }

  bool _justClosedPropertyList = false;

  void prefixDecl() {
    ws();
    final start = i;
    while (!done && s[i] != ':') {
      i++;
    }
    final name = s.substring(start, i).trim();
    i++; // :
    ws();
    prefixes[name] = iriRef();
  }

  String resolve(String rel) {
    if (rel.isEmpty) return base;
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*:').hasMatch(rel)) return rel;
    return Uri.parse(base).resolve(rel).toString();
  }

  String iriRef() {
    if (ch != '<') fail('expected an IRI');
    i++;
    final b = StringBuffer();
    while (!done && s[i] != '>') {
      if (s[i] == '\\') {
        i++;
        b.write(unicodeEscape());
      } else {
        b.write(s[i++]);
      }
    }
    if (done) fail('unterminated IRI');
    i++;
    return resolve(b.toString());
  }

  String unicodeEscape() {
    final c = ch;
    if (c == 'u' || c == 'U') {
      final n = c == 'u' ? 4 : 8;
      final hex = s.substring(i + 1, i + 1 + n);
      i += 1 + n;
      return String.fromCharCode(int.parse(hex, radix: 16));
    }
    fail('bad escape');
  }

  Term subject() {
    _justClosedPropertyList = false;
    ws();
    if (ch == '[') return blankPropertyList(asSubject: true);
    if (ch == '(') return collection();
    final t = iriOrBlank();
    if (t == null) fail('expected a subject');
    return t;
  }

  Term? iriOrBlank() {
    if (ch == '<') return Iri(iriRef());
    if (s.startsWith('_:', i)) {
      i += 2;
      final start = i;
      while (!done && RegExp(r'[A-Za-z0-9_\-.·À-￿]').hasMatch(s[i])) {
        i++;
      }
      while (i > start && s[i - 1] == '.') {
        i--;
      }
      final label = s.substring(start, i);
      return _labels.putIfAbsent(label, () => BlankNode('b${_blank++}'));
    }
    final pn = prefixedName();
    return pn == null ? null : Iri(pn);
  }

  String? prefixedName() {
    final start = i;
    while (!done && RegExp(r'[A-Za-z0-9_\-.·À-￿]').hasMatch(s[i])) {
      i++;
    }
    if (ch != ':') {
      i = start;
      return null;
    }
    final prefix = s.substring(start, i);
    i++;
    final local = StringBuffer();
    while (!done) {
      final c = s[i];
      if (RegExp(r'[A-Za-z0-9_\-:.%·À-￿]').hasMatch(c)) {
        local.write(c);
        i++;
      } else if (c == '\\' && i + 1 < s.length) {
        local.write(s[i + 1]);
        i += 2;
      } else {
        break;
      }
    }
    var l = local.toString();
    while (l.endsWith('.')) {
      l = l.substring(0, l.length - 1);
      i--;
    }
    final ns = prefixes[prefix];
    if (ns == null) fail('unknown prefix "$prefix:"');
    return ns + l;
  }

  void predicateObjectList(Term subject) {
    while (true) {
      ws();
      final Iri pred;
      if (ch == 'a' && (i + 1 >= s.length || RegExp(r'[\s<"\[(_]').hasMatch(s[i + 1]))) {
        i++;
        pred = const Iri(rdfType);
      } else {
        final p = iriOrBlank();
        if (p is! Iri) fail('expected a predicate');
        pred = p;
      }
      while (true) {
        ws();
        out.add(Triple(subject, pred, object()));
        ws();
        if (ch == ',') {
          i++;
          continue;
        }
        break;
      }
      ws();
      if (ch == ';') {
        while (ch == ';') {
          i++;
          ws();
        }
        if (ch == '.' || ch == ']' || done) return;
        continue;
      }
      return;
    }
  }

  BlankNode blankPropertyList({bool asSubject = false}) {
    i++; // [
    final node = BlankNode('b${_blank++}');
    ws();
    if (ch != ']') predicateObjectList(node);
    expect(']');
    _justClosedPropertyList = asSubject;
    return node;
  }

  Term collection() {
    i++; // (
    final items = <Term>[];
    ws();
    while (ch != ')') {
      if (done) fail('unterminated collection');
      items.add(object());
      ws();
    }
    i++;
    if (items.isEmpty) return const Iri(rdfNil);
    final nodes = [for (var k = 0; k < items.length; k++) BlankNode('b${_blank++}')];
    for (var k = 0; k < items.length; k++) {
      out.add(Triple(nodes[k], const Iri('${rdfNs}first'), items[k]));
      out.add(Triple(nodes[k], const Iri('${rdfNs}rest'), k + 1 < items.length ? nodes[k + 1] : const Iri(rdfNil)));
    }
    return nodes.first;
  }

  Term object() {
    ws();
    final c = ch;
    if (c == '[') return blankPropertyList();
    if (c == '(') return collection();
    if (c == '"' || c == "'") return literal();
    if (RegExp(r'[0-9+\-.]').hasMatch(c)) {
      final m = RegExp(r'[+-]?([0-9]*\.?[0-9]+([eE][+-]?[0-9]+)?|[0-9]+\.([eE][+-]?[0-9]+)?)').matchAsPrefix(s, i);
      if (m != null) {
        var lex = m[0]!;
        // "42." at the end of a statement is the integer 42 and the full stop.
        if (lex.endsWith('.') && (m.end >= s.length || !RegExp('[0-9]').hasMatch(s[m.end]))) {
          lex = lex.substring(0, lex.length - 1);
        }
        if (RegExp('[0-9]').hasMatch(lex)) {
          i += lex.length;
          final type = RegExp('[eE]').hasMatch(lex)
              ? xsdDouble
              : lex.contains('.')
              ? xsdDecimal
              : xsdInteger;
          return Literal(lex, datatype: type);
        }
      }
    }
    if (lookingAtWord('true') || lookingAtWord('false')) {
      final v = lookingAtWord('true') ? 'true' : 'false';
      i += v.length;
      return Literal(v, datatype: xsdBoolean);
    }
    final t = iriOrBlank();
    if (t == null) fail('expected an object');
    return t;
  }

  Literal literal() {
    final q = ch;
    final long = s.startsWith(q * 3, i);
    i += long ? 3 : 1;
    final b = StringBuffer();
    while (true) {
      if (done) fail('unterminated string');
      if (long ? s.startsWith(q * 3, i) : s[i] == q) {
        // A long string may end with one or two quotes before the closing three.
        if (long) {
          while (s.startsWith(q * 4, i)) {
            b.write(q);
            i++;
          }
        }
        i += long ? 3 : 1;
        break;
      }
      final c = s[i];
      if (!long && (c == '\n' || c == '\r')) fail('newline in a short string');
      if (c == '\\') {
        i++;
        final e = ch;
        const simple = {'t': '\t', 'b': '\b', 'n': '\n', 'r': '\r', 'f': '\f', '"': '"', "'": "'", '\\': '\\'};
        if (simple.containsKey(e)) {
          b.write(simple[e]);
          i++;
        } else {
          b.write(unicodeEscape());
        }
        continue;
      }
      b.write(c);
      i++;
    }
    if (ch == '@') {
      i++;
      final m = RegExp(r'[A-Za-z]+(-[A-Za-z0-9]+)*').matchAsPrefix(s, i);
      if (m == null) fail('bad language tag');
      i = m.end;
      return Literal(b.toString(), lang: m[0]!.toLowerCase());
    }
    if (s.startsWith('^^', i)) {
      i += 2;
      final t = iriOrBlank();
      if (t is! Iri) fail('bad datatype');
      return Literal(b.toString(), datatype: t.value);
    }
    return Literal(b.toString());
  }
}

/// Writes [graph] as Turtle for the document at [base]: its own fragments are
/// written `<#x>`, other IRIs in full or with one of [prefixes].
String writeTurtle(Graph graph, {required String base, Map<String, String> prefixes = const {}}) {
  final used = <String, String>{};
  String iri(String v) {
    if (v == base) return '<>';
    if (v.startsWith('$base#')) return '<${v.substring(base.length)}>';
    for (final e in prefixes.entries) {
      if (v.startsWith(e.value)) {
        final local = v.substring(e.value.length);
        if (RegExp(r'^[A-Za-z_][A-Za-z0-9_\-]*$').hasMatch(local)) {
          used[e.key] = e.value;
          return '${e.key}:$local';
        }
      }
    }
    return '<${v.replaceAllMapped(RegExp(r'[<>"{}|^`\\\s]'), (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}')}>';
  }

  String term(Term t) => switch (t) {
    final Iri x => x.value == rdfType ? 'a' : iri(x.value),
    final BlankNode b => '_:${b.id}',
    final Literal l => _literal(l, iri),
  };

  final bySubject = <Term, List<Triple>>{};
  for (final t in graph.triples) {
    (bySubject[t.s] ??= []).add(t);
  }
  final body = StringBuffer();
  for (final e in bySubject.entries) {
    body.write(term(e.key));
    final byPred = <Iri, List<Term>>{};
    for (final t in e.value) {
      (byPred[t.p] ??= []).add(t.o);
    }
    var first = true;
    for (final p in byPred.entries) {
      body.write(first ? '\n    ' : ';\n    ');
      first = false;
      final pred = p.key.value == rdfType ? 'a' : iri(p.key.value);
      body.write('$pred ${p.value.map(term).join(', ')}');
    }
    body.write('.\n\n');
  }
  final head = StringBuffer();
  for (final e in used.entries) {
    head.writeln('@prefix ${e.key}: <${e.value}>.');
  }
  if (used.isNotEmpty) head.writeln();
  return '$head$body'.trimRight() + (body.isEmpty ? '' : '\n');
}

String _literal(Literal l, String Function(String) iri) {
  final text = l.lexical
      .replaceAll('\\', r'\\')
      .replaceAll('"', r'\"')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r')
      .replaceAll('\t', r'\t');
  if (l.lang != null) return '"$text"@${l.lang}';
  if (l.datatype == xsdString) return '"$text"';
  if (l.datatype == xsdInteger && RegExp(r'^[+-]?[0-9]+$').hasMatch(l.lexical)) return l.lexical;
  if (l.datatype == xsdBoolean && (l.lexical == 'true' || l.lexical == 'false')) return l.lexical;
  return '"$text"^^${iri(l.datatype)}';
}
