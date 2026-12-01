import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Gateway documents cap wire frames at 1024 bytes. This reader additionally
/// caps expanded ANNOUNCE/health payloads at 16 KiB before native inflation.
/// Validates RFC1951 completion/consumption: Dart's native decoder alone accepts
/// truncated streams and trailing bytes, unlike the peer's Inflater contract.
const meshMaxExpandedBytes = 16384;

List<int>? inflateMeshPayload(List<int> input, int declared) {
  if (input.isEmpty ||
      input.length > 1024 ||
      declared < 1 ||
      declared > meshMaxExpandedBytes ||
      declared / input.length > 50000) {
    return null;
  }
  final header =
      input.length >= 2 &&
      input[0] & 15 == 8 &&
      input[0] >> 4 <= 7 &&
      ((input[0] << 8) + input[1]) % 31 == 0;
  for (final wrapped in header ? [true, false] : [false]) {
    try {
      if (wrapped && (input.length < 6 || input[1] & 32 != 0)) continue;
      final deflate = wrapped ? input.sublist(2, input.length - 4) : input;
      _DeflateBoundary(deflate, declared).validate();
      final output = _BoundedBytes(declared);
      final sink = ZLibDecoder(raw: !wrapped).startChunkedConversion(output);
      sink.add(input);
      sink.close();
      if (output.length == declared) return output.bytes.takeBytes();
    } on Object {
      // A raw stream may coincidentally have a valid-looking zlib header.
      // Both attempts retain the same exact-size and completion limits.
    }
  }
  return null;
}

class _BoundedBytes extends ByteConversionSinkBase {
  final int limit;
  final bytes = BytesBuilder(copy: false);
  int length = 0;
  _BoundedBytes(this.limit);
  @override
  void add(List<int> chunk) {
    if (chunk.length > limit - length)
      throw const FormatException('mesh expansion exceeds declaration');
    length += chunk.length;
    bytes.add(chunk);
  }

  @override
  void close() {}
}

class _Bits {
  final List<int> bytes;
  int position = 0;
  _Bits(this.bytes);
  int read(int count) {
    if (position + count > bytes.length * 8)
      throw const FormatException('truncated deflate');
    var value = 0;
    for (var i = 0; i < count; i++, position++) {
      value |= ((bytes[position >> 3] >> (position & 7)) & 1) << i;
    }
    return value;
  }

  void align() => position = (position + 7) & ~7;
}

class _Codes {
  final Map<int, int> table = {};
  _Codes(List<int> lengths) {
    final counts = List.filled(16, 0), next = List.filled(16, 0);
    for (final length in lengths) {
      if (length < 0 || length > 15)
        throw const FormatException('invalid Huffman length');
      if (length != 0) counts[length]++;
    }
    var code = 0, left = 1;
    for (var bits = 1; bits <= 15; bits++) {
      left = (left << 1) - counts[bits];
      if (left < 0) throw const FormatException('oversubscribed Huffman tree');
      code = (code + counts[bits - 1]) << 1;
      next[bits] = code;
    }
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      final size = lengths[symbol];
      if (size == 0) continue;
      var raw = next[size]++, reversed = 0;
      for (var n = 0; n < size; n++, raw >>= 1)
        reversed = (reversed << 1) | (raw & 1);
      table[(1 << size) | reversed] = symbol;
    }
  }
  int decode(_Bits bits) {
    var code = 0;
    for (var size = 1; size <= 15; size++) {
      code |= bits.read(1) << (size - 1);
      final symbol = table[(1 << size) | code];
      if (symbol != null) return symbol;
    }
    throw const FormatException('invalid Huffman code');
  }
}

/// Structural validation only; native zlib performs actual byte reconstruction
/// and wrapped Adler32 verification. Never re-encodes signed wire bytes.
class _DeflateBoundary {
  final _Bits bits;
  final int expected;
  int produced = 0;
  _DeflateBoundary(List<int> input, this.expected) : bits = _Bits(input);
  void grow(int n) {
    if (n > expected - produced)
      throw const FormatException('over-declared output');
    produced += n;
  }

