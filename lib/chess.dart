import 'dart:math';

/// Tiny material-piece chess without external rules packages.
class ChessMove {
  const ChessMove(
    this.from,
    this.to,
    this.piece,
    this.captured,
    this.promotion,
    this.isEnPassant,
  );
  final int from, to;
  final String piece;
  final String? captured;
  final String? promotion;
  final bool isEnPassant;
  String get uci =>
      _square(from) + _square(to) + (promotion?.toLowerCase() ?? '');
  String get san =>
      promotion == null ? uci : '$uci=${promotion!.toLowerCase()}';
}

String _square(int i) => '${String.fromCharCode(97 + i % 8)}${8 - (i ~/ 8)}';

class ChessGame {
  ChessGame() {
    reset();
  }
  List<String> board = List<String>.filled(64, '.');
  String turn = 'w';
  bool wCastleK = true, wCastleQ = true, bCastleK = true, bCastleQ = true;
  int? ep;
  int _halfmove = 0;
  List<String> history = [];
  List<String> uciHistory = [];
  Map<String, int> repetition = {};
  bool get over => _halfmove >= 100 || legalMoves().isEmpty;
  bool get inCheck => isAttacked(findKing(turn), turn == 'w' ? 'b' : 'w');
  String get outcome => _halfmove >= 100
      ? 'Draw · 50-move rule'
      : !over
      ? '${turn == 'w' ? 'White' : 'Black'} to move'
      : inCheck
      ? 'Checkmate · ${turn == 'w' ? 'Black' : 'White'} wins'
      : 'Draw · stalemate';

  void reset() {
    board = List<String>.filled(64, '.');
    // Index 0 is a8 and 63 is h1, so Black starts in rows 0..1 and White in
    // rows 6..7 (white pawns move towards lower indices).
    board.setRange(0, 16, 'rnbqkbnrpppppppp'.split(''));
    board.setRange(48, 64, 'PPPPPPPPRNBQKBNR'.split('')); // a8..h1: e1=K (60), d1=Q (59)
    turn = 'w';
    wCastleK = wCastleQ = bCastleK = bCastleQ = true;
    ep = null;
    _halfmove = 0;
    history = [];
    uciHistory = [];
    repetition = {fenKey: 1};
  }

  /// Independent copy of the position and its history (used by engines that
  /// need to probe moves without changing the real game).
  ChessGame copy() {
    final g = ChessGame();
    g.board = List<String>.of(board);
    g.turn = turn;
    g.wCastleK = wCastleK;
    g.wCastleQ = wCastleQ;
    g.bCastleK = bCastleK;
    g.bCastleQ = bCastleQ;
    g.ep = ep;
    g._halfmove = _halfmove;
    g.history = List<String>.of(history);
    g.uciHistory = List<String>.of(uciHistory);
    g.repetition = Map<String, int>.of(repetition);
    return g;
  }

  String get fenKey {
    final cast =
        '${wCastleK ? 'K' : ''}${wCastleQ ? 'Q' : ''}${bCastleK ? 'k' : ''}${bCastleQ ? 'q' : ''}';
    return '${board.join()}|$turn|${cast.isEmpty ? '-' : cast}|${ep ?? '-'}|${_halfmove}';
  }

  String get fen =>
      '${(board.join().replaceAllMapped(RegExp(r'\.+'), (m) => m[0]!.length.toString())).replaceAllMapped(RegExp(r'(.{8})'), (m) => '${m[1]}/').replaceAll(RegExp(r'/$'), '')} $turn ${fenString()} ${ep == null ? '-' : _square(ep!)} 0 ${history.length ~/ 2 + 1}';
  String fenString() {
    final c =
        '${wCastleK ? 'K' : ''}${wCastleQ ? 'Q' : ''}${bCastleK ? 'k' : ''}${bCastleQ ? 'q' : ''}';
    return c.isEmpty ? '-' : c;
  }

  bool _ours(String p, String color) =>
      p != '.' && (p == p.toUpperCase()) == (color == 'w');
  int findKing(String color) =>
      board.indexWhere((p) => p == (color == 'w' ? 'K' : 'k'));

  bool isAttacked(int target, String by) {
    final r = target ~/ 8, c = target % 8;
    for (var i = 0; i < 64; i++) {
      if (i == target) continue; // a piece never attacks its own square
      final p = board[i];
      if (!_ours(p, by)) continue;
      final dr = r - i ~/ 8, dc = c - i % 8, a = dr.abs(), b = dc.abs();
      final low = p.toLowerCase();
      if ((low == 'p' && dr == (by == 'w' ? -1 : 1) && b == 1) ||
          (low == 'n' && ((a == 1 && b == 2) || (a == 2 && b == 1))) ||
          (low == 'k' && max(a, b) == 1))
        return true;
      if ((low == 'b' || low == 'r' || low == 'q') &&
          (a == b || dr == 0 || dc == 0) &&
          _clearPath(i, target)) {
        if (low == 'q' ||
            (low == 'b' && a == b) ||
            (low == 'r' && (dr == 0 || dc == 0)))
          return true;
      }
    }
    return false;
  }

