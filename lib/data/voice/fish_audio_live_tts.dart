import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'msgpack_codec.dart';

final class FishAudioVoiceRequest {
  const FishAudioVoiceRequest({
    required this.apiKey,
    required this.model,
    required this.packFilePath,
    this.voiceDirection = '',
    this.pronunciations = const {},
  });

  final String apiKey;
  final String model;
  final String packFilePath;
  final String voiceDirection;
  final Map<String, String> pronunciations;
}

abstract interface class FishAudioLiveSession {
  Stream<Uint8List> get pcmStream;

  void addText(String delta);

  Future<void> finishText();

  Future<void> cancel();
}

final class FishAudioLiveTts {
  FishAudioLiveTts({this.httpClient});

  static const _maximumCachedPacks = 4;
  static final Map<String, Uint8List> _packCache = <String, Uint8List>{};

  final http.Client? httpClient;

  Future<FishAudioLiveSession> startSession(
    FishAudioVoiceRequest request,
  ) async {
    final packBytes = await _readPack(request.packFilePath);
    final session = _FishAudioLiveSession(
      request: request,
      packBytes: packBytes,
      httpClient: httpClient,
    );
    await session.connect();
    return session;
  }

  Stream<Uint8List> synthesizeText(
    String text,
    FishAudioVoiceRequest request,
  ) async* {
    final session = await startSession(request);
    session.addText(text);
    await session.finishText();
    yield* session.pcmStream;
  }

  static Future<Uint8List> _readPack(String path) async {
    final cached = _packCache.remove(path);
    if (cached != null) {
      _packCache[path] = cached;
      return cached;
    }

    final bytes = await File(path).readAsBytes();
    _packCache[path] = bytes;
    while (_packCache.length > _maximumCachedPacks) {
      _packCache.remove(_packCache.keys.first);
    }
    return bytes;
  }
}

final class _FishAudioLiveSession implements FishAudioLiveSession {
  _FishAudioLiveSession({
    required this.request,
    required this.packBytes,
    required http.Client? httpClient,
  }) : _providedHttpClient = httpClient,
       _controller = StreamController<Uint8List>();

  static const _codec = MsgpackCodec();
  static final RegExp _sentenceBoundary = RegExp(r'[。！？\.\!\?\n]');
  static const Map<String, String> _builtinPronunciations = <String, String>{
    '先生': 'せんせい',
  };

  final FishAudioVoiceRequest request;
  final Uint8List packBytes;
  final http.Client? _providedHttpClient;
  final StreamController<Uint8List> _controller;
  final StringBuffer _pending = StringBuffer();
  final StringBuffer _allText = StringBuffer();

  WebSocket? _socket;
  StreamSubscription<Object?>? _socketSubscription;
  http.Client? _activeHttpClient;
  bool _usingHttpFallback = false;
  bool _hasAudio = false;
  bool _finishedText = false;
  bool _cancelled = false;
  bool _closed = false;
  Future<void>? _fallbackFuture;

  @override
  Stream<Uint8List> get pcmStream => _controller.stream;

  Future<void> connect() async {
    try {
      final headers = <String, dynamic>{
        'Authorization': 'Bearer ${request.apiKey}',
        if (request.model.isNotEmpty) 'model': request.model,
      };
      final socket = await WebSocket.connect(
        'wss://api.fish.audio/v1/tts/live',
        headers: headers,
      );
      if (_cancelled) {
        await socket.close(WebSocketStatus.normalClosure);
        return;
      }
      _socket = socket;
      _socketSubscription = socket.listen(
        _handleSocketFrame,
        onError: _handleSocketError,
        onDone: _handleSocketDone,
        cancelOnError: false,
      );
      socket.add(
        _codec.encode({
          'event': 'start',
          'request': _requestBody(''),
        }),
      );
    } on Object {
      await _switchToHttpFallback();
    }
  }

  Map<String, Object?> _requestBody(String text) => {
    'text': text,
    'format': 'pcm',
    'sample_rate': 24000,
    'chunk_length': 200,
    'latency': 'balanced',
    'normalize': true,
    'references': RawMsgpackBytes(packBytes),
  };

  @override
  void addText(String delta) {
    if (_cancelled || _finishedText || delta.isEmpty) return;
    _allText.write(delta);
    _pending.write(delta);
    if (!_usingHttpFallback) {
      final buffered = _pending.toString();
      if (buffered.length >= 6 && _sentenceBoundary.hasMatch(buffered)) {
        _flushPendingToSocket();
      }
    }
  }

