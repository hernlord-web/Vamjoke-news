/// Pawn: a tiny searchless chess transformer (0.94M parameters), ported to
/// pure Dart so it runs on-device with no native ML runtime.
///
/// Upstream: `github.com/d3xvn/pawn` (MLX, MIT). The weights are a
/// `pawn-*.safetensors` + `pawn-*.json` config pair. This file implements:
///
///  * a dependency-free safetensors reader (F32 + BF16 tensors),
///  * the exact forward pass: 64 square tokens (piece, square, castling and
///    en-passant embeddings) → 8 pre-norm blocks (QK-norm attention with a
///    Geometric Attention Bias, SwiGLU MLP) → bilinear from/to policy head
///    (4096 logits) and a win-probability value head,
///  * legal-move masking over [ChessGame.legalMoves] (under-promotions share
///    the queen's from/to slot and are dropped),
///  * the upstream repetition filter (when the value head says the side to
///    move is winning, skip moves that repeat a position).
///
/// The network always sees the board from the side to move, ranks mirrored
/// (`sq ^ 56`) when Black is to move.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../chess.dart';

/// Hyper-parameters stored next to the weights (`pawn-*.json`).
class PawnConfig {
  const PawnConfig({
    this.dim = 96,
    this.layers = 8,
    this.heads = 4,
    this.mlpMult = 2.0,
    this.gab = true,
    this.gabPool = 4,
    this.gabHidden = 32,
    this.gabTemplates = 16,
    this.policyDim = 32,
    this.valueDim = 8,
  });

  factory PawnConfig.fromJson(Map<String, dynamic> j) => PawnConfig(
        dim: (j['dim'] as num?)?.toInt() ?? 96,
        layers: (j['layers'] as num?)?.toInt() ?? 8,
        heads: (j['heads'] as num?)?.toInt() ?? 4,
        mlpMult: (j['mlp_mult'] as num?)?.toDouble() ?? 2.0,
        gab: j['gab'] as bool? ?? true,
        gabPool: (j['gab_pool'] as num?)?.toInt() ?? 4,
        gabHidden: (j['gab_hidden'] as num?)?.toInt() ?? 32,
        gabTemplates: (j['gab_templates'] as num?)?.toInt() ?? 16,
        policyDim: (j['policy_dim'] as num?)?.toInt() ?? 32,
        valueDim: (j['value_dim'] as num?)?.toInt() ?? 8,
      );

  final int dim, layers, heads, gabPool, gabHidden, gabTemplates, policyDim, valueDim;
  final double mlpMult;
  final bool gab;

  int get mlpHidden => (mlpMult * dim).toInt();
  int get headDim => dim ~/ heads;
}

/// A float tensor with its original shape (row-major).
class PawnTensor {
  PawnTensor(this.shape, this.data);
  final List<int> shape;
  final Float32List data;
}

/// Minimal reader for the safetensors container (JSON header + raw buffers).
/// Supports F32 and BF16 — the two dtypes Pawn weights use.
class SafetensorsFile {
  SafetensorsFile._(this._bytes, this._dataStart, this._header);
  final Uint8List _bytes;
  final int _dataStart;
  final Map<String, dynamic> _header;

  static SafetensorsFile read(String path) {
    final bytes = File(path).readAsBytesSync();
    return SafetensorsFile.fromBytes(bytes);
  }

  static SafetensorsFile fromBytes(Uint8List bytes) {
    if (bytes.length < 8) throw const FormatException('Not a safetensors file: too short.');
    final view = ByteData.sublistView(bytes);
    final n = view.getUint64(0, Endian.little);
    if (n <= 0 || 8 + n > bytes.length) throw const FormatException('Not a safetensors file: bad header length.');
    final header = jsonDecode(utf8.decode(bytes.sublist(8, 8 + n)));
    if (header is! Map<String, dynamic>) throw const FormatException('Not a safetensors file: header is not an object.');
    return SafetensorsFile._(bytes, 8 + n, header);
  }

  Map<String, dynamic> get metadata => (_header['__metadata__'] as Map?)?.cast<String, dynamic>() ?? const {};
  Iterable<String> get names => _header.keys.where((k) => k != '__metadata__');

  bool has(String name) => _header.containsKey(name);

  List<int> shapeOf(String name) {
    final e = _header[name];
    if (e == null) throw ArgumentError('Missing tensor $name');
    return ((e as Map)['shape'] as List).cast<int>();
  }

