FROM node:20-alpine
WORKDIR /app

# install deps first (better layer caching)
COPY package*.json ./
RUN npm install --omit=dev --no-audit --no-fund

# app source
COPY . .

# the connector listens on $PORT (hosts set this; default 8080)
ENV PORT=8080
EXPOSE 8080

CMD ["node", "server.js"]
