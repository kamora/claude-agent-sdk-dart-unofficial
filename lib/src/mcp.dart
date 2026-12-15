/// The result of a tool call, in MCP's format.
class ToolResult {
  const ToolResult(this.content, {this.isError = false});

  /// A result holding one text block.
  ToolResult.text(String text, {bool isError = false})
    : this([
        {'type': 'text', 'text': text},
      ], isError: isError);

  /// MCP content blocks, such as `{'type': 'text', 'text': ...}`.
  final List<Map<String, dynamic>> content;
  final bool isError;

  Map<String, dynamic> toJson() {
    return {'content': content, if (isError) 'isError': true};
  }
}

/// A tool that runs in this process.
class SdkMcpTool {
  const SdkMcpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
    this.annotations,
  });

  final String name;
  final String description;

  /// A JSON schema of the tool's input.
  final Map<String, dynamic> inputSchema;
  final Future<ToolResult> Function(Map<String, dynamic> args) handler;

  /// MCP tool annotations, such as `readOnlyHint`.
  final Map<String, dynamic>? annotations;
}

/// Builds a JSON schema of an object from a map of field names to simple types: `String`, `int`, `double`, `num` or
/// `bool`. Every field is required.
Map<String, dynamic> schemaOf(Map<String, Type> fields) {
  return {
    'type': 'object',
    'properties': {for (final e in fields.entries) e.key: _schemaType(e.value)},
    'required': fields.keys.toList(),
  };
}

Map<String, dynamic> _schemaType(Type t) {
  if (t == String) {
    return {'type': 'string'};
  }

  if (t == int) {
    return {'type': 'integer'};
  }

  if (t == bool) {
    return {'type': 'boolean'};
  }

  if (t == double) {
    return {'type': 'number'};
  }

  if (t == num) {
    return {'type': 'number'};
  }

  throw ArgumentError('No JSON schema type for $t');
}

/// The latest MCP protocol version this server knows; a client asking for another gets its own version back.
const mcpVersion = '2025-06-18';

/// An MCP server that runs in this process and answers the CLI's JSON-RPC messages.
class SdkMcpServer {
  SdkMcpServer({required this.name, this.version = '1.0.0', List<SdkMcpTool> tools = const []})
    : tools = {for (final t in tools) t.name: t};

  final String name;
  final String version;
  final Map<String, SdkMcpTool> tools;

  /// Answers one JSON-RPC message. Returns null for a notification, which gets no reply.
  Future<Map<String, dynamic>?> handle(Map<String, dynamic> message) async {
    final Object? id = message['id'];
    if (id == null) {
      return null;
    }

    final method = message['method'];

    switch (method) {
      case 'initialize':
        return _reply(id, {
          'protocolVersion':
              ((message['params'] as Map<String, dynamic>?) ?? const {})['protocolVersion'] ?? mcpVersion,
          'capabilities': {
            'tools': {'listChanged': false},
          },
          'serverInfo': {'name': name, 'version': version},
        });
      case 'ping':
        return _reply(id, {});
      case 'tools/list':
        return _reply(id, {
          'tools': [
            for (final t in tools.values)
              {
                'name': t.name,
                'description': t.description,
                'inputSchema': t.inputSchema,
                if (t.annotations != null) 'annotations': t.annotations,
              },
          ],
        });
      case 'tools/call':
        return _call(id, (message['params'] as Map<String, dynamic>?) ?? const {});
      default:
        return _error(id, -32601, 'Method not found: $method');
    }
  }

  Future<Map<String, dynamic>> _call(Object id, Map<String, dynamic> params) async {
    final tool = tools[params['name']];
    if (tool == null) {
      return _error(id, -32602, 'Unknown tool: ${params['name']}');
    }

    try {
      return _reply(id, (await tool.handler((params['arguments'] as Map<String, dynamic>?) ?? {})).toJson());
    } catch (e) {
      return _reply(id, ToolResult.text('$e', isError: true).toJson());
    }
  }

  Map<String, dynamic> _reply(Object id, Map<String, dynamic> result) {
    return {'jsonrpc': '2.0', 'id': id, 'result': result};
  }

  Map<String, dynamic> _error(Object id, int code, String text) {
    return {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': text},
    };
  }
}
