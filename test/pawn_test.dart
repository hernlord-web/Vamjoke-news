import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vamjoke_news/chess.dart';
import 'package:vamjoke_news/services/chess/pawn.dart';

/// Real weights are not shipped with the repository (2 MB, MIT, upstream
/// `d3xvn/pawn`). Tests that need them are skipped unless the file exists.
const _weights = '/tmp/pawn_w/pawn-1m.safetensors';

ChessGame _fromFen(String fen) {
  final g = ChessGame();
  final parts = fen.split(' ');
  g.board = List<String>.filled(64, '.');
  final ranks = parts[0].split('/');
  for (var r = 0; r < 8; r++) {
    var f = 0;
    for (final ch in ranks[r].split('')) {
      final n = int.tryParse(ch);
      if (n != null) {
        f += n;
      } else {
        g.board[r * 8 + f] = ch;
        f++;
      }
    }
  }
  g.turn = parts[1];
  g.wCastleK = parts[2].contains('K');
  g.wCastleQ = parts[2].contains('Q');
  g.bCastleK = parts[2].contains('k');
  g.bCastleQ = parts[2].contains('q');
  g.ep = parts[3] == '-'
      ? null
      : (parts[3].codeUnitAt(0) - 97) + 8 * (8 - int.parse(parts[3][1]));
  g.repetition = {g.fenKey: 1};
  return g;
}