  bool _clearPath(int from, int to) {
    final dr = to ~/ 8 - from ~/ 8, dc = to % 8 - from % 8;
    if (dr == 0 && dc == 0) return false;
    if (dr != 0 && dc != 0 && dr.abs() != dc.abs()) return false;
    final sr = dr.sign, sc = dc.sign;
    var r = from ~/ 8 + sr, c = from % 8 + sc;
    while (r != to ~/ 8 || c != to % 8) {
      if (board[r * 8 + c] != '.') return false;
      r += sr;
      c += sc;
    }
    return true;
  }

  bool _on(int r, int c) => r >= 0 && r < 8 && c >= 0 && c < 8;

  List<ChessMove> legalMoves() => _pseudo(turn).where(_safe).toList();
  List<ChessMove> _pseudo(String color) {
    final moves = <ChessMove>[];
    for (var i = 0; i < 64; i++) {
      final p = board[i];
      if (!_ours(p, color)) continue;
      // Local square index (the outer `i` is shadowed by the helper below).
      final sq = i;
      final r = sq ~/ 8, c = sq % 8, low = p.toLowerCase();
      final from = sq;
      void add(int rr, int cc, {String? promo}) {
        if (!_on(rr, cc) || _ours(board[rr * 8 + cc], color)) return;
        final j = rr * 8 + cc, q = board[j];
        if (promo != null) {
          for (final z in ['Q', 'R', 'B', 'N']) {
            moves.add(
              ChessMove(
                from,
                j,
                p,
                q == '.' ? null : q,
                color == 'w' ? z : z.toLowerCase(),
                false,
              ),
            );
          }
        } else {
          moves.add(ChessMove(from, j, p, q == '.' ? null : q, null, false));
        }
      }

      if (low == 'p') {
        final dir = color == 'w' ? -1 : 1,
            start = color == 'w' ? 6 : 1,
            last = color == 'w' ? 0 : 7;
        if (_on(r + dir, c) && board[(r + dir) * 8 + c] == '.') {
          add(r + dir, c, promo: r + dir == last ? 'q' : null);
          if (r == start && board[(r + dir * 2) * 8 + c] == '.')
            moves.add(
              ChessMove(from, (r + dir * 2) * 8 + c, p, null, null, false),
            );
        }
        for (final d in [-1, 1]) {
          final rr = r + dir, cc = c + d;
          if (!_on(rr, cc)) continue;
          final j = rr * 8 + cc;
          if (_ours(board[j], color == 'w' ? 'b' : 'w'))
            add(rr, cc, promo: rr == last ? 'q' : null);
          else if (j == ep)
            moves.add(
              ChessMove(
                from,
                j,
                p,
                color == 'w' ? 'p' : 'P',
                rr == last ? (color == 'w' ? 'Q' : 'q') : null,
                true,
              ),
            );
        }
      } else if (low == 'n' || low == 'k') {
        final deltas = low == 'n'
            ? const [
                [1, 2],
                [2, 1],
                [-1, 2],
                [-2, 1],
                [1, -2],
                [2, -1],
                [-1, -2],
                [-2, -1],
              ]
            : const [
                [0, 1],
                [1, 0],
                [-1, 0],
                [0, -1],
                [1, 1],
                [1, -1],
                [-1, 1],
                [-1, -1],
              ];
        for (final d in deltas) add(r + d[0], c + d[1]);
        if (low == 'k' &&
            (color == 'w' ? (wCastleK || wCastleQ) : (bCastleK || bCastleQ))) {
          final h = color == 'w' ? 60 : 4, enemy = color == 'w' ? 'b' : 'w';
          // `_pseudo(color)` also runs for the side that is not to move (king
          // safety probes), so the castling-out-of-check test uses the probe's
          // own colour rather than `turn`.
          final probeTurn = color;
          if (board[h] != p || isAttacked(h, enemy)) continue;
          if (probeTurn == turn && isAttacked(h, enemy)) continue;
          if ((color == 'w' ? wCastleK : bCastleK) &&
              board[h + 1] == '.' &&
              board[h + 2] == '.' &&
              board[h + 3] == (color == 'w' ? 'R' : 'r') &&
              !isAttacked(h + 1, enemy) &&
              !isAttacked(h + 2, enemy))
            moves.add(ChessMove(h, h + 2, board[h], null, null, false));
          if ((color == 'w' ? wCastleQ : bCastleQ) &&
              board[h - 1] == '.' &&
              board[h - 2] == '.' &&
              board[h - 3] == '.' &&
              board[h - 4] == (color == 'w' ? 'R' : 'r') &&
              !isAttacked(h - 1, enemy) &&
              !isAttacked(h - 2, enemy))
            moves.add(ChessMove(h, h - 2, board[h], null, null, false));
        }
      } else {
        final dirs = low == 'b'
            ? const [
                [1, 1],
                [1, -1],
                [-1, 1],
                [-1, -1],
              ]
            : low == 'r'
            ? const [
                [1, 0],
                [-1, 0],
                [0, 1],
                [0, -1],
              ]
            : const [
                [1, 1],
                [1, -1],
                [-1, 1],
                [-1, -1],
                [1, 0],
                [-1, 0],
                [0, 1],
                [0, -1],
              ];
        for (final d in dirs) {
          var rr = r + d[0], cc = c + d[1];
          while (rr >= 0 &&
              rr < 8 &&
              cc >= 0 &&
              cc < 8 &&
              (rr * 8 + cc) >= 0 &&
              (rr * 8 + cc) < 64) {
            final j = rr * 8 + cc, q = board[j];
            if (q != '.' && _ours(q, color)) break;
            moves.add(ChessMove(sq, j, p, q == '.' ? null : q, null, false));
            if (q != '.') break;
            rr += d[0];
            cc += d[1];
          }
        }
      }
    }
    return moves;
  }

