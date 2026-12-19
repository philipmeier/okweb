# Stage 1: Build the static Astro site
FROM node:22-alpine AS builder

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci

COPY . .

ARG SITE_URL=https://10zebra.com
ENV SITE_URL=${SITE_URL}

RUN npm run build

# Stage 2: Serve static files via Nginx on Google Cloud Run
FROM nginx:1.27-alpine

ENV PORT=8080
# Restrict envsubst to ${PORT} so Nginx variables ($uri, $host, etc.) stay intact
ENV NGINX_ENVSUBST_FILTER=^PORT$

RUN rm -f /etc/nginx/conf.d/default.conf
COPY nginx.conf /etc/nginx/templates/default.conf.template
COPY --from=builder /app/dist /usr/share/nginx/html

EXPOSE 8080

CMD ["nginx", "-g", "daemon off;"]