  String dtypeOf(String name) => (_header[name] as Map)['dtype'] as String;

  PawnTensor tensor(String name) {
    final e = _header[name];
    if (e == null) throw ArgumentError('Missing tensor $name');
    final dtype = e['dtype'] as String;
    final shape = (e['shape'] as List).cast<int>();
    final offsets = (e['data_offsets'] as List).cast<int>();
    final start = _dataStart + offsets[0];
    final end = _dataStart + offsets[1];
    final count = shape.fold<int>(1, (a, b) => a * b);
    final out = Float32List(count);
    if (dtype == 'F32') {
      if ((end - start) != count * 4) throw FormatException('Bad F32 length for $name');
      final bd = ByteData.sublistView(_bytes, start, end);
      for (var i = 0; i < count; i++) {
        out[i] = bd.getFloat32(i * 4, Endian.little);
      }
    } else if (dtype == 'BF16') {
      if ((end - start) != count * 2) throw FormatException('Bad BF16 length for $name');
      final bd = ByteData.sublistView(_bytes, start, end);
      for (var i = 0; i < count; i++) {
        out[i] = bf16ToFloat(bd.getUint16(i * 2, Endian.little));
      }
    } else {
      throw UnsupportedError('Unsupported tensor dtype $dtype for $name');
    }
    return PawnTensor(shape, out);
  }

  static double bf16ToFloat(int bits) {
    final f32 = Float32List.fromList([0]);
    Int32List.sublistView(f32)[0] = (bits & 0xFFFF) << 16;
    return f32[0];
  }
}

// ---------------------------------------------------------------------------
// Board encoding (matches pawn/board.py)
// ---------------------------------------------------------------------------
const _pawnPieces = 'PNBRQK';

/// Piece code relative to the side to move: 1..6 = own (P,N,B,R,Q,K), 7..12 =
/// opponent — `OWN`/`OPP` in pawn/board.py.
int _pieceIndex(String ch, bool flip) {
  final up = ch.toUpperCase();
  final base = _pawnPieces.indexOf(up) + 1; // P=1 ... K=6
  final white = ch == up;
  return white != flip ? base : base + 6;
}

/// Encodes the side-to-move's view of [game]: 64 piece tokens (0 = empty,
/// 1..6 = own P,N,B,R,Q,K, 7..12 = opponent), castling index (0..15) and
/// en-passant file (0 = none, 1..8 = a..h).
({List<int> pieces, int castle, int ep, bool flip}) encodeBoard(ChessGame game) {
  final flip = game.turn == 'b';
  final pieces = List<int>.filled(64, 0);
  for (var sq = 0; sq < 64; sq++) {
    final p = game.board[sq];
    if (p == '.') continue;
    // ChessGame indexes a8=0..h1=63; the model indexes a1=0..h8=63 (like
    // python-chess), then mirrors ranks when Black is to move.
    final modelSq = (sq ^ 56) ^ (flip ? 56 : 0);
    pieces[modelSq] = _pieceIndex(p, flip);
  }
  var castle = 0;
  if (flip) {
    if (game.bCastleK) castle |= 1;
    if (game.bCastleQ) castle |= 2;
    if (game.wCastleK) castle |= 4;
    if (game.wCastleQ) castle |= 8;
  } else {
    if (game.wCastleK) castle |= 1;
    if (game.wCastleQ) castle |= 2;
    if (game.bCastleK) castle |= 4;
    if (game.bCastleQ) castle |= 8;
  }
  // `ChessGame.ep` is the en-passant *target* square (like a FEN). Like
  // python-chess (and the Lichess FENs Pawn was trained on) only report it
  // when the side to move can actually capture.
  final epSq = game.ep;
  final ep = epSq == null || !_hasEnPassant(game, epSq) ? 0 : (epSq % 8) + 1;
  return (pieces: pieces, castle: castle, ep: ep, flip: flip);
}

/// True when the side to move has a legal en-passant capture on [target].
bool _hasEnPassant(ChessGame game, int target) {
  for (final m in game.legalMoves()) {
    if (m.isEnPassant && m.to == target) return true;
  }
  return false;
}

/// Policy index (from * 64 + to) for a UCI move in the encoded (mirrored) view.
int pawnMoveIndex(String uci, bool flip) {
  var from = (uci.codeUnitAt(0) - 97) + 8 * (uci.codeUnitAt(1) - 49);
  var to = (uci.codeUnitAt(2) - 97) + 8 * (uci.codeUnitAt(3) - 49);
  if (flip) {
    from ^= 56;
    to ^= 56;
  }
  return from * 64 + to;
}

