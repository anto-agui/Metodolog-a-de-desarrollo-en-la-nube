# ---- Etapa 1: Builder ----
FROM node:18-alpine AS builder
WORKDIR /build
COPY package.json ./
RUN npm install --production

# ---- Etapa 2: Runner (imagen final) ----
FROM node:18-alpine AS runner
RUN addgroup -S appgroup && adduser -S appuser -G appgroup
WORKDIR /app
COPY --chown=appuser:appgroup --from=builder /build/node_modules ./node_modules
COPY --chown=appuser:appgroup package.json app.js ./
USER appuser
EXPOSE 8080
ENV PORT=8080
CMD ["node", "app.js"]
