class GestureDetection {
  const GestureDetection({
    required this.status,
    this.gesture,
    this.label,
    this.score = 0,
    this.message,
  });

  final String status;
  final String? gesture;
  final String? label;
  final double score;
  final String? message;

  bool get isRecognized => status == 'recognized' && (label?.isNotEmpty ?? false);
}

class GestureCaptionMessage {
  const GestureCaptionMessage({
    required this.fromParticipantId,
    required this.gesture,
    required this.label,
    required this.score,
  });

  final String? fromParticipantId;
  final String gesture;
  final String label;
  final double score;
}

class IslCaptionMessage {
  const IslCaptionMessage({
    required this.fromParticipantId,
    required this.word,
    required this.sentence,
    required this.confidence,
    this.roomId,
    this.text = '',
    this.rawLabel,
    this.timestamp,
    this.isFinal = true,
    this.source = 'signsense',
    this.seq,
    this.handsDetected,
  });

  final String? fromParticipantId;
  final String? roomId;
  final String word;
  final String sentence;
  final String text;
  final String? rawLabel;
  final double confidence;
  final int? timestamp;
  final bool isFinal;
  final String source;
  final int? seq;
  final int? handsDetected;

  String get displayText {
    if (text.trim().isNotEmpty) return text.trim();
    if (sentence.trim().isNotEmpty) return sentence.trim();
    return word.trim();
  }
}

enum CaptionOrigin { isl, speech }

class UnifiedCaptionEntry {
  const UnifiedCaptionEntry({
    required this.id,
    required this.speakerLabel,
    required this.isLocal,
    required this.origin,
    required this.text,
    required this.timestampMs,
    this.participantId,
    this.rawLabel,
    this.confidence,
    this.isFinal = true,
    this.seq,
    this.engineSource,
  });

  final String id;
  final String speakerLabel;
  final String? participantId;
  final bool isLocal;
  final CaptionOrigin origin;
  final String text;
  final String? rawLabel;
  final double? confidence;
  final int timestampMs;
  final bool isFinal;
  final int? seq;
  final String? engineSource;
}

class SpeechCaptionMessage {
  const SpeechCaptionMessage({
    required this.fromParticipantId,
    this.local = false,
    this.isFinal = true,
    required this.text,
  });

  final String? fromParticipantId;
  final bool local;
  final bool isFinal;
  final String text;
}