// ---------------------------------------------------------------------------
// Raw math helpers
// ---------------------------------------------------------------------------
/// Exact GELU (`x * (1 + erf(x / sqrt(2))) / 2`), matching MLX's default
/// `nn.gelu` (no tanh approximation).
double _gelu(double x) => 0.5 * x * (1 + _erf(x * 0.7071067811865475));

/// Abramowitz & Stegun 7.1.26 — |error| < 1.5e-7 everywhere.
double _erf(double x) {
  final sign = x < 0 ? -1.0 : 1.0;
  final a = x.abs();
  final t = 1 / (1 + 0.3275911 * a);
  final y = 1 -
      (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) *
          t *
          math.exp(-a * a);
  return sign * y;
}

double _silu(double x) => x / (1 + math.exp(-x));

/// y[i] = sum_k W[i * K + k] * x[k]  (W is [out, in]).
Float32List _linear(Float32List w, Float32List? b, Float32List x, int outDim, int inDim) {
  final y = Float32List(outDim);
  for (var i = 0; i < outDim; i++) {
    var s = 0.0;
    final row = i * inDim;
    for (var k = 0; k < inDim; k++) {
      s += w[row + k] * x[k];
    }
    y[i] = b == null ? s : s + b[i];
  }
  return y;
}

void _rmsNorm(Float32List x, Float32List w, Float32List out, int n, {double eps = 1e-5}) {
  var ss = 0.0;
  for (var i = 0; i < n; i++) {
    ss += x[i] * x[i];
  }
  final inv = 1 / math.sqrt(ss / n + eps);
  for (var i = 0; i < n; i++) {
    out[i] = x[i] * inv * w[i];
  }
}

void _layerNorm(Float32List x, Float32List w, Float32List b, Float32List out, int n, {double eps = 1e-5}) {
  var mean = 0.0;
  for (var i = 0; i < n; i++) {
    mean += x[i];
  }
  mean /= n;
  var v = 0.0;
  for (var i = 0; i < n; i++) {
    final d = x[i] - mean;
    v += d * d;
  }
  final inv = 1 / math.sqrt(v / n + eps);
  for (var i = 0; i < n; i++) {
    out[i] = (x[i] - mean) * inv * w[i] + b[i];
  }
}

// ---------------------------------------------------------------------------
// Model
// ---------------------------------------------------------------------------
class _Block {
  _Block(this.cfg, Map<String, PawnTensor> t, int index) {
    final p = 'blocks.$index.';
    final d = cfg.dim;
    final hd = cfg.headDim;
    final hid = cfg.mlpHidden;
    n1 = t['${p}n1.weight']!.data;
    qkv = t['${p}qkv.weight']!.data;
    qn = t['${p}qn.weight']!.data;
    kn = t['${p}kn.weight']!.data;
    proj = t['${p}proj.weight']!.data;
    n2 = t['${p}n2.weight']!.data;
    up = t['${p}up.weight']!.data;
    down = t['${p}down.weight']!.data;
    if (cfg.gab) {
      gabCompressW = t['${p}gab.compress.weight']!.data;
      gabCompressB = t['${p}gab.compress.bias']!.data;
      gabN1W = t['${p}gab.norm1.weight']!.data;
      gabN1B = t['${p}gab.norm1.bias']!.data;
      gabMixW = t['${p}gab.mix.weight']!.data;
      gabMixB = t['${p}gab.mix.bias']!.data;
      gabN2W = t['${p}gab.norm2.weight']!.data;
      gabN2B = t['${p}gab.norm2.bias']!.data;
    }
    assert(qkv.length == 3 * d * d && proj.length == d * d && up.length == 2 * hid * d && down.length == d * hid);
    assert(qn.length == hd && kn.length == hd && n1.length == d && n2.length == d);
  }

  final PawnConfig cfg;
  late final Float32List n1, qkv, qn, kn, proj, n2, up, down;
  late final Float32List gabCompressW, gabCompressB, gabN1W, gabN1B, gabMixW, gabMixB, gabN2W, gabN2B;

