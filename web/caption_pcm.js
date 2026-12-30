class CaptionPCM extends AudioWorkletProcessor {
  constructor() {
    super();
    this.buffer = new Uint8Array(3200);
    this.index = 0;
  }
  process(inputs) {
    const samples = inputs[0]?.[0];
    if (!samples) return true;
    for (const sample of samples) {
      const value = Math.max(-32768, Math.min(32767, Math.round(sample * 32768)));
      this.buffer[this.index++] = value & 255;
      this.buffer[this.index++] = value >> 8;
      if (this.index === this.buffer.length) {
        this.port.postMessage(this.buffer);
        this.index = 0;
      }
    }
    return true;
  }
}
registerProcessor('caption-pcm', CaptionPCM);
