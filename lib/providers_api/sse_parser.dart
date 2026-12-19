import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// 将 `dio` 的 `ResponseBody.stream` 按 Server-Sent Events (SSE) 解析为 JSON 事件流
Stream<Map<String, dynamic>> parseJsonSseStream(Stream<Uint8List> byteStream) async* {
  final lines = byteStream
      .cast<List<int>>()
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  final dataBuffer = StringBuffer();

  await for (final line in lines) {
    if (line.isEmpty) {
      if (dataBuffer.isNotEmpty) {
        final raw = dataBuffer.toString().trim();
        dataBuffer.clear();
        if (raw == '[DONE]') break;
        final parsed = _tryDecodeObject(raw);
        if (parsed != null) yield parsed;
      }
      continue;
    }

    if (line.startsWith(':')) continue;

    if (line.startsWith('data:')) {
      final chunk = line.substring(5).trimLeft();
      if (dataBuffer.isNotEmpty) dataBuffer.write('\n');
      dataBuffer.write(chunk);
    }
  }

  if (dataBuffer.isNotEmpty) {
    final raw = dataBuffer.toString().trim();
    if (raw != '[DONE]') {
      final parsed = _tryDecodeObject(raw);
      if (parsed != null) yield parsed;
    }
  }
}

Map<String, dynamic>? _tryDecodeObject(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return null;
}
