/// A small, dependency-free reader for the GGUF container header.
///
/// The app only needs the first few kilobytes of a model to tell the user
/// what they are about to load (architecture, parameter count, context
/// length, quantization) and to reject files that are not GGUF models before
/// copying gigabytes into private storage.
library;

import 'dart:io';
import 'dart:typed_data';

class GgufHeader {
  const GgufHeader({
    required this.magic,
    required this.version,
    required this.tensorCount,
    required this.metadataCount,
    this.architecture,
    this.name,
    this.contextLength,
    this.blockCount,
    this.embeddingLength,
    this.attentionHeadCount,
    this.attentionHeadCountKv,
    this.keyLength,
    this.valueLength,
    this.fileType,
    this.alignment,
  });

  final String magic;
  final int version;
  final int tensorCount;
  final int metadataCount;
  final String? architecture;
  final String? name;
  final int? contextLength;
  final int? blockCount;
  final int? embeddingLength;

  /// `<arch>.attention.head_count` — number of attention heads (query).
  final int? attentionHeadCount;

  /// `<arch>.attention.head_count_kv` — number of KV heads (GQA/MQA).
  final int? attentionHeadCountKv;

  /// `<arch>.attention.key_length` — per-head key dimension, when the file
  /// states it explicitly. Falls back to `embeddingLength / headCount` in
  /// [headDimension].
  final int? keyLength;

  /// `<arch>.attention.value_length` — per-head value dimension, when stated.
  final int? valueLength;

  final int? fileType;
  final int? alignment;

  /// Per-head key dimension that llama.cpp will use for this model, or null
  /// when it cannot be determined from the header.
  int? get headDimension {
    final explicit = keyLength;
    if (explicit != null && explicit > 0) return explicit;
    final emb = embeddingLength, heads = attentionHeadCount;
    if (emb != null && heads != null && heads > 0) return emb ~/ heads;
    return null;
  }

  /// Per-head value dimension, falling back to [headDimension].
  int? get valueDimension {
    final explicit = valueLength;
    if (explicit != null && explicit > 0) return explicit;
    return headDimension;
  }

  /// Whether the header looks like a GGUF the bundled runtime can read.
  ///
  /// The bundled llama.cpp build rejects GGUF v1 outright ("GGUFv1 is no
  /// longer supported"), so v1 is not treated as valid here either. Versions
  /// 2, 3 and 4 are accepted.
  bool get isGguf => magic == 'GGUF' && version >= 2 && version <= 4;

  /// Files below this size cannot hold a real model (GGUF header alone is
  /// larger than this for every useful model, and a 1-byte "GGUF" file is a
  /// common symptom of a truncated or redirected download).
  static const minimumBytes = 1024;

  static String typeName(int? fileType) => switch (fileType) {
    0 => 'F32',
    1 => 'F16',
    2 => 'Q4_0',
    3 => 'Q4_1',
    4 => 'Q5_0',
    5 => 'Q5_1',
    6 => 'Q8_0',
    7 => 'Q8_1',
    8 => 'Q2_K',
    9 => 'Q3_K',
    10 => 'Q4_K',
    11 => 'Q5_K',
    12 => 'Q6_K',
    13 => 'Q8_K',
    14 => 'IQ2_XXS',
    15 => 'IQ2_XS',
    16 => 'IQ3_XXS',
    17 => 'IQ1_S',
    18 => 'IQ4_NL',
    19 => 'IQ3_S',
    20 => 'IQ2_S',
    21 => 'IQ4_XS',
    22 => 'I8',
    23 => 'I16',
    24 => 'I32',
    25 => 'I64',
    26 => 'F64',
    27 => 'IQ1_M',
    28 => 'BF16',
    _ => 'unknown',
  };

  static String parametersName(int? blockCount, int? embeddingLength) {
    if (blockCount == null || embeddingLength == null) return '';
    final n = blockCount * embeddingLength * embeddingLength * 12 / 1e9;
    if (n <= 0) return '';
    if (n < 1) return '${(n * 1000).round()}M';
    return '${n.toStringAsFixed(n < 10 ? 1 : 0)}B';
  }

