import 'errors.dart';

/// One block of a message's content.
sealed class ContentBlock {
  const ContentBlock();
}

class TextBlock extends ContentBlock {
  const TextBlock(this.text);

  final String text;
}

class ThinkingBlock extends ContentBlock {
  const ThinkingBlock(this.thinking, this.signature);

  final String thinking;
  final String signature;
}

class ToolUseBlock extends ContentBlock {
  const ToolUseBlock(this.id, this.name, this.input);

  final String id;
  final String name;
  final Map<String, dynamic> input;
}

class ToolResultBlock extends ContentBlock {
  const ToolResultBlock(this.toolUseId, {this.content, this.isError});

  final String toolUseId;

  /// A string, or a list of content maps, as the CLI sent it.
  final Object? content;
  final bool? isError;
}

class ServerToolUseBlock extends ContentBlock {
  const ServerToolUseBlock(this.id, this.name, this.input);

  final String id;
  final String name;
  final Map<String, dynamic> input;
}

/// A block of a type this SDK does not model yet, kept as the CLI sent it.
class UnknownBlock extends ContentBlock {
  const UnknownBlock(this.data);

  final Map<String, dynamic> data;
}

/// A message read from the CLI.
sealed class Message {
  const Message(this.data);

  /// The message as the CLI sent it.
  final Map<String, dynamic> data;
}

class UserMessage extends Message {
  const UserMessage(super.data, {required this.content, this.parentToolUseId, this.uuid, this.toolUseResult});

  /// A string, or a list of [ContentBlock].
  final Object content;
  final String? parentToolUseId;
  final String? uuid;
  final Object? toolUseResult;
}

class AssistantMessage extends Message {
  const AssistantMessage(
    super.data, {
    required this.content,
    required this.model,
    this.parentToolUseId,
    this.error,
    this.usage,
    this.messageId,
    this.stopReason,
    this.sessionId,
    this.uuid,
  });

  final List<ContentBlock> content;
  final String model;
  final String? parentToolUseId;
  final String? error;
  final Map<String, dynamic>? usage;
  final String? messageId;
  final String? stopReason;
  final String? sessionId;
  final String? uuid;

  /// The text of all text blocks, joined.
  String get text {
    return content.whereType<TextBlock>().map((b) => b.text).join();
  }
}

class SystemMessage extends Message {
  const SystemMessage(super.data, this.subtype);

  final String subtype;
}

class ResultMessage extends Message {
  const ResultMessage(
    super.data, {
    required this.subtype,
    required this.durationMs,
    required this.durationApiMs,
    required this.isError,
    required this.numTurns,
    required this.sessionId,
    this.stopReason,
    this.totalCostUsd,
    this.usage,
    this.result,
    this.structuredOutput,
    this.errors,
  });

  final String subtype;
  final int durationMs;
  final int durationApiMs;
  final bool isError;
  final int numTurns;
  final String sessionId;
  final String? stopReason;
  final double? totalCostUsd;
  final Map<String, dynamic>? usage;
  final String? result;
  final Object? structuredOutput;
  final List<dynamic>? errors;
}

class StreamEvent extends Message {
  const StreamEvent(
    super.data, {
    required this.uuid,
    required this.sessionId,
    required this.event,
    this.parentToolUseId,
  });

  final String uuid;
  final String sessionId;
  final Map<String, dynamic> event;
  final String? parentToolUseId;
}

class RateLimitEvent extends Message {
  const RateLimitEvent(super.data, {required this.status, this.resetsAt, this.type, this.utilization});

  final String status;
  final int? resetsAt;
  final String? type;
  final num? utilization;
}

T _need<T>(Map<String, dynamic> data, Map<String, dynamic> from, String key) {
  final value = from[key];
  if (value is! T) {
    throw MessageParseError('Missing or invalid field "$key" in ${data['type']} message', data);
  }

  return value;
}

