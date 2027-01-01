FROM node:22-alpine
WORKDIR /app
COPY tools/signaling-server/package.json tools/signaling-server/package-lock.json ./
RUN npm ci --omit=dev
COPY tools/signaling-server/server.js tools/signaling-server/auth.js tools/signaling-server/gemini.js tools/signaling-server/caption-config.js tools/signaling-server/signaling-room.js tools/signaling-server/signaling-logic.js ./
COPY build/web ./public
ENV STATIC_DIR=/app/public
ENV SIGNALING_HOST=0.0.0.0
ENV PORT=8080
ENV NODE_OPTIONS=--max-old-space-size=384
EXPOSE 8080
CMD ["node", "server.js"]
