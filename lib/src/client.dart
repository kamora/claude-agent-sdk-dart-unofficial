import 'dart:async';
import 'dart:convert';

import 'errors.dart';
import 'messages.dart';
import 'protocol.dart';
import 'transport.dart';
import 'types.dart';

/// The line that sends [prompt] to the CLI as the user's message.
String userLine(String prompt, {String sessionId = ''}) {
  return '${jsonEncode({
    'type': 'user',
    'session_id': sessionId,
    'message': {'role': 'user', 'content': prompt},
    'parent_tool_use_id': null,
  })}\n';
}

Stream<Message> _parsed(Stream<Map<String, dynamic>> raw) async* {
  await for (final m in raw) {
    final message = parseMessage(m);
    if (message != null) {
      yield message;
    }
  }
}

/// Runs one prompt and streams the messages of its run, ending with a [ResultMessage]. For a conversation of several
/// turns, or to interrupt a run, use [ClaudeSdkClient].
Stream<Message> query(
  String prompt, {
  ClaudeAgentOptions options = const ClaudeAgentOptions(),
  Transport? transport,
}) async* {
  final t = transport ?? SubprocessTransport(options);
  await t.connect();
  final p = Protocol(t, options)..start();
  try {
    await p.initialize();
    await t.write(userLine(prompt));
    unawaited(_endInput(p, t));
    yield* _parsed(p.messages);
  } finally {
    await p.close();
  }
}

/// Closes the CLI's input once nothing more will be sent: at once, or, when the CLI may call back into this process,
/// after the first result.
///
/// A run whose background tasks go on past its first result can find its input closed; use [ClaudeSdkClient] for
/// such runs.
Future<void> _endInput(Protocol p, Transport t) async {
  if (p.bidirectional) {
    await p.firstResult;
  }

  await t.endInput().catchError((Object _) {});
}

/// A session with the CLI that stays open across turns: send a prompt with [query], read its answer with
/// [receiveResponse], and so on, until [disconnect].
///
/// Reading is sequential: one reader at a time.
class ClaudeSdkClient {
  ClaudeSdkClient({this.options = const ClaudeAgentOptions(), Transport? transport}) : _transport = transport;

  final ClaudeAgentOptions options;
  final Transport? _transport;
  Protocol? _protocol;
  StreamIterator<Message>? _reader;

  /// The CLI's answer to `initialize`: its commands, models, account and so on.
  Map<String, dynamic>? serverInfo;

  Protocol get _p {
    final p = _protocol;
    if (p == null) {
      throw CliConnectionError('Not connected; call connect() first');
    }

    return p;
  }

  /// Starts the CLI and registers hooks and subagents; when [prompt] is given, sends it as the first turn.
  Future<void> connect([String? prompt]) async {
    final t = _transport ?? SubprocessTransport(options);
    await t.connect();
    final p = Protocol(t, options)..start();
    _protocol = p;
    _reader = StreamIterator(_parsed(p.messages));
    serverInfo = await p.initialize();
    if (prompt != null) {
      await query(prompt);
    }
  }

  /// Sends one user turn.
  Future<void> query(String prompt, {String sessionId = 'default'}) async {
    await _p.transport.write(userLine(prompt, sessionId: sessionId));
  }

  /// Every message, until the session ends.
  Stream<Message> receiveMessages() async* {
    final r = _reader;
    if (r == null) {
      throw CliConnectionError('Not connected; call connect() first');
    }

    while (await r.moveNext()) {
      yield r.current;
    }
  }

  /// The messages of one turn, up to and including its [ResultMessage].
  Stream<Message> receiveResponse() async* {
    final r = _reader;
    if (r == null) {
      throw CliConnectionError('Not connected; call connect() first');
    }

    while (await r.moveNext()) {
      yield r.current;
      if (r.current is ResultMessage) {
        return;
      }
    }
  }

  /// Stops the turn that is running.
  Future<void> interrupt() async {
    await _p.request({'subtype': 'interrupt'});
  }

  Future<void> setPermissionMode(PermissionMode mode) async {
    await _p.request({'subtype': 'set_permission_mode', 'mode': mode.wire});
  }

  /// Switches the model; null goes back to the default.
  Future<void> setModel(String? model) async {
    await _p.request({'subtype': 'set_model', 'model': model});
  }

  /// The connection state of each MCP server.
  Future<Map<String, dynamic>> mcpStatus() {
    return _p.request({'subtype': 'mcp_status'});
  }

  /// How the context window is used, by category.
  Future<Map<String, dynamic>> contextUsage() {
    return _p.request({'subtype': 'get_context_usage'});
  }

  /// Sends any control request the CLI knows and this client does not wrap yet.
  Future<Map<String, dynamic>> control(Map<String, dynamic> body) {
    return _p.request(body);
  }

  /// Ends the session and its CLI process.
  Future<void> disconnect() async {
    await _reader?.cancel();
    await _protocol?.close();
    _protocol = null;
    _reader = null;
  }
}
