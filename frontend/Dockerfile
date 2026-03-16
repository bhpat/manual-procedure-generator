# ── Stage 1: Build React app ───────────────────────────────────────
FROM node:20-slim AS build

WORKDIR /app
COPY package.json package-lock.json* ./
RUN npm ci
COPY . .

# VITE_API_BASE_URL is baked into the JS bundle at build time.
# Pass it as a build arg:
#   --build-arg VITE_API_BASE_URL=https://app-backend-procgen-dev-XX.azurewebsites.net
ARG VITE_API_BASE_URL=""
ENV VITE_API_BASE_URL=${VITE_API_BASE_URL}

# Entra ID auth — baked into the JS bundle at build time.
# Get these from Terraform outputs: entra_client_id and entra_tenant_id
ARG VITE_ENTRA_CLIENT_ID=""
ARG VITE_ENTRA_TENANT_ID=""
ARG VITE_ENTRA_API_SCOPE=""
ARG VITE_ADMIN_GROUP_ID=""
ENV VITE_ENTRA_CLIENT_ID=${VITE_ENTRA_CLIENT_ID}
ENV VITE_ENTRA_TENANT_ID=${VITE_ENTRA_TENANT_ID}
ENV VITE_ENTRA_API_SCOPE=${VITE_ENTRA_API_SCOPE}
ENV VITE_ADMIN_GROUP_ID=${VITE_ADMIN_GROUP_ID}

RUN npm run build
# Output: /app/dist/

# ── Stage 2: Serve with Nginx ──────────────────────────────────────
FROM nginx:alpine

# Remove default nginx config
RUN rm /etc/nginx/conf.d/default.conf

# Custom nginx config for SPA routing
COPY nginx.conf /etc/nginx/conf.d/default.conf

# Copy built static files
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 80
CMD ["nginx", "-g", "daemon off;"]
