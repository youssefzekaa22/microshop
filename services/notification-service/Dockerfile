FROM node:20-slim

WORKDIR /app

COPY package.json package-lock.json .

RUN npm ci

RUN useradd ahmed

USER ahmed

COPY . .

CMD ["node","/app/src/index.js"]