  bool _safe(ChessMove m) {
    final snapshot = _snapshot();
    _applyRaw(m);
    final moving = m.piece == m.piece.toUpperCase() ? 'w' : 'b';
    final ok = !isAttacked(findKing(moving), moving == 'w' ? 'b' : 'w');
    _restore(snapshot);
    return ok;
  }

  Map<String, dynamic> _snapshot() => {
    'b': List.of(board),
    't': turn,
    'ep': ep,
    'hm': _halfmove,
    'wck': wCastleK,
    'wcq': wCastleQ,
    'bck': bCastleK,
    'bcq': bCastleQ,
    'h': List.of(history),
    'u': List.of(uciHistory),
    'r': Map.of(repetition),
  };
  void _restore(Map<String, dynamic> s) {
    board = List<String>.from(s['b'] as List);
    turn = s['t'];
    ep = s['ep'];
    _halfmove = s['hm'] as int;
    wCastleK = s['wck'];
    wCastleQ = s['wcq'];
    bCastleK = s['bck'];
    bCastleQ = s['bcq'];
    history = List.of(s['h']);
    uciHistory = List.of(s['u']);
    repetition = Map.of(s['r']);
  }

  void _applyRaw(ChessMove m) {
    // `m` may be a probe move generated for the other side (legalMoves is also
    // called while searching and for king-safety checks), so the side to move
    // comes from the piece itself rather than from `turn`.
    final low = m.piece.toLowerCase();
    final home = m.piece == m.piece.toUpperCase() ? 60 : 4;
    // Read the castling rook before the king overwrites its destination square.
    final castling = low == 'k' && m.from == home &&
        (m.to == home + 2 || m.to == home - 2);
    final rook = castling ? board[home + (m.to > m.from ? 3 : -4)] : null;
    board[m.from] = '.';
    board[m.to] = m.promotion ?? m.piece;
    if (m.isEnPassant) board[m.to + (turn == 'w' ? 8 : -8)] = '.';
    if (low == 'k') {
      if (m.from == home && m.to == home + 2) {
        board[home + 1] = rook!;
        board[home + 3] = '.';
      }
      if (m.from == home && m.to == home - 2) {
        board[home - 1] = rook!;
        board[home - 4] = '.';
      }
      if (m.piece == 'K') {
        wCastleK = wCastleQ = false;
      } else {
        bCastleK = bCastleQ = false;
      }
    }
    _halfmove = (low == 'p' || m.captured != null) ? 0 : _halfmove + 1;
    if (m.from == 63 || m.to == 63) wCastleK = false;
    if (m.from == 56 || m.to == 56) wCastleQ = false;
    if (m.from == 7 || m.to == 7) bCastleK = false;
    if (m.from == 0 || m.to == 0) bCastleQ = false;
    ep = low == 'p' && (m.from ~/ 8 - m.to ~/ 8).abs() == 2
        ? (m.from + m.to) ~/ 2
        : null;
    turn = turn == 'w' ? 'b' : 'w';
  }

