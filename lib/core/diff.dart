enum DiffKind { same, added, removed, gap }

class DiffLine {
  const DiffLine(this.kind, this.text);
  final DiffKind kind;
  final String text;
}

/// A line diff with [context] unchanged lines around each change.
List<DiffLine> diffLines(String before, String after, {int context = 3}) {
  final a = before.isEmpty ? <String>[] : before.split('\n');
  final b = after.isEmpty ? <String>[] : after.split('\n');
  var start = 0;
  while (start < a.length && start < b.length && a[start] == b[start]) {
    start++;
  }
  var endA = a.length, endB = b.length;
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  final all = <DiffLine>[
    for (var i = 0; i < start; i++) DiffLine(DiffKind.same, a[i]),
  ];
  final n = endA - start, m = endB - start;
  if (n * m > 4000000) {
    // Too large to align line by line, so show it as one replaced block.
    all.addAll(a.sublist(start, endA).map((l) => DiffLine(DiffKind.removed, l)));
    all.addAll(b.sublist(start, endB).map((l) => DiffLine(DiffKind.added, l)));
  } else {
    final lcs = List.generate(n + 1, (_) => List.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        lcs[i][j] = a[start + i] == b[start + j]
            ? lcs[i + 1][j + 1] + 1
            : (lcs[i + 1][j] >= lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
      }
    }
    var i = 0, j = 0;
    while (i < n || j < m) {
      if (i < n && j < m && a[start + i] == b[start + j]) {
        all.add(DiffLine(DiffKind.same, a[start + i]));
        i++;
        j++;
      } else if (i < n && (j >= m || lcs[i + 1][j] >= lcs[i][j + 1])) {
        all.add(DiffLine(DiffKind.removed, a[start + i++]));
      } else {
        all.add(DiffLine(DiffKind.added, b[start + j++]));
      }
    }
  }
  for (var i = endA; i < a.length; i++) {
    all.add(DiffLine(DiffKind.same, a[i]));
  }

  final keep = List.filled(all.length, false);
  for (var i = 0; i < all.length; i++) {
    if (all[i].kind == DiffKind.same) continue;
    for (var k = i - context; k <= i + context; k++) {
      if (k >= 0 && k < all.length) keep[k] = true;
    }
  }
  final out = <DiffLine>[];
  for (var i = 0; i < all.length; i++) {
    if (keep[i]) {
      out.add(all[i]);
    } else if (out.isEmpty || out.last.kind != DiffKind.gap) {
      out.add(const DiffLine(DiffKind.gap, '⋯'));
    }
  }
  return out;
}
