class WebRtcVideoDomStatus {
  const WebRtcVideoDomStatus({
    required this.elementFound,
    this.videoWidth = 0,
    this.videoHeight = 0,
    this.readyState = 0,
    this.paused = false,
    this.audioElementsCount = 0,
  });

  final bool elementFound;
  final int videoWidth;
  final int videoHeight;
  final int readyState;
  final bool paused;
  final int audioElementsCount;
}
