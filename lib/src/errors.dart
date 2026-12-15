/// Base class of every error this SDK throws.
class ClaudeSdkError implements Exception {
  ClaudeSdkError(this.message);

  final String message;

  @override
  String toString() {
    return '$runtimeType: $message';
  }
}

/// The Claude Code CLI could not be found.
class CliNotFoundError extends ClaudeSdkError {
  CliNotFoundError(super.message);
}

/// The CLI process could not be started, or a write to it failed.
class CliConnectionError extends ClaudeSdkError {
  CliConnectionError(super.message);
}

/// The CLI process ended with a non-zero exit code.
class ProcessError extends ClaudeSdkError {
  ProcessError(super.message, {this.exitCode, this.stderr});

  final int? exitCode;
  final String? stderr;
}

/// A line from the CLI was not valid JSON.
class CliJsonDecodeError extends ClaudeSdkError {
  CliJsonDecodeError(this.line, Object error) : super('Failed to decode JSON: $error');

  final String line;
}

/// A JSON message from the CLI lacked a field this SDK needs.
class MessageParseError extends ClaudeSdkError {
  MessageParseError(super.message, [this.data]);

  final Map<String, dynamic>? data;
}

/// A control request was refused by the CLI or did not get an answer in time.
class ControlError extends ClaudeSdkError {
  ControlError(super.message);
}
