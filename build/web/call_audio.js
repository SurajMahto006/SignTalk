// Tap the call's existing microphone. Never open or stop a device here.
globalThis.createCaptionTap = (stream, onFrame) => {
  const context = new AudioContext({sampleRate: 16000});
  let node;
  return {
    async start() {
      await context.resume();
      await context.audioWorklet.addModule('caption_pcm.js');
      if (context.state !== 'running') throw new Error('Audio context unavailable');
      node = new AudioWorkletNode(context, 'caption-pcm', {
        numberOfOutputs: 0, channelCount: 1, channelCountMode: 'explicit'
      });
      node.port.onmessage = ({data}) => onFrame(data);
      context.createMediaStreamSource(stream).connect(node);
      console.info('[SignTalk][Audio][INFO] Caption audio tap started (16kHz PCM)');
    },
    stop() {
      node?.port.close();
      void context.close();
      console.info('[SignTalk][Audio][INFO] Caption audio tap stopped');
    }
  };
};
