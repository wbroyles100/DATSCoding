import 'package:highlight/highlight.dart' show Mode, highlight;
import 'package:highlight/languages/bash.dart';
import 'package:highlight/languages/cpp.dart';
import 'package:highlight/languages/cs.dart';
import 'package:highlight/languages/css.dart';
import 'package:highlight/languages/dart.dart';
import 'package:highlight/languages/go.dart';
import 'package:highlight/languages/java.dart';
import 'package:highlight/languages/javascript.dart';
import 'package:highlight/languages/json.dart';
import 'package:highlight/languages/kotlin.dart';
import 'package:highlight/languages/markdown.dart';
import 'package:highlight/languages/powershell.dart';
import 'package:highlight/languages/python.dart';
import 'package:highlight/languages/rust.dart';
import 'package:highlight/languages/scss.dart';
import 'package:highlight/languages/sql.dart';
import 'package:highlight/languages/typescript.dart';
import 'package:highlight/languages/xml.dart';
import 'package:highlight/languages/yaml.dart';

/// What the editor knows about a kind of file.
class CodeLanguage {
  const CodeLanguage(this._mode, {this.comment, this.indent = '    '});

  /// How it is colored. Null shows plain text.
  Mode? get mode => _mode == null ? null : _tolerant(_mode);
  final Mode? _mode;

  /// What starts a comment that goes to the end of the line.
  final String? comment;

  /// One step to the right, for a file that has no indented lines yet.
  final String indent;

  static CodeLanguage of(String path) {
    final name = path.split('/').last.toLowerCase();
    final dot = name.lastIndexOf('.');
    return _names[name] ??
        _extensions[dot < 0 ? '' : name.substring(dot + 1)] ??
        const CodeLanguage(null);
  }

  static final _dart = CodeLanguage(dart, comment: '//', indent: '  ');
  static final _cs = CodeLanguage(cs, comment: '//');
  static final _xml = CodeLanguage(_withParts(xml), indent: '  ');
  static final _json = CodeLanguage(json, indent: '  ');
  static final _yaml = CodeLanguage(yaml, comment: '#', indent: '  ');
  static final _js = CodeLanguage(javascript, comment: '//', indent: '  ');
  static final _ts = CodeLanguage(typescript, comment: '//', indent: '  ');
  static final _cpp = CodeLanguage(cpp, comment: '//');
  static final _shell = CodeLanguage(bash, comment: '#', indent: '  ');
  static final _powershell = CodeLanguage(powershell, comment: '#');
  static const _make = CodeLanguage(null, comment: '#', indent: '\t');

  static final _names = {
    'makefile': _make,
    'gnumakefile': _make,
    '.gitignore': const CodeLanguage(null, comment: '#'),
  };

  static final _extensions = {
    'dart': _dart,
    for (final e in ['cs', 'csx']) e: _cs,
    for (final e in [
      'xml',
      'xaml',
      'axaml',
      'csproj',
      'vbproj',
      'fsproj',
      'vcxproj',
      'props',
      'targets',
      'config',
      'resx',
      'nuspec',
      'manifest',
      'plist',
      'svg',
      'html',
      'htm',
      'xhtml',
      'slnx',
    ])
      e: _xml,
    for (final e in ['json', 'jsonc', 'arb', 'webmanifest']) e: _json,
    for (final e in ['yaml', 'yml']) e: _yaml,
    for (final e in ['js', 'mjs', 'cjs', 'jsx']) e: _js,
    for (final e in ['ts', 'mts', 'cts', 'tsx']) e: _ts,
    for (final e in ['py', 'pyw', 'pyi']) e: CodeLanguage(python, comment: '#'),
    for (final e in ['c', 'h', 'cc', 'cpp', 'cxx', 'hpp', 'hh', 'hxx', 'ino'])
      e: _cpp,
    'java': CodeLanguage(java, comment: '//'),
    for (final e in ['kt', 'kts']) e: CodeLanguage(kotlin, comment: '//'),
    'go': CodeLanguage(go, comment: '//', indent: '\t'),
    'rs': CodeLanguage(rust, comment: '//'),
    'css': CodeLanguage(css, indent: '  '),
    for (final e in ['scss', 'less'])
      e: CodeLanguage(scss, comment: '//', indent: '  '),
    'sql': CodeLanguage(sql, comment: '--'),
    for (final e in ['ps1', 'psm1', 'psd1']) e: _powershell,
    for (final e in ['sh', 'bash', 'zsh']) e: _shell,
    for (final e in ['md', 'markdown'])
      e: CodeLanguage(_withParts(markdown), indent: '  '),
    'mk': _make,
  };

  /// Pages and notes contain other languages, which are looked up by name.
  static Mode _withParts(Mode mode) {
    highlight.registerLanguages({
      'xml': _tolerant(xml),
      'css': _tolerant(css),
      'javascript': _tolerant(javascript),
    });
    return mode;
  }

  static final _seen = Set<Mode>.identity();

  /// The highlighter gives up on a whole file at the first thing that it takes
  /// for an error, which is not always one. This makes it go on.
  static Mode _tolerant(Mode mode) {
    if (!_seen.add(mode)) return mode;
    mode.illegal = null;
    for (final part in [
      ...?mode.contains,
      ...?mode.variants,
      mode.starts,
      ...?mode.refs?.values,
    ]) {
      if (part != null) _tolerant(part);
    }
    return mode;
  }

  /// One step to the right as [text] does it: a tab, or some spaces.
  String indentOf(String text) {
    var tabs = 0, spaces = 0, last = 0;
    final steps = <int, int>{};
    for (final line in text.split('\n').take(3000)) {
      if (line.trim().isEmpty) continue;
      if (line.startsWith('\t')) {
        tabs++;
        continue;
      }
      final n = line.length - line.trimLeft().length;
      if (n > 1) spaces++;
      // A step of 1 is the star of a comment.
      if (n - last > 1 && n - last <= 8) {
        steps[n - last] = (steps[n - last] ?? 0) + 1;
      }
      last = n;
    }
    if (tabs > spaces) return '\t';
    if (steps.isEmpty) return tabs + spaces == 0 ? indent : _spaces(indent);
    final most = steps.entries.reduce(
      (a, b) =>
          b.value > a.value || b.value == a.value && b.key < a.key ? b : a,
    );
    return ' ' * most.key;
  }

  static String _spaces(String indent) => indent == '\t' ? '    ' : indent;
}
