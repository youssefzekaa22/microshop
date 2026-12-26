FROM node:20-slim

WORKDIR /app

COPY package.json package-lock.json .

RUN npm ci

RUN useradd -m app

USER app

COPY . .

CMD ["node","/app/src/index.js"]
