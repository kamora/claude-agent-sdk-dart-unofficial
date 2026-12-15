import 'dart:async';
import 'dart:convert';

import 'package:claude_agent_sdk_unofficial/claude_agent_sdk_unofficial.dart';
import 'package:test/test.dart';

/// A transport that plays the CLI's side from a script: [onWrite] sees each message this side writes, and answers
/// through [send].
class FakeTransport implements Transport {
  FakeTransport(this.onWrite);

  final void Function(FakeTransport t, Map<String, dynamic> m) onWrite;
  final written = <Map<String, dynamic>>[];
  final _in = StreamController<Map<String, dynamic>>();
  var ended = false;
  var closed = false;

  @override
  Future<void> connect() async {}

  @override
  Stream<Map<String, dynamic>> get messages {
    return _in.stream;
  }

  @override
  Future<void> write(String line) async {
    expect(line.endsWith('\n'), isTrue);
    final m = jsonDecode(line) as Map<String, dynamic>;
    written.add(m);
    onWrite(this, m);
  }

  /// Closed input ends the CLI, and so its output.
  @override
  Future<void> endInput() async {
    ended = true;
    await finish();
  }

  @override
  Future<void> close() async {
    closed = true;
    await finish();
  }

  void send(Map<String, dynamic> m) {
    if (!_in.isClosed) {
      _in.add(m);
    }
  }

  Future<void> finish() async {
    if (!_in.isClosed) {
      await _in.close();
    }
  }

  /// The answers this side wrote to the CLI's control requests, by request id.
  Map<String, Map<String, dynamic>> get replies {
    return {
      for (final m in written)
        if (m['type'] == 'control_response')
          '${(m['response'] as Map)['request_id']}': (m['response'] as Map).cast<String, dynamic>(),
    };
  }
}

/// Answers `initialize` like the CLI does.
bool answerInitialize(FakeTransport t, Map<String, dynamic> m) {
  if (m['type'] != 'control_request') {
    return false;
  }

  if ((m['request'] as Map)['subtype'] != 'initialize') {
    return false;
  }

  t.send({
    'type': 'control_response',
    'response': {
      'subtype': 'success',
      'request_id': m['request_id'],
      'response': {'commands': <Object>[]},
    },
  });
  return true;
}

Map<String, dynamic> assistant(String text) {
  return {
    'type': 'assistant',
    'session_id': 's1',
    'uuid': 'u-a',
    'message': {
      'id': 'msg_1',
      'model': 'claude-test',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  };
}

Map<String, dynamic> result({String text = 'done'}) {
  return {
    'type': 'result',
    'subtype': 'success',
    'duration_ms': 12,
    'duration_api_ms': 10,
    'is_error': false,
    'num_turns': 1,
    'session_id': 's1',
    'result': text,
    'total_cost_usd': 0.001,
  };
}