  /// Applies the block in place on [x] (shape [64, dim]).
  void forward(Float32List x, Float32List templatesW, Float32List templatesB) {
    final c = cfg;
    final d = c.dim, h = c.heads, hd = c.headDim, hid = c.mlpHidden;
    final y = Float32List(64 * d);
    final tmp = Float32List(d);
    // Pre-norm 1 + QKV projection.
    final qkvAll = Float32List(64 * 3 * d);
    for (var s = 0; s < 64; s++) {
      final off = s * d;
      _rmsNorm(Float32List.sublistView(x, off, off + d), n1, tmp, d);
      final qkvOut = _linear(qkv, null, tmp, 3 * d, d);
      qkvAll.setRange(off * 3, off * 3 + 3 * d, qkvOut);
      y.setRange(off, off + d, tmp);
    }
    // Geometric Attention Bias: pool each square's channels, mix the shared
    // 64x64 template bank per head → [h, 64, 64].
    final bias = Float32List(h * 64 * 64);
    if (c.gab) {
      final pool = c.gabPool;
      final pooled = Float32List(64 * pool);
      final perSquare = d ~/ pool;
      for (var s = 0; s < 64; s++) {
        final off = s * d;
        for (var p = 0; p < pool; p++) {
          var acc = 0.0;
          for (var j = 0; j < perSquare; j++) {
            acc += y[off + p * perSquare + j];
          }
          pooled[s * pool + p] = acc / perSquare;
        }
      }
      final cw = gabCompressW, cb = gabCompressB;
      final gh = c.gabHidden;
      final hz = Float32List(gh);
      for (var i = 0; i < gh; i++) {
        var acc = cb[i];
        final row = i * (64 * pool);
        for (var k = 0; k < 64 * pool; k++) {
          acc += cw[row + k] * pooled[k];
        }
        hz[i] = _gelu(acc);
      }
      final nn = Float32List(gh);
      _layerNorm(hz, gabN1W, gabN1B, nn, gh);
      final mixOut = _linear(gabMixW, gabMixB, nn, h * c.gabTemplates, gh);
      for (var i = 0; i < mixOut.length; i++) {
        mixOut[i] = _gelu(mixOut[i]);
      }
      final tmpl = Float32List(h * c.gabTemplates);
      for (var head = 0; head < h; head++) {
        final seg = Float32List.sublistView(mixOut, head * c.gabTemplates, (head + 1) * c.gabTemplates);
        final outSeg = Float32List.sublistView(tmpl, head * c.gabTemplates, (head + 1) * c.gabTemplates);
        _layerNorm(seg, gabN2W, gabN2B, outSeg, c.gabTemplates);
      }
      // templates(z): [4096, T] matmul with z [T] → [4096] per head.
      final tw = templatesW, tb = templatesB, T = c.gabTemplates;
      for (var head = 0; head < h; head++) {
        final base = head * 64 * 64;
        final zoff = head * T;
        for (var i = 0; i < 4096; i++) {
          var acc = tb[i];
          final row = i * T;
          for (var k = 0; k < T; k++) {
            acc += tw[row + k] * tmpl[zoff + k];
          }
          bias[base + i] = acc;
        }
      }
    }
    // Attention per head with QK-norm.
    final qnTmp = Float32List(hd), knTmp = Float32List(hd);
    final out = Float32List(64 * d);
    final scale = 1 / math.sqrt(hd);
    final scores = Float32List(64);
    final probs = Float32List(64);
    for (var head = 0; head < h; head++) {
      for (var s = 0; s < 64; s++) {
        final qoff = s * 3 * d + head * hd;
        _rmsNorm(Float32List.sublistView(qkvAll, qoff, qoff + hd), qn, qnTmp, hd);
        final qstore = s * hd;
        // Keep normalised q in a scratch buffer (reuse out's head slice later).
        _normCache.setRange(qstore, qstore + hd, qnTmp);
      }
      for (var s = 0; s < 64; s++) {
        final koff = s * 3 * d + d + head * hd;
        _rmsNorm(Float32List.sublistView(qkvAll, koff, koff + hd), kn, knTmp, hd);
        _normCacheK.setRange(s * hd, s * hd + hd, knTmp);
      }
      final bbase = head * 4096;
      for (var i = 0; i < 64; i++) {
        var mx = -1e30;
        for (var j = 0; j < 64; j++) {
          var dot = 0.0;
          final qo = i * hd, ko = j * hd;
          for (var k = 0; k < hd; k++) {
            dot += _normCache[qo + k] * _normCacheK[ko + k];
          }
          final sc = dot * scale + (c.gab ? bias[bbase + i * 64 + j] : 0.0);
          scores[j] = sc;
          if (sc > mx) mx = sc;
        }
        var sum = 0.0;
        for (var j = 0; j < 64; j++) {
          final e = math.exp(scores[j] - mx);
          probs[j] = e;
          sum += e;
        }
        for (var j = 0; j < 64; j++) {
          final p = probs[j] / sum;
          final vo = j * 3 * d + 2 * d + head * hd;
          final oo = i * d + head * hd;
          for (var k = 0; k < hd; k++) {
            out[oo + k] += p * qkvAll[vo + k];
          }
        }
      }
    }
    // Output projection + residual.
    for (var s = 0; s < 64; s++) {
      final off = s * d;
      final proj = _linear(this.proj, null, Float32List.sublistView(out, off, off + d), d, d);
      for (var k = 0; k < d; k++) {
        x[off + k] += proj[k];
      }
    }
    // Pre-norm 2 + SwiGLU MLP + residual.
    for (var s = 0; s < 64; s++) {
      final off = s * d;
      _rmsNorm(Float32List.sublistView(x, off, off + d), n2, tmp, d);
      final u = _linear(up, null, tmp, 2 * hid, d);
      final act = Float32List(hid);
      for (var k = 0; k < hid; k++) {
        act[k] = _silu(u[k]) * u[hid + k];
      }
      final downOut = _linear(down, null, act, d, hid);
      for (var k = 0; k < d; k++) {
        x[off + k] += downOut[k];
      }
    }
  }

