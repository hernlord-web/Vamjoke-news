import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/chess.dart';

void main() {
  test('opening has twenty legal moves and engine chooses a legal one', () {
    final game = ChessGame();
    expect(game.legalMoves(), hasLength(20));
    final best = game.bestMove(depth: 1);
    expect(best, isNotNull);
    expect(game.playText(best!), isTrue);
    expect(game.turn, 'b');
    expect(game.uciHistory.single, best);
  });
  test('engine finds mate in one', () {
    final game = ChessGame()
      ..board = List<String>.filled(64, '.')
      ..turn = 'w';
    // Back-rank mate: black king h8 boxed in by its own pawns g7 and h7;
    // the white rook swings to a8 along the empty eighth rank.
    game.board[7] = 'k';
    game.board[14] = 'p';
    game.board[15] = 'p';
    game.board[58] = 'K'; // c2 (keeps the a-file clear)
    game.board[56] = 'R'; // a1
    expect(game.legalMoves().any((m) => m.uci == 'a1a8'), isTrue);
    expect(game.bestMove(depth: 2), 'a1a8');
    expect(game.playText('a1a8'), isTrue);
    expect(game.over, isTrue);
    expect(game.outcome, contains('White wins'));
  });
  test('castling moves king and rook and is irreversible', () {
    final game = ChessGame()
      ..board = List<String>.filled(64, '.')
      ..turn = 'w';
    game.board.setRange(0, 8, 'r...k..r'.split(''));
    game.board.setRange(56, 64, 'R...K..R'.split(''));
    game.board.setRange(48, 56, 'PPPPPPPP'.split(''));
    game.board.setRange(8, 16, 'pppppppp'.split(''));
    expect(game.board.length, 64);
    expect(game.playText('e1g1'), isTrue);
    expect(game.board[62], 'K');
    expect(game.board[61], 'R');
    expect(game.wCastleK || game.wCastleQ, isFalse);
    // Probe moves generated for the opponent must not clear our rights.
    final fresh = ChessGame();
    expect(fresh.legalMoves().any((m) => m.uci == 'e2e4'), isTrue);
    // Generating the opponent's moves must not consume either side's rights.
    expect(fresh.wCastleK && fresh.wCastleQ && fresh.bCastleK && fresh.bCastleQ, isTrue);
    expect(fresh.playText('e2e4'), isTrue);
    expect(fresh.playText('e7e5'), isTrue);
    expect(fresh.playText('e1e2'), isTrue);
    expect(fresh.playText('e8e7'), isTrue);
    expect(fresh.legalMoves().any((m) => m.uci == 'e2g1'), isFalse);
  });
  test('promotion offers all four pieces and only a legal move', () {
    final game = ChessGame()
      ..board = List<String>.filled(64, '.')
      ..turn = 'w';
    game.board[4] = 'k';
    game.board[60] = 'K';
    game.board[8] = 'P';
    final choices = game
        .legalMoves()
        .where((m) => m.from == 8 && m.to == 0)
        .toList();
    expect(choices.map((m) => m.promotion).toSet(), {'Q', 'R', 'B', 'N'});
    expect(game.playText('a7a8n'), isTrue);
    expect(game.board[0], 'N');
  });
  test(
    'model proposals are restricted to legal moves and invalid replies fall back',
    () {
      final game = ChessGame();
      expect(game.chooseFromModel('OPTION: 1'), game.legalMoves().first.uci);
      expect(game.chooseFromModel('I like e2e5'), isNull);
      expect(game.chooseFromModel('MOVE: e2e4'), 'e2e4');
      expect(game.chooseFromModel('OPTION: 99'), isNull);
      expect(game.chooseFromModel('e2e5'), isNull);
    },
  );
}
