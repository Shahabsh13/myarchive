import 'dart:math' as math;

import '../../services/formula_engine.dart';

/// A rectangular block of cells, 0-based and inclusive, like `A1:C5`.
class CellRange {
  const CellRange(this.top, this.left, this.bottom, this.right);

  /// A single cell.
  const CellRange.cell(int row, int column)
      : top = row,
        left = column,
        bottom = row,
        right = column;

  /// The normalized range spanned by two corner cells.
  factory CellRange.between(int r1, int c1, int r2, int c2) => CellRange(
        math.min(r1, r2),
        math.min(c1, c2),
        math.max(r1, r2),
        math.max(c1, c2),
      );

  /// Parses `A1` or `A1:C5`; `null` when the text is not a range.
  static CellRange? tryParse(String text) {
    final ref = parseRangeName(text.replaceAll(r'$', ''));
    if (ref == null) return null;
    return CellRange(ref.top, ref.left, ref.bottom, ref.right);
  }

  final int top;
  final int left;
  final int bottom;
  final int right;

  int get rowCount => bottom - top + 1;
  int get columnCount => right - left + 1;
  int get cellCount => rowCount * columnCount;
  bool get isSingle => top == bottom && left == right;

  bool contains(int row, int column) =>
      row >= top && row <= bottom && column >= left && column <= right;

  bool intersects(CellRange other) =>
      other.left <= right &&
      other.right >= left &&
      other.top <= bottom &&
      other.bottom >= top;

  /// The smallest range containing both.
  CellRange union(CellRange other) => CellRange(
        math.min(top, other.top),
        math.min(left, other.left),
        math.max(bottom, other.bottom),
        math.max(right, other.right),
      );

  /// `A1` for a single cell, otherwise `A1:C5`.
  String get name => isSingle
      ? cellName(top, left)
      : '${cellName(top, left)}:${cellName(bottom, right)}';

  @override
  bool operator ==(Object other) =>
      other is CellRange &&
      other.top == top &&
      other.left == left &&
      other.bottom == bottom &&
      other.right == right;

  @override
  int get hashCode => Object.hash(top, left, bottom, right);

  @override
  String toString() => name;
}
