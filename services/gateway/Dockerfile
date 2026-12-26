FROM node:20-slim

WORKDIR /app

COPY package.json package-lock.json .

RUN useradd -m app

RUN chown app:app /app

USER app

RUN npm ci

COPY . .

EXPOSE 8080

CMD ["node","/app/src/index.js"]
