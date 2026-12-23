FROM node:24-alpine
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev
COPY server.js access.js ./
USER node
EXPOSE 9000
CMD ["node", "server.js"]
