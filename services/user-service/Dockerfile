FROM node:20-slim
WORKDIR /app
COPY package.json package-lock.json .
RUN npm ci
COPY . .
RUN useradd -m app
USER app
CMD ["node","/app/src/index.js"]