  // Scratch buffers reused across heads (the model is used single-threaded).
  static final Float32List _normCache = Float32List(64 * 64);
  static final Float32List _normCacheK = Float32List(64 * 64);
}

/// Result of one Pawn forward pass.
class PawnEval {
  const PawnEval({required this.logits, required this.value, required this.bestIndex, required this.bestScore});
  /// 4096 policy logits (from * 64 + to, side-to-move view).
  final Float32List logits;

  /// Win probability for the side to move (0..1).
  final double value;

  /// Highest-scoring legal from/to slot and its logit.
  final int bestIndex;
  final double bestScore;
}

class PawnModel {
  PawnModel._(this.cfg, this._tensors);
  final PawnConfig cfg;
  final Map<String, PawnTensor> _tensors;
  late final List<_Block> _blocks;
  late final Float32List _piece, _square, _castle, _ep, _templatesW, _templatesB, _norm, _pqW, _pqB, _pkW, _pkB, _v1W, _v1B, _v2W, _v2B, _v3W, _v3B;

  int get tensorCount => _tensors.length;

  /// Test hook: runs the embedding + blocks and returns the residual stream
  /// after each block (length = layers + 1; entry 0 is the embeddings).
  @visibleForTesting
  List<List<double>> debugBlockStates(List<int> pieces, int castle, int ep) {
    final c = cfg, d = c.dim;
    final x = Float32List(64 * d);
    for (var s = 0; s < 64; s++) {
      final po = pieces[s] * d, so = s * d;
      for (var k = 0; k < d; k++) {
        x[so + k] = _piece[po + k] + _square[so + k] + _castle[castle * d + k] + _ep[ep * d + k];
      }
    }
    final out = <List<double>>[List<double>.of(x)];
    for (final b in _blocks) {
      b.forward(x, _templatesW, _templatesB);
      out.add(List<double>.of(x));
    }
    return out;
  }

  /// Loads `pawn.safetensors` + sibling `.json` config ([jsonPath] overrides).
  static PawnModel load(String weightsPath, {String? jsonPath}) {
    final cfgPath = jsonPath ?? weightsPath.replaceFirst(RegExp(r'\.safetensors$'), '.json');
    PawnConfig cfg = const PawnConfig();
    final jf = File(cfgPath);
    if (jf.existsSync()) {
      final j = jsonDecode(jf.readAsStringSync());
      if (j is Map<String, dynamic>) cfg = PawnConfig.fromJson(j);
    }
    return PawnModel.fromSafetensors(SafetensorsFile.read(weightsPath), cfg);
  }

  static PawnModel fromSafetensors(SafetensorsFile f, PawnConfig cfg) {
    final t = <String, PawnTensor>{};
    for (final n in f.names) {
      t[n] = f.tensor(n);
    }
    final m = PawnModel._(cfg, t);
    m._init();
    return m;
  }