void main() {
  group('Pawn encoding (pawn/board.py parity)', () {
    test('start position: a1=0 view, own pieces 1..6, castling 15, no ep', () {
      final enc = encodeBoard(ChessGame());
      expect(enc.flip, isFalse);
      expect(enc.castle, 15);
      expect(enc.ep, 0);
      // White at the low end (a1..d1 = R,N,B,Q), black mirrored at 56..63.
      expect(enc.pieces.sublist(0, 8), [4, 2, 3, 5, 6, 3, 2, 4]);
      expect(enc.pieces.sublist(8, 16), List.filled(8, 1));
      expect(enc.pieces.sublist(48, 56), List.filled(8, 7));
      expect(enc.pieces.sublist(56, 64), [10, 8, 9, 11, 12, 9, 8, 10]);
      expect(enc.pieces.where((p) => p != 0), hasLength(32));
    });

    test('black to move mirrors ranks and swaps own/opponent colours', () {
      final g = ChessGame()..playText('e2e4');
      final enc = encodeBoard(g);
      expect(enc.flip, isTrue);
      // Black's own back rank is the first rank seen from Black's side.
      expect(enc.pieces.sublist(0, 8), [4, 2, 3, 5, 6, 3, 2, 4]);
      expect(enc.pieces.sublist(48, 56), [7, 7, 7, 7, 0, 7, 7, 7]); // e2 pawn gone
      expect(enc.ep, 0, reason: 'no legal ep capture after e2e4');
    });

    test('en passant only when a legal capture exists', () {
      final g = _fromFen('rnbqkbnr/1pp1pppp/p7/3pP3/8/8/PPPP1PPP/RNBQKBNR w KQkq d6 0 3');
      final enc = encodeBoard(g);
      expect(enc.ep, 4); // d-file
      expect(g.legalMoves().any((m) => m.isEnPassant && m.uci == 'e5d6'), isTrue);
      final after = ChessGame()
        ..playText('e2e4')
        ..playText('a7a6');
      expect(encodeBoard(after).ep, 0);
    });

    test('castling bits are relative to the side to move', () {
      final w = ChessGame()..playText('e2e4'); // black to move, all rights
      expect(encodeBoard(w).castle, 15);
      final g = _fromFen('r3k2r/8/8/8/8/8/8/R3K2R b Kq - 0 1');
      final enc = encodeBoard(g);
      expect(enc.flip, isTrue);
      // Black to move: own k/q are bits 0/1, white K/Q bits 2/3 → "Kq" = 0b110.
      expect(enc.castle, 6);
      final g2 = _fromFen('r3k2r/8/8/8/8/8/8/R3K2R b Kk - 0 1');
      expect(encodeBoard(g2).castle, 0x1 | 0x4);
    });

    test('policy index mirrors with the board', () {
      expect(pawnMoveIndex('e2e4', false), (4 + 8) * 64 + (4 + 24));
      expect(pawnMoveIndex('e7e5', true), (4 + 8) * 64 + (4 + 24));
      expect(pawnMoveIndex('a1a8', false), 0 * 64 + 56);
    });

    test('legal slots drop under-promotions and keep the queen', () {
      final g = _fromFen('8/4P3/8/8/8/8/8/k3K3 w - - 0 1');
      final slots = legalSlots(g, false);
      final promo = slots.where((s) => s.uci.startsWith('e7e8')).map((s) => s.uci).toList();
      expect(promo, ['e7e8q']);
      final g2 = _fromFen('8/4P3/8/8/8/8/8/k3K3 b - - 0 1');
      expect(legalSlots(g2, true).where((s) => s.uci.startsWith('e7e8')).isEmpty, isTrue);
    });
  });

  group('safetensors reader', () {
    Uint8List build(Map<String, dynamic> header, List<int> data) {
      final h = header.toString().codeUnits.toList(); // replaced below
      return Uint8List.fromList(h + data);
    }

    test('decodes F32 and BF16 tensors and rejects garbage', () {
      // Hand-built file: {"a": F32[2], "b": BF16[2]} with a=1.5,-2.0, b=1.0,-5.0.
      const json =
          '{"a":{"dtype":"F32","shape":[2],"data_offsets":[0,8]},"b":{"dtype":"BF16","shape":[2],"data_offsets":[8,12]}}';
      final jb = json.codeUnits;
      final bd = ByteData(12);
      bd.setFloat32(0, 1.5, Endian.little);
      bd.setFloat32(4, -2.0, Endian.little);
      bd.setUint16(8, 0x3f80, Endian.little); // 1.0
      bd.setUint16(10, 0xc0a0, Endian.little); // -5.0
      final out = BytesBuilder()
        ..add((ByteData(8)..setUint64(0, jb.length, Endian.little)).buffer.asUint8List())
        ..add(jb)
        ..add(bd.buffer.asUint8List());
      final f = SafetensorsFile.fromBytes(out.toBytes());
      expect(f.names.toSet(), {'a', 'b'});
      expect(f.tensor('a').data, [1.5, -2.0]);
      expect(f.tensor('b').data, [1.0, -5.0]);
      expect(f.shapeOf('b'), [2]);
      expect(f.dtypeOf('a'), 'F32');
      expect(() => f.tensor('missing'), throwsArgumentError);
      expect(() => SafetensorsFile.fromBytes(Uint8List(3)), throwsFormatException);
      expect(() => SafetensorsFile.fromBytes(Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0, 0])), throwsFormatException);
      expect(build, isNotNull);
      expect(SafetensorsFile.bf16ToFloat(0x3f80), 1.0);
    });

    test('config parses upstream json with defaults for missing keys', () {
      final c = PawnConfig.fromJson({'dim': 128, 'layers': 5, 'heads': 4, 'gab': false});
      expect(c.dim, 128);
      expect(c.layers, 5);
      expect(c.gab, isFalse);
      expect(c.mlpMult, 2.0);
      expect(c.mlpHidden, 256);
      expect(c.headDim, 32);
      expect(const PawnConfig().layers, 8);
    });
  });

  group('Pawn weights (skipped without the 2 MB file)', () {
    final has = File(_weights).existsSync();

    test('loads 145 tensors and reports shape mismatches', () {
      final m = PawnModel.load(_weights);
      expect(m.tensorCount, 145);
      expect(() => SafetensorsFile.fromBytes(Uint8List(0)), throwsFormatException);
      expect(() => PawnModel.fromSafetensors(SafetensorsFile.fromBytes(Uint8List(0)), const PawnConfig()), throwsFormatException);
    }, skip: !has);

    test('forward matches the NumPy reference (logits, value, best move)', () {
      final m = PawnModel.load(_weights);
      // Expected values from a NumPy re-implementation of pawn/model.py on the
      // same weights. Tolerance is BF16→F32 rounding (~1e-4 relative).
      void check(ChessGame g, double value, String best, double bestScore, List<double> logits6) {
        final enc = encodeBoard(g);
        final r = m.forward(enc.pieces, enc.castle, enc.ep);
        expect(r.value, closeTo(value, 2e-4));
        for (var i = 0; i < 6; i++) {
          expect(r.logits[i], closeTo(logits6[i], 2e-3), reason: 'logit[$i]');
        }
        final ev = m.bestMove(g);
        final slot = legalSlots(g, enc.flip).firstWhere((s) => s.index == ev.bestIndex);
        expect(slot.uci, best);
        expect(ev.bestScore, closeTo(bestScore, 2e-3));
        // Every legal slot must be a legal move of the game.
        final legalUci = g.legalMoves().map((x) => x.uci).toSet();
        for (final s in legalSlots(g, enc.flip)) {
          expect(legalUci, contains(s.uci));
        }
      }

      check(
        ChessGame(),
        0.524750,
        'e2e4',
        14.27247,
        [-6.80748, -6.01441, -5.30839, -4.95474, -7.71229, -8.12446],
      );
      check(
        ChessGame()..playText('e2e4'),
        0.478568,
        'c7c5',
        13.14283,
        [-7.74295, -5.85835, -5.56159, -5.08918, -7.84094, -8.22917],
      );
      check(
        ChessGame()
          ..playText('e2e4')
          ..playText('e7e5')
          ..playText('g1f3'),
        0.472463,
        'g8f6',
        13.19241,
        [-7.14740, -6.58242, -6.40318, -5.78234, -7.78900, -8.68584],
      );
      check(
        _fromFen('r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1'),
        0.402598,
        'e2a6',
        14.76612,
        [-4.77333, 5.64967, 2.68472, 5.91483, -5.83996, -1.54164],
      );
      check(
        _fromFen('r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R b KQkq - 0 1'),
        0.775662,
        'b4c3',
        14.61572,
        [-3.51196, 6.61444, 4.78086, 3.94059, -4.83251, 0.74707],
      );
      check(
        _fromFen('8/4P3/8/8/8/8/1p6/k3K3 w - - 0 1'),
        0.357928,
        'e7e8q',
        14.03394,
        [-10.56446, -8.77845, -10.48746, -7.28297, -10.58577, -6.66563],
      );
      check(
        _fromFen('rnbqkbnr/1pp1pppp/p7/3pP3/8/8/PPPP1PPP/RNBQKBNR w KQkq d6 0 3'),
        0.540068,
        'd2d4',
        14.79150,
        [-7.29019, -6.06954, -5.65186, -4.98035, -7.30208, -7.74580],
      );
      check(
        ChessGame()
          ..playText('a2a4')
          ..playText('b7b5'),
        0.594743,
        'a4b5',
        16.43956,
        [-3.18347, -4.37191, -2.51936, -3.77849, -8.32477, -3.80306],
      );
    }, skip: !has);

    test('bestMove is deterministic at temperature 0 and plays legal moves in a self-play line', () {
      final m = PawnModel.load(_weights);
      final g = ChessGame();
      final a = m.bestMove(g);
      final b = m.bestMove(g);
      expect(a.bestIndex, b.bestIndex);
      final seen = <String>{};
      for (var ply = 0; ply < 12 && !g.over; ply++) {
        final ev = m.bestMove(g);
        final slot = legalSlots(g, encodeBoard(g).flip).firstWhere((s) => s.index == ev.bestIndex);
        expect(seen.add(g.fenKey) || ev.value <= 0.6, isTrue);
        expect(g.playText(slot.uci), isTrue, reason: 'Pawn move ${slot.uci} must be legal');
      }
      expect(g.history.length, 12);
    }, skip: !has);

    test('temperature sampling only picks legal moves and respects the seed', () {
      final m = PawnModel.load(_weights);
      final g = ChessGame();
      final legal = legalSlots(g, false).map((s) => s.index).toSet();
      final first = <int>{};
      for (var i = 0; i < 20; i++) {
        final ev = m.bestMove(g, temperature: 1.0, random: math.Random(i));
        expect(legal, contains(ev.bestIndex));
        first.add(ev.bestIndex);
      }
      expect(first, isNotEmpty);
      // A fixed seed is reproducible.
      final r1 = m.bestMove(g, temperature: 1.0, random: math.Random(7));
      final r2 = m.bestMove(g, temperature: 1.0, random: math.Random(7));
      expect(r1.bestIndex, r2.bestIndex);
    }, skip: !has);
  });
}
