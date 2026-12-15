import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'errors.dart';
import 'mcp.dart';
import 'transport.dart';
import 'types.dart';

/// The control protocol over one [Transport]: it answers the CLI's requests (permissions, hooks, tools of this
/// process), sends this side's requests, and passes every other message on.
class Protocol {
  Protocol(this.transport, this.options)
    : _servers = {
        for (final e in options.mcpServers.entries)
          if (e.value case SdkServer(:final server)) e.key: server,
      };

  final Transport transport;
  final ClaudeAgentOptions options;
  final Map<String, SdkMcpServer> _servers;
  final _hooks = <String, HookCallback>{};
  final _pending = <String, Completer<Map<String, dynamic>>>{};

  /// Requests of the CLI it has since cancelled; they get no answer.
  final _cancelled = <String>{};
  final _out = StreamController<Map<String, dynamic>>();
  final _result = Completer<void>();
  final _id = Random.secure();
  StreamSubscription<Map<String, dynamic>>? _sub;
  var _count = 0;

  /// Messages other than control traffic, as the CLI sent them.
  Stream<Map<String, dynamic>> get messages {
    return _out.stream;
  }

  /// Completes at the first result message, or when the CLI's output ends.
  Future<void> get firstResult {
    return _result.future;
  }

  /// Whether the CLI may call back into this process during a run, which needs its input open until the run ends.
  bool get bidirectional {
    if (options.canUseTool != null) {
      return true;
    }

    if (options.hooks.isNotEmpty) {
      return true;
    }

    return _servers.isNotEmpty;
  }

  void start() {
    _sub = transport.messages.listen(_route, onError: _out.addError, onDone: _done);
  }

  void _done() {
    for (final c in _pending.values) {
      c.completeError(ControlError('Claude Code ended before it answered'));
    }

    _pending.clear();
    if (!_result.isCompleted) {
      _result.complete();
    }

    _out.close();
  }

  void _route(Map<String, dynamic> m) {
    switch (m['type']) {
      case 'control_response':
        final r = (m['response'] as Map<String, dynamic>?) ?? const {};
        final c = _pending.remove(r['request_id']);
        if (c == null) {
          return;
        }

        if (r['subtype'] == 'error') {
          c.completeError(ControlError('${r['error'] ?? 'Unknown error'}'));
        } else {
          c.complete((r['response'] as Map<String, dynamic>?) ?? {});
        }
      case 'control_request':
        unawaited(_answer(m));
      case 'control_cancel_request':
        _cancelled.add('${m['request_id']}');
      default:
        if (m['type'] == 'result') {
          if (!_result.isCompleted) {
            _result.complete();
          }
        }

        _out.add(m);
    }
  }

  /// Registers the hooks and subagents with the CLI. Must be the first request of a session.
  Future<Map<String, dynamic>> initialize() async {
    final hooks = <String, List<Map<String, dynamic>>>{};
    for (final e in options.hooks.entries) {
      hooks[e.key] = [
        for (final m in e.value)
          {
            'matcher': m.matcher,
            'hookCallbackIds': [for (final h in m.hooks) _register(h)],
            if (m.timeout != null) 'timeout': m.timeout,
          },
      ];
    }

    return request({
      'subtype': 'initialize',
      'hooks': hooks.isEmpty ? null : hooks,
      if (options.agents.isNotEmpty) 'agents': {for (final e in options.agents.entries) e.key: e.value.toJson()},
    }, timeout: options.initializeTimeout);
  }

  String _register(HookCallback h) {
    final id = 'hook_${_hooks.length}';
    _hooks[id] = h;
    return id;
  }

  /// Sends a control request and waits for its answer.
  Future<Map<String, dynamic>> request(
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final id = 'req_${++_count}_${_id.nextInt(1 << 32).toRadixString(16)}';
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    await transport.write('${jsonEncode({'type': 'control_request', 'request_id': id, 'request': body})}\n');
    try {
      return await c.future.timeout(timeout);
    } on TimeoutException {
      _pending.remove(id);
      throw ControlError('Control request timed out: ${body['subtype']}');
    }
  }

  Future<void> _answer(Map<String, dynamic> m) async {
    final id = '${m['request_id']}';
    Map<String, dynamic> reply;
    try {
      reply = {
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': await _handle((m['request'] as Map<String, dynamic>?) ?? const {}),
        },
      };
    } catch (e) {
      reply = {
        'type': 'control_response',
        'response': {'subtype': 'error', 'request_id': id, 'error': '$e'},
      };
    }

    if (_cancelled.remove(id)) {
      return;
    }

    await transport.write('${jsonEncode(reply)}\n').catchError((Object _) {});
  }

  Future<Map<String, dynamic>> _handle(Map<String, dynamic> body) async {
    switch (body['subtype']) {
      case 'can_use_tool':
        return _permission(body);
      case 'hook_callback':
        final hook = _hooks[body['callback_id']];
        if (hook == null) {
          throw ControlError('No hook callback for id ${body['callback_id']}');
        }

        return hook((body['input'] as Map<String, dynamic>?) ?? {}, body['tool_use_id'] as String?);
      case 'mcp_message':
        final server = _servers[body['server_name']];
        if (server == null) {
          throw ControlError('No SDK MCP server named ${body['server_name']}');
        }

        // A notification gets no JSON-RPC reply, but the control request that carried it still needs an answer.
        return {
          'mcp_response':
              await server.handle(body['message'] as Map<String, dynamic>) ?? {'jsonrpc': '2.0', 'result': {}},
        };
      default:
        throw ControlError('Unsupported control request: ${body['subtype']}');
    }
  }

  Future<Map<String, dynamic>> _permission(Map<String, dynamic> body) async {
    final decide = options.canUseTool;
    if (decide == null) {
      throw ControlError('canUseTool callback is not provided');
    }

    final tool = '${body['tool_name']}';
    final input = (body['input'] as Map<String, dynamic>?) ?? {};
    switch (await decide(tool, input, ToolPermissionContext(body))) {
      case PermissionAllow(:final updatedInput, :final updatedPermissions):
        return {'behavior': 'allow', 'updatedInput': updatedInput ?? input, 'updatedPermissions': ?updatedPermissions};
      case PermissionDeny(:final message, :final interrupt):
        // The CLI may put this message in an error tool result, which the API refuses when it is empty.
        return {
          'behavior': 'deny',
          'message': message.trim().isEmpty ? 'Permission to use $tool has been denied.' : message,
          if (interrupt) 'interrupt': true,
        };
    }
  }

  Future<void> close() async {
    await _sub?.cancel();
    await transport.close();

    // Not awaited: closing waits for a listener to take the done event, and a session nobody read has none.
    if (!_out.isClosed) {
      unawaited(_out.close());
    }
  }
}