  void _init() {
    final t = _tensors;
    PawnTensor need(String n) {
      final v = t[n];
      if (v == null) throw FormatException('Pawn weights are missing tensor "$n"');
      return v;
    }

    final c = cfg, d = c.dim;
    _piece = need('piece.weight').data;
    _square = need('square').data;
    _castle = need('castle.weight').data;
    _ep = need('ep.weight').data;
    _templatesW = c.gab ? need('templates.weight').data : Float32List(0);
    _templatesB = c.gab ? need('templates.bias').data : Float32List(0);
    _norm = need('norm.weight').data;
    _pqW = need('pq.weight').data;
    _pqB = need('pq.bias').data;
    _pkW = need('pk.weight').data;
    _pkB = need('pk.bias').data;
    _v1W = need('v1.weight').data;
    _v1B = need('v1.bias').data;
    _v2W = need('v2.weight').data;
    _v2B = need('v2.bias').data;
    _v3W = need('v3.weight').data;
    _v3B = need('v3.bias').data;
    _blocks = [for (var i = 0; i < c.layers; i++) _Block(c, t, i)];
    final ok = _piece.length == 13 * d &&
        _square.length == 64 * d &&
        _castle.length == 16 * d &&
        _ep.length == 9 * d &&
        _norm.length == d &&
        _pqW.length == c.policyDim * d &&
        _pkW.length == c.policyDim * d &&
        _v1W.length == c.valueDim * d &&
        _v2W.length == 64 * 64 * c.valueDim &&
        _v3W.length == 64 &&
        (!c.gab || (_templatesW.length == 4096 * c.gabTemplates && _templatesB.length == 4096));
    if (!ok) throw const FormatException('Pawn weights do not match the model configuration.');
  }

  /// Forward pass on an encoded position.
  ({Float32List logits, double value}) forward(List<int> pieces, int castle, int ep) {
    final c = cfg, d = c.dim;
    final x = Float32List(64 * d);
    for (var s = 0; s < 64; s++) {
      final po = pieces[s] * d, so = s * d;
      for (var k = 0; k < d; k++) {
        x[so + k] = _piece[po + k] + _square[so + k] + _castle[castle * d + k] + _ep[ep * d + k];
      }
    }
    for (final b in _blocks) {
      b.forward(x, _templatesW, _templatesB);
    }
    final normed = Float32List(64 * d);
    final tmp = Float32List(d);
    for (var s = 0; s < 64; s++) {
      final off = s * d;
      _rmsNorm(Float32List.sublistView(x, off, off + d), _norm, tmp, d);
      normed.setRange(off, off + d, tmp);
    }
    // Bilinear policy head: pq(x) @ pk(x)^T, scaled by 1/sqrt(policy_dim).
    final pd = c.policyDim;
    final q = Float32List(64 * pd), k = Float32List(64 * pd);
    for (var s = 0; s < 64; s++) {
      final xs = Float32List.sublistView(normed, s * d, s * d + d);
      q.setRange(s * pd, (s + 1) * pd, _linear(_pqW, _pqB, xs, pd, d));
      k.setRange(s * pd, (s + 1) * pd, _linear(_pkW, _pkB, xs, pd, d));
    }
    final scale = 1 / math.sqrt(pd);
    final logits = Float32List(4096);
    for (var f = 0; f < 64; f++) {
      final fo = f * pd, lo = f * 64;
      for (var to = 0; to < 64; to++) {
        final to2 = to * pd;
        var dot = 0.0;
        for (var j = 0; j < pd; j++) {
          dot += q[fo + j] * k[to2 + j];
        }
        logits[lo + to] = dot * scale;
      }
    }
    // Value head: gelu(v1) → gelu(v2) → v3 → sigmoid.
    final vd = c.valueDim;
    final h1 = Float32List(64 * vd);
    for (var s = 0; s < 64; s++) {
      final xs = Float32List.sublistView(normed, s * d, s * d + d);
      final o = _linear(_v1W, _v1B, xs, vd, d);
      for (var j = 0; j < vd; j++) {
        h1[s * vd + j] = _gelu(o[j]);
      }
    }
    final h2 = _linear(_v2W, _v2B, h1, 64, 64 * vd);
    for (var j = 0; j < 64; j++) {
      h2[j] = _gelu(h2[j]);
    }
    final logit = _linear(_v3W, _v3B, h2, 1, 64)[0];
    final value = 1 / (1 + math.exp(-logit));
    return (logits: logits, value: value);
  }

