/// Puts pictures into an animated file, browsers can only create still ones.
library;

import 'dart:convert';
import 'dart:typed_data';

class CensorFrame {
  const CensorFrame(this.bytes, this.milliseconds);

  /// WebP or PNG, all frames have the same size and format.
  final Uint8List bytes;
  final int milliseconds;
}

abstract final class CensorAnimation {
  static bool _hasText(Uint8List bytes, int offset, String text) {
    if (offset + text.length > bytes.length) return false;
    for (int i = 0; i < text.length; i++) {
      if (bytes[offset + i] != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  static bool isWebp(Uint8List bytes) => _hasText(bytes, 0, 'RIFF') && _hasText(bytes, 8, 'WEBP');
  static bool isPng(Uint8List bytes) => _hasText(bytes, 1, 'PNG');
  static bool isGif(Uint8List bytes) => _hasText(bytes, 0, 'GIF8');

  /// Whether a file could have several pictures.
  static bool isAnimated(Uint8List bytes) {
    if (isGif(bytes)) return true;
    if (isWebp(bytes)) return _hasText(bytes, 12, 'VP8X') && bytes.length > 20 && bytes[20] & 0x02 != 0;
    if (isPng(bytes)) {
      final data = ByteData.sublistView(bytes);
      for (int at = 8; at + 8 <= bytes.length; at += 12 + data.getUint32(at)) {
        if (_hasText(bytes, at + 4, 'acTL')) return true;
        if (_hasText(bytes, at + 4, 'IDAT')) return false;
      }
    }
    // AVIF
    return _hasText(bytes, 4, 'ftypavis');
  }

  static Uint8List create(List<CensorFrame> frames, int width, int height) =>
      isWebp(frames.first.bytes) ? _webp(frames, width, height) : _png(frames, width, height);

  static void _uint24(BytesBuilder out, int value) => out
    ..addByte(value & 0xFF)
    ..addByte(value >> 8 & 0xFF)
    ..addByte(value >> 16 & 0xFF);

  static Uint8List _uint32(int value, [Endian endian = Endian.big]) =>
      (ByteData(4)..setUint32(0, value, endian)).buffer.asUint8List();

  // https://developers.google.com/speed/webp/docs/riff_container
  static Uint8List _webp(List<CensorFrame> frames, int width, int height) {
    bool hasAlpha = false;
    final body = BytesBuilder(copy: false);
    void chunk(BytesBuilder out, String name, Uint8List data) {
      out
        ..add(ascii.encode(name))
        ..add(_uint32(data.length, Endian.little))
        ..add(data);
      if (data.length.isOdd) out.addByte(0);
    }

    final pictures = <Uint8List>[];
    for (final frame in frames) {
      final data = ByteData.sublistView(frame.bytes);
      final out = BytesBuilder(copy: false);
      _uint24(out, 0);
      _uint24(out, 0);
      _uint24(out, width - 1);
      _uint24(out, height - 1);
      _uint24(out, frame.milliseconds);
      // Replaces the previous picture instead of being drawn over it
      out.addByte(0x02);
      for (int at = 12; at + 8 <= frame.bytes.length;) {
        final name = ascii.decode(frame.bytes.sublist(at, at + 4), allowInvalid: true);
        final length = data.getUint32(at + 4, Endian.little);
        if (const ['ALPH', 'VP8 ', 'VP8L'].contains(name)) {
          hasAlpha |= name != 'VP8 ';
          chunk(out, name, Uint8List.sublistView(frame.bytes, at + 8, at + 8 + length));
        }
        at += 8 + length + (length & 1);
      }
      pictures.add(out.takeBytes());
    }

    final header = BytesBuilder(copy: false)
      ..addByte(hasAlpha ? 0x12 : 0x02)
      ..add(Uint8List(3));
    _uint24(header, width - 1);
    _uint24(header, height - 1);
    body.add(ascii.encode('WEBP'));
    chunk(body, 'VP8X', header.takeBytes());
    // Background color and repeated forever
    chunk(body, 'ANIM', Uint8List(6));
    for (final picture in pictures) {
      chunk(body, 'ANMF', picture);
    }
    final content = body.takeBytes();
    return (BytesBuilder(copy: false)
          ..add(ascii.encode('RIFF'))
          ..add(_uint32(content.length, Endian.little))
          ..add(content))
        .takeBytes();
  }

  static final Uint32List _crcTable = () {
    final table = Uint32List(256);
    for (int i = 0; i < 256; i++) {
      int value = i;
      for (int j = 0; j < 8; j++) {
        value = value & 1 == 1 ? 0xEDB88320 ^ (value >>> 1) : value >>> 1;
      }
      table[i] = value;
    }
    return table;
  }();

  // https://www.w3.org/TR/png-3/#apng-frame-based-animation
  static Uint8List _png(List<CensorFrame> frames, int width, int height) {
    final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(frames.first.bytes, 0, 8));
    void chunk(String name, List<Uint8List> parts) {
      int length = 0, crc = 0xFFFFFFFF;
      final head = ascii.encode(name);
      for (final part in [head, ...parts]) {
        length += part.length;
        for (final byte in part) {
          crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
        }
      }
      out.add(_uint32(length - 4));
      out.add(head);
      parts.forEach(out.add);
      out.add(_uint32((crc ^ 0xFFFFFFFF) & 0xFFFFFFFF));
    }

    int sequence = 0;
    for (final (index, frame) in frames.indexed) {
      final data = ByteData.sublistView(frame.bytes);
      bool hasControl = false;
      for (int at = 8; at + 12 <= frame.bytes.length;) {
        final length = data.getUint32(at);
        final name = ascii.decode(frame.bytes.sublist(at + 4, at + 8), allowInvalid: true);
        final content = Uint8List.sublistView(frame.bytes, at + 8, at + 8 + length);
        at += 12 + length;
        if (name == 'IDAT') {
          if (!hasControl) {
            hasControl = true;
            chunk('fcTL', [
              _uint32(sequence++),
              _uint32(width),
              _uint32(height),
              Uint8List(8),
              (ByteData(6)
                    ..setUint16(0, frame.milliseconds.clamp(0, 65535))
                    ..setUint16(2, 1000)
                    ..setUint8(4, 1))
                  .buffer
                  .asUint8List(),
            ]);
          }
          if (index == 0) {
            chunk('IDAT', [content]);
          } else {
            chunk('fdAT', [_uint32(sequence++), content]);
          }
        } else if (index == 0 && name != 'IEND') {
          chunk(name, [content]);
          if (name == 'IHDR') chunk('acTL', [_uint32(frames.length), _uint32(0)]);
        }
      }
    }
    chunk('IEND', const []);
    return out.takeBytes();
  }
}
