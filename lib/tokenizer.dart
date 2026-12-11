/// Synchronous Tiktoken BPE encoders for the bundled `cl100k_base` and
/// `o200k_base` vocabularies.
///
/// Run substantial work in an application-owned isolate or Web Worker; the
/// research engine already does so for context packing.
library;

export 'src/config.dart' show TokenEncoding;
export 'src/tokenizer/common/byte_array.dart' show ByteArray;
export 'src/tokenizer/error/tiktoken_error.dart' show TiktokenError;
export 'src/tokenizer/tiktoken.dart';