  String _applyPronunciations(String text) {
    final merged = <String, String>{
      ..._builtinPronunciations,
      ...request.pronunciations,
    };
    if (merged.isEmpty) return text;
    final keys = merged.keys
        .where((key) => key.isNotEmpty)
        .toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    if (keys.isEmpty) return text;
    final pattern = RegExp(keys.map(RegExp.escape).join('|'));
    return text.replaceAllMapped(
      pattern,
      (match) => merged[match.group(0)]!,
    );
  }

  void _flushPendingToSocket() {
    final socket = _socket;
    if (socket == null || _usingHttpFallback || _pending.isEmpty) return;
    final text = _applyPronunciations(_pending.toString());
    _pending.clear();
    try {
      socket.add(_codec.encode({'event': 'text', 'text': text}));
      socket.add(_codec.encode({'event': 'flush'}));
    } on Object catch (error, stackTrace) {
      _handleSocketError(error, stackTrace);
    }
  }

  @override
  Future<void> finishText() async {
    if (_cancelled || _finishedText) return;
    _finishedText = true;
    if (_usingHttpFallback) {
      await _startHttpFallback();
      return;
    }

    _flushPendingToSocket();
    try {
      _socket?.add(_codec.encode({'event': 'stop'}));
    } on Object catch (error, stackTrace) {
      _handleSocketError(error, stackTrace);
      await _fallbackFuture;
    }
  }

  void _handleSocketFrame(Object? frame) {
    if (_cancelled || frame is! List<int>) return;
    try {
      final decoded = _codec.decode(
        frame is Uint8List ? frame : Uint8List.fromList(frame),
      );
      if (decoded is! Map) return;
      if (decoded['event'] == 'audio' && decoded['audio'] is Uint8List) {
        _hasAudio = true;
        _controller.add(decoded['audio']! as Uint8List);
      } else if (decoded['event'] == 'finish') {
        _closeOutput();
      }
    } on Object catch (error, stackTrace) {
      _fail(error, stackTrace);
    }
  }

  void _handleSocketError(Object error, [StackTrace? stackTrace]) {
    if (_cancelled) return;
    if (!_hasAudio) {
      unawaited(_switchToHttpFallback());
    } else {
      _fail(error, stackTrace ?? StackTrace.current);
    }
  }

  void _handleSocketDone() {
    if (_cancelled || _closed) return;
    if (!_hasAudio) {
      unawaited(_switchToHttpFallback());
    } else {
      _closeOutput();
    }
  }

  Future<void> _switchToHttpFallback() async {
    if (_cancelled || _usingHttpFallback) return;
    _usingHttpFallback = true;
    final socket = _socket;
    _socket = null;
    await _socketSubscription?.cancel();
    _socketSubscription = null;
    await socket?.close(WebSocketStatus.goingAway);
    if (_finishedText) await _startHttpFallback();
  }

  Future<void> _startHttpFallback() {
    return _fallbackFuture ??= _streamHttp();
  }

  Future<void> _streamHttp() async {
    if (_cancelled) return;
    final client = _providedHttpClient ?? http.Client();
    _activeHttpClient = client;
    try {
      final httpRequest = http.Request(
        'POST',
        Uri.parse('https://api.fish.audio/v1/tts'),
      )
        ..headers.addAll({
          'Authorization': 'Bearer ${request.apiKey}',
          if (request.model.isNotEmpty) 'model': request.model,
          'Content-Type': 'application/msgpack',
        })
        ..bodyBytes = _codec.encode(_requestBody(_allText.toString()));
      final response = await client.send(httpRequest);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString();
        throw HttpException(
          'Fish Audio TTS failed (${response.statusCode}): $body',
          uri: httpRequest.url,
        );
      }
      await for (final chunk in response.stream) {
        if (_cancelled) break;
        if (chunk.isNotEmpty) {
          _hasAudio = true;
          _controller.add(Uint8List.fromList(chunk));
        }
      }
      if (!_cancelled) await _closeOutput();
    } on Object catch (error, stackTrace) {
      if (!_cancelled) _fail(error, stackTrace);
    } finally {
      if (_providedHttpClient == null) client.close();
      if (identical(_activeHttpClient, client)) _activeHttpClient = null;
    }
  }

  void _fail(Object error, StackTrace stackTrace) {
    if (_cancelled || _closed) return;
    _closed = true;
    _controller.addError(error, stackTrace);
    unawaited(_controller.close());
  }

  Future<void> _closeOutput() async {
    if (_closed) return;
    _closed = true;
    await _controller.close();
  }

  @override
  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    final socket = _socket;
    _socket = null;
    await _socketSubscription?.cancel();
    _socketSubscription = null;
    _activeHttpClient?.close();
    _activeHttpClient = null;
    await socket?.close(WebSocketStatus.goingAway);
    await _closeOutput();
  }
}