  static const lengths = [
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    13,
    15,
    17,
    19,
    23,
    27,
    31,
    35,
    43,
    51,
    59,
    67,
    83,
    99,
    115,
    131,
    163,
    195,
    227,
    258,
  ];
  static const extras = [
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    1,
    1,
    1,
    1,
    2,
    2,
    2,
    2,
    3,
    3,
    3,
    3,
    4,
    4,
    4,
    4,
    5,
    5,
    5,
    5,
    0,
  ];
  static const distances = [
    1,
    2,
    3,
    4,
    5,
    7,
    9,
    13,
    17,
    25,
    33,
    49,
    65,
    97,
    129,
    193,
    257,
    385,
    513,
    769,
    1025,
    1537,
    2049,
    3073,
    4097,
    6145,
    8193,
    12289,
    16385,
    24577,
  ];
  static const distanceExtras = [
    0,
    0,
    0,
    0,
    1,
    1,
    2,
    2,
    3,
    3,
    4,
    4,
    5,
    5,
    6,
    6,
    7,
    7,
    8,
    8,
    9,
    9,
    10,
    10,
    11,
    11,
    12,
    12,
    13,
    13,
  ];
  void validate() {
    var last = false;
    while (!last) {
      last = bits.read(1) == 1;
      final type = bits.read(2);
      if (type == 0) {
        bits.align();
        final size = bits.read(16), inverse = bits.read(16);
        if (size ^ inverse != 65535)
          throw const FormatException('invalid stored block');
        grow(size);
        for (var i = 0; i < size; i++) bits.read(8);
        continue;
      }
      if (type == 3) throw const FormatException('reserved block');
      late _Codes literals, distance;
      if (type == 1) {
        literals = _Codes(
          List.generate(
            288,
            (i) => i < 144
                ? 8
                : i < 256
                ? 9
                : i < 280
                ? 7
                : 8,
          ),
        );
        distance = _Codes(List.filled(32, 5));
      } else {
        final nl = bits.read(5) + 257,
            nd = bits.read(5) + 1,
            nc = bits.read(4) + 4;
        if (nl > 286) throw const FormatException('reserved literal codes');
        // RFC1951 order includes all 19 symbols.
        const codeOrder = [
          16,
          17,
          18,
          0,
          8,
          7,
          9,
          6,
          10,
          5,
          11,
          4,
          12,
          3,
          13,
          2,
          14,
          1,
          15,
        ];
        final codeLengths = List.filled(19, 0);
        for (var i = 0; i < nc; i++) codeLengths[codeOrder[i]] = bits.read(3);
        final decoder = _Codes(codeLengths), values = <int>[];
        while (values.length < nl + nd) {
          final c = decoder.decode(bits);
          if (c <= 15) {
            values.add(c);
            continue;
          }
          if (c == 16 && values.isEmpty)
            throw const FormatException('repeat without predecessor');
          final count = c == 16
              ? bits.read(2) + 3
              : c == 17
              ? bits.read(3) + 3
              : bits.read(7) + 11;
          if (count > nl + nd - values.length)
            throw const FormatException('Huffman repeat overflow');
          values.addAll(List.filled(count, c == 16 ? values.last : 0));
        }
        if (values[256] == 0)
          throw const FormatException('missing end-of-block');
        literals = _Codes(values.sublist(0, nl));
        distance = _Codes(values.sublist(nl));
      }
      while (true) {
        final symbol = literals.decode(bits);
        if (symbol < 256) {
          grow(1);
          continue;
        }
        if (symbol == 256) break;
        if (symbol > 285) throw const FormatException('reserved length');
        final n = symbol - 257, size = lengths[n] + bits.read(extras[n]);
        final d = distance.decode(bits);
        if (d > 29) throw const FormatException('reserved distance');
        final back = distances[d] + bits.read(distanceExtras[d]);
        if (back > produced)
          throw const FormatException('invalid back-reference');
        grow(size);
      }
    }
    if (produced != expected || (bits.position + 7) ~/ 8 != bits.bytes.length)
      throw const FormatException('incomplete or trailing deflate');
  }
}
