FROM node:24-bookworm-slim

RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*

# Node 24 (LTS) ships npm 11, so no global npm upgrade is needed any more.

WORKDIR /app

COPY package*.json ./

RUN npm ci

ARG NEXT_PUBLIC_API_BASE
ENV NEXT_PUBLIC_API_BASE=${NEXT_PUBLIC_API_BASE}

COPY . .

RUN npm run build

EXPOSE 3000

CMD ["npm", "run", "start"]
