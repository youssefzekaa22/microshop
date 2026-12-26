FROM node:20-slim

WORKDIR /app

COPY package.json package-lock.json .

RUN useradd -m ahmed

RUN chown ahmed:ahmed /app

USER ahmed

RUN npm ci

COPY . .

EXPOSE 8080

CMD ["node","/app/src/index.js"]
