globalThis.createGeminiSpeech = (notify) => {
  let socket, stream, tap, alive = false;
  const stop = () => {
    alive = false;
    tap?.stop(); tap = null;
    stream?.getTracks().forEach(track => track.stop()); stream = null;
    if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify({type:'transcription_stop'}));
    socket?.close(); socket = null;
  };
  return {
    async start(url, token) {
      if (!token || !String(token).trim()) {
        notify('network', 'Sign in with a verified account for Gemini captions.');
        return;
      }
      alive = true;
      try {
        const ws = socket = new WebSocket(url);
        await new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error('Connection timed out')), 12000);
          ws.onopen = () => { clearTimeout(timer); resolve(); };
          ws.onerror = ws.onclose = () => { clearTimeout(timer); reject(new Error('Connection failed')); };
        });
        if (!alive) return;
        ws.onmessage = async event => {
          const msg = JSON.parse(event.data);
          if (!alive) return;
          if (msg.type === 'transcription_result') notify(msg.final ? 'final' : 'partial', msg.text);
          if (msg.type === 'transcription_status') {
            if (msg.state !== 'ready') {
              stop();
              const type = ['error', 'timeout'].includes(msg.state) ? 'network' : 'error';
              notify(type, 'Gemini unavailable (' + msg.state + ').');
              return;
            }
            if (tap) return;
            try {
              stream = await navigator.mediaDevices.getUserMedia({audio:true});
              if (!alive) { stream.getTracks().forEach(track => track.stop()); return; }
              tap = createCaptionTap(stream, data => { if (alive && ws.readyState === 1 && ws.bufferedAmount < 64000) ws.send(data); });
              const currentTap = tap;
              // Browsers can suspend Web Audio until the user taps the page.
              let timer;
              try {
                await Promise.race([
                  currentTap.start(),
                  new Promise((_, reject) => {
                    timer = setTimeout(() => reject(new Error('audio-start')), 5000);
                  }),
                ]);
              } finally {
                clearTimeout(timer);
              }
              if (!alive) return;
              notify('ready', '');
            } catch (error) {
              if (!alive) return;
              stop();
              const message = error.name === 'NotAllowedError'
                ? 'Allow microphone access, then tap Retry captions.'
                : error.name === 'NotFoundError'
                  ? 'Connect a microphone, then tap Retry captions.'
                  : 'Could not start audio. Tap Retry captions.';
              notify('error', message);
            }
          }
        };
        ws.onclose = () => { if (alive) { stop(); notify('network', 'Speech server disconnected.'); } };
        ws.send(JSON.stringify({type:'auth', token: String(token).trim()}));
        ws.send(JSON.stringify({type:'transcription_start', id:1}));
      } catch (_) { if (alive) { stop(); notify('network', 'Speech server unavailable.'); } }
    }, stop
  };
};
