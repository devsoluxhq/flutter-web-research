import 'dart:collection';

import 'byte_array.dart';

/// A sentinel above every valid unsigned 32-bit token ID.
const _unmerged = 0x100000000;

bool listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  if (identical(a, b)) return true;

  for (var index = 0; index < a.length; index += 1) {
    if (a[index] != b[index]) return false;
  }

  return true;
}

List<int> bytePairEncode(ByteArray piece, HashMap<ByteArray, int> ranks) {
  if (piece.length == 1) return [ranks[piece]!];
  final boundaries = piece.length < _heapThreshold
      ? _bytePairMergeByScan(piece, ranks)
      : _bytePairMerge(piece, ranks);
  return [
    for (var index = 0; index + 1 < boundaries.length; index++)
      ranks[piece.sublist(boundaries[index], boundaries[index + 1])]!,
  ];
}

/// Pieces shorter than this many bytes are merged by a direct scan, which is
/// faster than heap bookkeeping for ordinary words.
const _heapThreshold = 64;

/// Applies byte-pair merges, lowest rank first and leftmost among equal ranks,
/// by rescanning every part per merge. Quadratic: only for short pieces.
List<int> _bytePairMergeByScan(ByteArray piece, HashMap<ByteArray, int> ranks) {
  final starts = List<int>.generate(piece.length + 1, (index) => index);
  final rank = List<int>.filled(piece.length + 1, _unmerged, growable: true);
  int pairRank(int index) => index + 2 < starts.length
      ? ranks[piece.sublist(starts[index], starts[index + 2])] ?? _unmerged
      : _unmerged;
  for (var index = 0; index + 2 < starts.length; index++) {
    rank[index] = pairRank(index);
  }
  while (true) {
    var best = _unmerged;
    var at = -1;
    for (var index = 0; index + 1 < starts.length; index++) {
      if (rank[index] < best) {
        best = rank[index];
        at = index;
      }
    }
    if (at < 0) return starts;
    starts.removeAt(at + 1);
    rank.removeAt(at + 1);
    rank[at] = pairRank(at);
    if (at > 0) rank[at - 1] = pairRank(at - 1);
  }
}

/// Applies byte-pair merges, lowest rank first and leftmost among equal ranks,
/// and returns the final part boundaries.
///
/// Parts form a linked list indexed by their first byte, and candidate merges
/// wait in a min-heap ordered by (rank, start). Each merge updates only its two
/// neighbouring candidates, so a piece of n bytes costs O(n log n) instead of
/// rescanning every part after every merge.
List<int> _bytePairMerge(ByteArray piece, HashMap<ByteArray, int> ranks) {
  final length = piece.length;
  final next = List<int>.generate(length + 1, (index) => index + 1);
  final previous = List<int>.generate(length + 1, (index) => index - 1);
  final rank = List<int>.filled(length + 1, _unmerged);
  final merged = List<bool>.filled(length + 1, false);
  final heap = _MergeHeap();

  void updateCandidate(int start) {
    final middle = next[start];
    if (middle >= length) {
      rank[start] = _unmerged;
      return;
    }
    final value = ranks[piece.sublist(start, next[middle])];
    rank[start] = value ?? _unmerged;
    if (value != null) heap.push(value, start);
  }

  for (var start = 0; start + 1 < length; start++) {
    updateCandidate(start);
  }
  while (heap.isNotEmpty) {
    final candidateRank = heap.firstRank;
    final start = heap.firstStart;
    heap.removeFirst();
    // Entries are not removed when a part changes; skip outdated ones.
    if (merged[start] || rank[start] != candidateRank) continue;
    final absorbed = next[start];
    final following = next[absorbed];
    merged[absorbed] = true;
    next[start] = following;
    previous[following] = start;
    updateCandidate(start);
    if (previous[start] >= 0) updateCandidate(previous[start]);
  }
  return [for (var start = 0; start <= length; start = next[start]) start];
}

/// A binary min-heap of merge candidates ordered by rank, then start offset.
final class _MergeHeap {
  final _ranks = <int>[];
  final _starts = <int>[];

  bool get isNotEmpty => _ranks.isNotEmpty;
  int get firstRank => _ranks.first;
  int get firstStart => _starts.first;

  bool _before(int a, int b) =>
      _ranks[a] < _ranks[b] ||
      (_ranks[a] == _ranks[b] && _starts[a] < _starts[b]);

  void _swap(int a, int b) {
    final rank = _ranks[a];
    _ranks[a] = _ranks[b];
    _ranks[b] = rank;
    final start = _starts[a];
    _starts[a] = _starts[b];
    _starts[b] = start;
  }

  void push(int rank, int start) {
    _ranks.add(rank);
    _starts.add(start);
    var child = _ranks.length - 1;
    while (child > 0) {
      final parent = (child - 1) >> 1;
      if (!_before(child, parent)) break;
      _swap(child, parent);
      child = parent;
    }
  }

  void removeFirst() {
    final last = _ranks.length - 1;
    _swap(0, last);
    _ranks.removeLast();
    _starts.removeLast();
    var parent = 0;
    while (true) {
      final left = parent * 2 + 1;
      if (left >= _ranks.length) break;
      final right = left + 1;
      final child = right < _ranks.length && _before(right, left)
          ? right
          : left;
      if (!_before(child, parent)) break;
      _swap(child, parent);
      parent = child;
    }
  }
}