ContentBlock _block(Map<String, dynamic> data, Map<String, dynamic> b) {
  switch (b['type']) {
    case 'text':
      return TextBlock(_need<String>(data, b, 'text'));
    case 'thinking':
      return ThinkingBlock(_need<String>(data, b, 'thinking'), (b['signature'] as String?) ?? '');
    case 'tool_use':
      return ToolUseBlock(
        _need<String>(data, b, 'id'),
        _need<String>(data, b, 'name'),
        _need<Map<String, dynamic>>(data, b, 'input'),
      );
    case 'tool_result':
      return ToolResultBlock(
        _need<String>(data, b, 'tool_use_id'),
        content: b['content'],
        isError: b['is_error'] as bool?,
      );
    case 'server_tool_use':
      return ServerToolUseBlock(
        _need<String>(data, b, 'id'),
        _need<String>(data, b, 'name'),
        _need<Map<String, dynamic>>(data, b, 'input'),
      );
    default:
      return UnknownBlock(b);
  }
}

List<ContentBlock> _blocks(Map<String, dynamic> data, Object? raw) {
  if (raw is! List) {
    throw MessageParseError('Invalid content in ${data['type']} message', data);
  }

  return [
    for (final b in raw)
      if (b is Map<String, dynamic>) _block(data, b) else throw MessageParseError('Invalid content block', data),
  ];
}

/// Parses one JSON message from the CLI. Returns null for a type this SDK does not know, so that a newer CLI does not
/// break an older SDK.
Message? parseMessage(Map<String, dynamic> data) {
  switch (data['type']) {
    case 'user':
      final message = _need<Map<String, dynamic>>(data, data, 'message');
      final raw = message['content'];
      if (raw is String) {
        return UserMessage(
          data,
          content: raw,
          parentToolUseId: data['parent_tool_use_id'] as String?,
          uuid: data['uuid'] as String?,
          toolUseResult: data['tool_use_result'],
        );
      }

      return UserMessage(
        data,
        content: _blocks(data, raw),
        parentToolUseId: data['parent_tool_use_id'] as String?,
        uuid: data['uuid'] as String?,
        toolUseResult: data['tool_use_result'],
      );
    case 'assistant':
      final message = _need<Map<String, dynamic>>(data, data, 'message');
      return AssistantMessage(
        data,
        content: _blocks(data, message['content']),
        model: _need<String>(data, message, 'model'),
        parentToolUseId: data['parent_tool_use_id'] as String?,
        error: data['error'] as String?,
        usage: message['usage'] as Map<String, dynamic>?,
        messageId: message['id'] as String?,
        stopReason: message['stop_reason'] as String?,
        sessionId: data['session_id'] as String?,
        uuid: data['uuid'] as String?,
      );
    case 'system':
      return SystemMessage(data, _need<String>(data, data, 'subtype'));
    case 'result':
      return ResultMessage(
        data,
        subtype: _need<String>(data, data, 'subtype'),
        durationMs: _need<int>(data, data, 'duration_ms'),
        durationApiMs: _need<int>(data, data, 'duration_api_ms'),
        isError: _need<bool>(data, data, 'is_error'),
        numTurns: _need<int>(data, data, 'num_turns'),
        sessionId: _need<String>(data, data, 'session_id'),
        stopReason: data['stop_reason'] as String?,
        totalCostUsd: (data['total_cost_usd'] as num?)?.toDouble(),
        usage: data['usage'] as Map<String, dynamic>?,
        result: data['result'] as String?,
        structuredOutput: data['structured_output'],
        errors: data['errors'] as List<dynamic>?,
      );
    case 'stream_event':
      return StreamEvent(
        data,
        uuid: _need<String>(data, data, 'uuid'),
        sessionId: _need<String>(data, data, 'session_id'),
        event: _need<Map<String, dynamic>>(data, data, 'event'),
        parentToolUseId: data['parent_tool_use_id'] as String?,
      );
    case 'rate_limit_event':
      final info = _need<Map<String, dynamic>>(data, data, 'rate_limit_info');
      return RateLimitEvent(
        data,
        status: _need<String>(data, info, 'status'),
        resetsAt: info['resetsAt'] as int?,
        type: info['rateLimitType'] as String?,
        utilization: info['utilization'] as num?,
      );
    default:
      return null;
  }
}