  /// Evaluates [game] and picks a move among the legal ones.
  ///
  /// [temperature] 0 picks the arg-max; above 0 samples from the softmax.
  /// When [avoidRepetition] is true and the value head says the side to move
  /// is winning (value > 0.6), moves that would immediately repeat a
  /// position are skipped, exactly like the upstream engine.
  PawnEval bestMove(ChessGame game, {double temperature = 0, math.Random? random, bool avoidRepetition = true}) {
    final enc = encodeBoard(game);
    final result = forward(enc.pieces, enc.castle, enc.ep);
    final logits = result.logits;
    final legal = legalSlots(game, enc.flip);
    if (legal.isEmpty) {
      return PawnEval(logits: logits, value: result.value, bestIndex: -1, bestScore: double.negativeInfinity);
    }
    var pool = legal;
    if (avoidRepetition && result.value > 0.6) {
      final fresh = <int>[];
      for (final slot in legal) {
        final m = _moveForSlot(game, slot.uci);
        if (m == null) continue;
        if (!_wouldRepeat(game, m)) fresh.add(slot.index);
      }
      if (fresh.isNotEmpty) pool = [for (final i in fresh) legal.firstWhere((s) => s.index == i)];
    }
    if (temperature <= 0 || pool.length == 1) {
      var best = pool.first.index;
      var bestScore = logits[best];
      for (final s in pool) {
        if (logits[s.index] > bestScore) {
          bestScore = logits[s.index];
          best = s.index;
        }
      }
      return PawnEval(logits: logits, value: result.value, bestIndex: best, bestScore: bestScore);
    }
    final rng = random ?? math.Random();
    var mx = double.negativeInfinity;
    for (final s in pool) {
      mx = math.max(mx, logits[s.index]);
    }
    var sum = 0.0;
    final weights = Float64List(pool.length);
    for (var i = 0; i < pool.length; i++) {
      weights[i] = math.exp((logits[pool[i].index] - mx) / temperature);
      sum += weights[i];
    }
    var r = rng.nextDouble() * sum;
    var pick = pool.last.index;
    for (var i = 0; i < pool.length; i++) {
      r -= weights[i];
      if (r <= 0) {
        pick = pool[i].index;
        break;
      }
    }
    return PawnEval(logits: logits, value: result.value, bestIndex: pick, bestScore: logits[pick]);
  }
}

/// A legal move and its policy slot (from * 64 + to in the encoded view).
class PawnSlot {
  const PawnSlot(this.index, this.uci);
  final int index;
  final String uci;
}

/// Legal moves of [game] mapped to policy slots; under-promotions share the
/// queen's slot and are dropped (the queen promotion is kept).
List<PawnSlot> legalSlots(ChessGame game, bool flip) {
  final out = <PawnSlot>[];
  final seen = <int>{};
  for (final m in game.legalMoves()) {
    if (m.promotion != null && m.promotion!.toLowerCase() != 'q') continue;
    final uci = '${String.fromCharCode(97 + m.from % 8)}${8 - m.from ~/ 8}${String.fromCharCode(97 + m.to % 8)}${8 - m.to ~/ 8}${m.promotion == null ? '' : m.promotion!.toLowerCase()}';
    final idx = pawnMoveIndex(uci, flip);
    if (!seen.add(idx)) continue;
    out.add(PawnSlot(idx, uci));
  }
  return out;
}

ChessMove? _moveForSlot(ChessGame game, String uci) {
  for (final m in game.legalMoves()) {
    final s = '${String.fromCharCode(97 + m.from % 8)}${8 - m.from ~/ 8}${String.fromCharCode(97 + m.to % 8)}${8 - m.to ~/ 8}${m.promotion == null ? '' : m.promotion!.toLowerCase()}';
    if (s == uci) return m;
  }
  return null;
}

/// True when playing [m] would land on a position already seen in the game.
bool _wouldRepeat(ChessGame game, ChessMove m) {
  final probe = game.copy();
  if (!probe.play(m)) return false;
  return (probe.repetition[_repetitionKey(probe)] ?? 0) >= 2;
}

/// Position key without move counters (two-fold repetition, like python-chess).
String _repetitionKey(ChessGame g) => '${g.board.join()}|${g.turn}|${g.fenString()}|${g.ep ?? '-'}';
