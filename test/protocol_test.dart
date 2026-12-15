import 'dart:async';

import 'package:claude_agent_sdk_unofficial/claude_agent_sdk_unofficial.dart';
import 'package:test/test.dart';

import 'fake.dart';

void main() {
  test('query sends initialize, then the prompt, and streams the run', () async {
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      if (m['type'] == 'user') {
        t.send(assistant('Hi'));
        t.send({'type': 'some_future_type'});
        t.send(result());
      }
    });
    final got = await query('Hello', transport: t).toList();

    expect(got, hasLength(2));
    expect((got[0] as AssistantMessage).text, 'Hi');
    expect((got[1] as ResultMessage).result, 'done');
    expect(t.written[0]['type'], 'control_request');
    expect((t.written[0]['request'] as Map)['subtype'], 'initialize');
    expect(t.written[1]['message'], {'role': 'user', 'content': 'Hello'});
    expect(t.ended, isTrue);
    expect(t.closed, isTrue);
  });

  test('initialize registers hooks by callback id, and a hook callback runs the hook', () async {
    final seen = <String?>[];
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      if (m['type'] == 'user') {
        t.send({
          'type': 'control_request',
          'request_id': 'cli_1',
          'request': {
            'subtype': 'hook_callback',
            'callback_id': 'hook_0',
            'input': {'tool_name': 'Bash'},
            'tool_use_id': 'tu_1',
          },
        });
      }

      if (m['type'] == 'control_response') {
        t.send(result());
      }
    });
    await query(
      'Run ls',
      options: ClaudeAgentOptions(
        hooks: {
          'PreToolUse': [
            HookMatcher(
              matcher: 'Bash',
              hooks: [
                (input, id) async {
                  seen.add('${input['tool_name']} $id');
                  return {'continue': true};
                },
              ],
            ),
          ],
        },
      ),
      transport: t,
    ).toList();

    expect((t.written[0]['request'] as Map)['hooks'], {
      'PreToolUse': [
        {
          'matcher': 'Bash',
          'hookCallbackIds': ['hook_0'],
        },
      ],
    });
    expect(seen, ['Bash tu_1']);
    expect(t.replies['cli_1'], {
      'subtype': 'success',
      'request_id': 'cli_1',
      'response': {'continue': true},
    });
  });

  test('can_use_tool answers allow with the input, and deny with a message that is never empty', () async {
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      if (m['type'] == 'user') {
        for (final (id, tool) in [('p1', 'Read'), ('p2', 'Bash')]) {
          t.send({
            'type': 'control_request',
            'request_id': id,
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': tool,
              'input': {'x': 1},
            },
          });
        }
      }

      if (t.replies.length == 2) {
        t.send(result());
      }
    });
    await query(
      'Go',
      options: ClaudeAgentOptions(
        canUseTool: (tool, input, context) async {
          if (tool == 'Bash') {
            return const PermissionDeny();
          }

          return const PermissionAllow();
        },
      ),
      transport: t,
    ).toList();

    expect(t.replies['p1']!['response'], {
      'behavior': 'allow',
      'updatedInput': {'x': 1},
    });
    expect(t.replies['p2']!['response'], {'behavior': 'deny', 'message': 'Permission to use Bash has been denied.'});
  });

  test('a callback that throws is answered with an error, not a crash', () async {
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      if (m['type'] == 'user') {
        t.send({
          'type': 'control_request',
          'request_id': 'e1',
          'request': {'subtype': 'hook_callback', 'callback_id': 'hook_9', 'input': <String, dynamic>{}},
        });
      }

      if (m['type'] == 'control_response') {
        t.send(result());
      }
    });
    await query(
      'Go',
      options: ClaudeAgentOptions(hooks: {'Stop': []}),
      transport: t,
    ).toList();

    expect(t.replies['e1']!['subtype'], 'error');
    expect(t.replies['e1']!['error'], contains('hook_9'));
  });

  test('an MCP message is served by the tool of this process', () async {
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      if (m['type'] == 'user') {
        t.send({
          'type': 'control_request',
          'request_id': 'm1',
          'request': {
            'subtype': 'mcp_message',
            'server_name': 'calc',
            'message': {
              'jsonrpc': '2.0',
              'id': 7,
              'method': 'tools/call',
              'params': {
                'name': 'add',
                'arguments': {'a': 2, 'b': 3},
              },
            },
          },
        });
      }

      if (m['type'] == 'control_response') {
        t.send(result());
      }
    });
    await query(
      'Add',
      options: ClaudeAgentOptions(
        mcpServers: {
          'calc': SdkServer(
            SdkMcpServer(
              name: 'calc',
              tools: [
                SdkMcpTool(
                  name: 'add',
                  description: 'Adds',
                  inputSchema: schemaOf({'a': num, 'b': num}),
                  handler: (args) async {
                    return ToolResult.text('${(args['a'] as num) + (args['b'] as num)}');
                  },
                ),
              ],
            ),
          ),
        },
      ),
      transport: t,
    ).toList();

    expect(t.replies['m1']!['response'], {
      'mcp_response': {
        'jsonrpc': '2.0',
        'id': 7,
        'result': {
          'content': [
            {'type': 'text', 'text': '5'},
          ],
        },
      },
    });
  });

  for (final (name, options) in [
    (
      'a permission callback',
      ClaudeAgentOptions(
        canUseTool: (tool, input, context) async {
          return const PermissionAllow();
        },
      ),
    ),
    ('a server of this process', ClaudeAgentOptions(mcpServers: {'calc': SdkServer(SdkMcpServer(name: 'calc'))})),
  ]) {
    test('with $name, input stays open until the first result', () async {
      late FakeTransport fake;
      var endedBeforeResult = false;
      final checked = Completer<void>();
      fake = FakeTransport((t, m) {
        if (answerInitialize(t, m)) {
          return;
        }

        if (m['type'] == 'user') {
          Future<void>.delayed(const Duration(milliseconds: 20), () {
            endedBeforeResult = fake.ended;
            checked.complete();
            t.send(result());
          });
        }
      });
      await query('Go', options: options, transport: fake).toList();
      await checked.future;

      expect(endedBeforeResult, isFalse);
      expect(fake.ended, isTrue);
    });
  }

  test('the client sends control requests and reads one turn at a time', () async {
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      if (m['type'] == 'control_request') {
        t.send({
          'type': 'control_response',
          'response': {'subtype': 'success', 'request_id': m['request_id'], 'response': <String, dynamic>{}},
        });
      }

      if (m['type'] == 'user') {
        t.send(assistant('Turn ${(m['message'] as Map)['content']}'));
        t.send(result());
      }
    });
    final c = ClaudeSdkClient(transport: t);
    await c.connect();
    await c.query('1');
    final first = await c.receiveResponse().toList();
    await c.setModel('claude-other');
    await c.setPermissionMode(PermissionMode.acceptEdits);
    await c.query('2');
    final second = await c.receiveResponse().toList();
    await c.disconnect();

    expect((first[0] as AssistantMessage).text, 'Turn 1');
    expect((second[0] as AssistantMessage).text, 'Turn 2');
    expect(second.last, isA<ResultMessage>());
    expect([for (final m in t.written) (m['request'] as Map?)?['subtype']].nonNulls, [
      'initialize',
      'set_model',
      'set_permission_mode',
    ]);
    expect((t.written[3]['request'] as Map)['mode'], 'acceptEdits');
    expect(t.written.where((m) => m['type'] == 'user').map((m) => m['session_id']), ['default', 'default']);
  });

  test('a refused control request throws ControlError', () async {
    final t = FakeTransport((t, m) {
      if (answerInitialize(t, m)) {
        return;
      }

      t.send({
        'type': 'control_response',
        'response': {'subtype': 'error', 'request_id': m['request_id'], 'error': 'no such model'},
      });
    });
    final c = ClaudeSdkClient(transport: t);
    await c.connect();

    await expectLater(c.setModel('nope'), throwsA(isA<ControlError>()));
    await c.disconnect();
  });
}