  /// Short human summary: `qwen2 · 0.5B · Q4_K · 32k ctx`.
  String get summary {
    final bits = <String>[
      if (architecture != null && architecture!.isNotEmpty) architecture!,
      if (parametersName(blockCount, embeddingLength).isNotEmpty)
        '${parametersName(blockCount, embeddingLength)} params',
      '${typeName(fileType)} quant',
      if (contextLength != null && contextLength! > 0)
        contextLength! >= 1024
            ? '${(contextLength! / 1024).round()}k ctx'
            : '$contextLength ctx',
    ];
    return bits.join(' · ');
  }

  @override
  String toString() => 'GGUF v$version · $summary';

  /// Read [path] up to [maxBytes] and parse the GGUF header. Returns `null`
  /// when the file is missing, too small, or not a GGUF file at all.
  static Future<GgufHeader?> read(String path, {int maxBytes = 1 << 20}) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final length = await file.length();
    if (length < 4) return null;
    final take = length < maxBytes ? length : maxBytes;
    final bytes = await file.openRead(0, take).fold<BytesBuilder>(
      BytesBuilder(copy: false),
      (b, chunk) => b..add(chunk),
    );
    return parse(bytes.takeBytes());
  }

  /// Parse GGUF metadata from the leading bytes of a file.
  static GgufHeader? parse(Uint8List bytes) {
    if (bytes.length < 16) return null;
    final data = ByteData.sublistView(bytes);
    final magic = String.fromCharCodes(bytes.sublist(0, 4));
    final version = data.getUint32(4, Endian.little);
    final tensorCount = data.getUint64(8, Endian.little);
    final metadataCount = data.getUint64(16, Endian.little);
    final header = GgufHeader(
      magic: magic,
      version: version,
      tensorCount: tensorCount,
      metadataCount: metadataCount,
    );
    if (magic != 'GGUF' || version < 1 || version > 4) return header;
    final reader = _Reader(bytes, 24);
    String? architecture, name;
    int? contextLength, blockCount, embeddingLength, fileType, alignment;
    int? attentionHeadCount, attentionHeadCountKv, keyLength, valueLength;
    try {
      for (var i = 0; i < metadataCount && i < 4096; i++) {
        final key = reader.string();
        final type = reader.uint32();
        String? stringValue;
        int? intValue;
        switch (type) {
          case 8: // STRING
            stringValue = reader.string();
          case 4: // UINT32
            intValue = reader.uint32();
          case 5: // INT32
            intValue = reader.int32();
          case 10: // UINT64
            intValue = reader.uint64();
          case 11: // INT64
            intValue = reader.int64();
          case 0: // UINT8
            intValue = reader.uint8();
          case 1: // INT8
            intValue = reader.int8();
          case 2: // UINT16
            intValue = reader.uint16();
          case 3: // INT16
            intValue = reader.int16();
          case 6: // FLOAT32
            reader.skip(4);
          case 7: // BOOL
            reader.skip(1);
          case 9: // ARRAY
            final element = reader.uint32();
            final count = reader.uint64();
            if (element == 8) {
              // Strings: skip each one (tokens etc. can be large).
              for (var j = 0; j < count; j++) {
                reader.string();
              }
            } else {
              final size = _arrayFixedSize(element);
              if (size == null) return header;
              reader.skip(size * count);
            }
          case 12: // FLOAT64
            reader.skip(8);
          default:
            return header;
        }
        if (key == 'general.architecture') architecture = stringValue;
        if (key == 'general.name') name = stringValue;
        if (key == 'general.file_type') fileType = intValue;
        if (key == 'general.alignment') alignment = intValue;
        if (architecture != null && key == '$architecture.context_length')
          contextLength = intValue;
        if (architecture != null && key == '$architecture.block_count')
          blockCount = intValue;
        if (architecture != null &&
            key == '$architecture.embedding_length')
          embeddingLength = intValue;
        if (architecture != null &&
            key == '$architecture.attention.head_count')
          attentionHeadCount = intValue;
        if (architecture != null &&
            key == '$architecture.attention.head_count_kv')
          attentionHeadCountKv = intValue;
        if (architecture != null && key == '$architecture.attention.key_length')
          keyLength = intValue;
        if (architecture != null &&
            key == '$architecture.attention.value_length')
          valueLength = intValue;
      }
    } on RangeError {
      // Header is longer than the sample; keep what was parsed so far.
    } on FormatException {
      // Corrupt metadata; keep what was parsed so far.
    }
    return GgufHeader(
      magic: header.magic,
      version: header.version,
      tensorCount: header.tensorCount,
      metadataCount: header.metadataCount,
      architecture: architecture,
      name: name,
      contextLength: contextLength,
      blockCount: blockCount,
      embeddingLength: embeddingLength,
      attentionHeadCount: attentionHeadCount,
      attentionHeadCountKv: attentionHeadCountKv,
      keyLength: keyLength,
      valueLength: valueLength,
      fileType: fileType,
      alignment: alignment,
    );
  }

  static int? _arrayFixedSize(int type) => switch (type) {
    0 || 1 || 7 => 1,
    2 || 3 => 2,
    4 || 5 || 6 => 4,
    10 || 11 || 12 => 8,
    _ => null,
  };
}