  /// Throws [FormatException] for an illegal move; callers restore snapshots.
  bool play(ChessMove m) {
    if (!legalMoves().any((x) => x.uci == m.uci)) return false;
    _applyRaw(m);
    history.add(m.san);
    uciHistory.add(m.uci);
    repetition[fenKey] = (repetition[fenKey] ?? 0) + 1;
    return true;
  }

  bool playText(String value) {
    final raw = value.trim().toLowerCase().replaceAll(
      RegExp(r'[^a-h1-8qrbn]'),
      '',
    );
    final m = legalMoves().where((m) => m.uci == raw).firstOrNull;
    return m != null && play(m);
  }

  /// Checks forced mates before tactical material search; the model only has to
  /// pick from an already-legal, bounded set of options.
  int _search(int depth, int alpha, int beta) {
    if (depth == 0) return evaluate();
    final moves = legalMoves();
    if (moves.isEmpty)
      return inCheck ? (turn == 'w' ? -100000 - depth : 100000 + depth) : 0;
    moves.sort((a, b) => _priority(b).compareTo(_priority(a)));
    final maxing = turn == 'w';
    var best = maxing ? -1000000 : 1000000;
    for (final m in List.of(moves.take(28))) {
      final s = _snapshot();
      _applyRaw(m);
      final score = _search(depth - 1, alpha, beta);
      _restore(s);
      if (maxing) {
        best = max(best, score);
        alpha = max(alpha, best);
      } else {
        best = min(best, score);
        beta = min(beta, best);
      }
      if (beta <= alpha) break;
    }
    return best;
  }

  int _priority(ChessMove m) =>
      (m.captured == null
          ? 0
          : pieceValue(m.captured!) * 10 - pieceValue(m.piece)) +
      (m.promotion == null ? 0 : 7);
  int pieceValue(String p) =>
      const {'p': 100, 'n': 320, 'b': 330, 'r': 500, 'q': 900, 'k': 20000}[p
          .toLowerCase()] ??
      0;
  int evaluate() {
    var score = 0;
    for (var i = 0; i < 64; i++) {
      final p = board[i];
      if (p == '.') continue;
      final low = p.toLowerCase(), r = i ~/ 8, c = i % 8;
      final v =
          pieceValue(p) +
          (low == 'p'
              ? (p == 'P' ? (6 - r) * 5 : (r - 1) * 5)
              : low == 'k'
              ? 0
              : ((3 - (c - 3.5).abs()) * 2).toInt());
      score += p == p.toUpperCase() ? v : -v;
    }
    return score + (turn == 'w' ? 2 : -2);
  }

  String? bestMove({int depth = 2}) {
    final moves = legalMoves();
    if (moves.isEmpty) return null;
    moves.sort((a, b) => _priority(b).compareTo(_priority(a)));
    var best = moves.first.uci;
    int bestScore = turn == 'w' ? -10000000 : 10000000;
    for (final m in List.of(moves.take(30))) {
      final s = _snapshot();
      final mover = turn;
      _applyRaw(m);
      int score;
      final nextMoves = legalMoves();
      if (nextMoves.isEmpty) {
        // `turn` is the opponent here: if they are in check they are mated.
        final mate = turn == 'w' ? -1000000 : 1000000;
        score = inCheck ? mate : 0;
      } else {
        // Prefer a move that gives check when we cannot see the mate directly.
        score = _search(depth - 1, -1000000, 1000000);
      }
      _restore(s);
      if (mover == 'w' ? score > bestScore : score < bestScore) {
        best = m.uci;
        bestScore = score;
      }
    }
    return best;
  }

  /// Local LLM may choose among legal options or return a UCI move.
  String? chooseFromModel(String reply) {
    final legal = legalMoves();
    final normalized = reply.toLowerCase();
    final direct = RegExp(
      r'\b([a-h][1-8][a-h][1-8][qrbn]?)\b',
    ).firstMatch(normalized)?.group(1);
    if (direct != null && legal.any((m) => m.uci == direct)) return direct;
    final tagged = RegExp(
      r'(?:MOVE|OPTION)\s*[:#]?\s*(\d{1,2})',
      caseSensitive: false,
    ).firstMatch(reply);
    if (tagged != null) {
      final i = int.parse(tagged[1]!) - 1;
      if (i >= 0 && i < legal.length) return legal[i].uci;
    }
    final lines = normalized.split(RegExp(r'[\r\n,;]+'));
    for (final line in lines) {
      final t = line.replaceAll(RegExp(r'[^a-z0-9]'), '');
      final i = int.tryParse(t);
      if (i != null && i > 0 && i <= legal.length) return legal[i - 1].uci;
    }
    return null;
  }
}