class _Reader {
  _Reader(this.bytes, this.offset);
  final Uint8List bytes;
  int offset;

  void _need(int n) {
    if (offset + n > bytes.length) {
      throw const FormatException('GGUF header truncated');
    }
  }

  void skip(int n) {
    _need(n);
    offset += n;
  }

  int uint8() {
    _need(1);
    return bytes[offset++];
  }

  int int8() {
    _need(1);
    final v = ByteData.sublistView(bytes, offset, offset + 1).getInt8(0);
    offset++;
    return v;
  }

  int uint16() {
    _need(2);
    final v = ByteData.sublistView(bytes, offset, offset + 2).getUint16(0, Endian.little);
    offset += 2;
    return v;
  }

  int int16() {
    _need(2);
    final v = ByteData.sublistView(bytes, offset, offset + 2).getInt16(0, Endian.little);
    offset += 2;
    return v;
  }

  int uint32() {
    _need(4);
    final v = ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);
    offset += 4;
    return v;
  }

  int int32() {
    _need(4);
    final v = ByteData.sublistView(bytes, offset, offset + 4).getInt32(0, Endian.little);
    offset += 4;
    return v;
  }

  int uint64() {
    _need(8);
    final v = ByteData.sublistView(bytes, offset, offset + 8).getUint64(0, Endian.little);
    offset += 8;
    return v;
  }

  int int64() {
    _need(8);
    final v = ByteData.sublistView(bytes, offset, offset + 8).getInt64(0, Endian.little);
    offset += 8;
    return v;
  }

  String string() {
    final length = uint64();
    if (length > bytes.length - offset) {
      throw const FormatException('GGUF string out of range');
    }
    final value = String.fromCharCodes(bytes.sublist(offset, offset + length));
    offset += length;
    return value;
  }
}

/// Matches the shard naming llama.cpp uses for split GGUFs:
/// `model-00001-of-00003.gguf`.
final _splitShard = RegExp(r'^(.*)-(\d{5})-of-(\d{5})\.gguf$', caseSensitive: false);

/// The path prefix llama.cpp expects for a split GGUF model.
///
/// llama.cpp loads a split model by passing the *prefix* (the file name with
/// the `-00001-of-00003` suffix removed); it then discovers the shards and
/// the index file itself. Passing a single shard directly fails with
/// "failed to open GGUF file".
///
/// Returns `null` when [path] is not a split shard.
String? splitGgufPrefix(String path) {
  final fileName = path.split(RegExp(r'[/\\]')).last;
  final m = _splitShard.firstMatch(fileName);
  if (m == null) return null;
  final dir = path.substring(0, path.length - fileName.length);
  return '$dir${m.group(1)}';
}

/// The shard index encoded in a split GGUF file name (`1` for `-00001-of-`).
int? splitGgufShardIndex(String path) {
  final fileName = path.split(RegExp(r'[/\\]')).last;
  final m = _splitShard.firstMatch(fileName);
  if (m == null) return null;
  return int.tryParse(m.group(2)!);
}

/// The total shard count encoded in a split GGUF file name.
int? splitGgufShardCount(String path) {
  final fileName = path.split(RegExp(r'[/\\]')).last;
  final m = _splitShard.firstMatch(fileName);
  if (m == null) return null;
  return int.tryParse(m.group(3)!);
}
