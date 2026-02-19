# Stage 1: build frontend
FROM node:18 AS nodebuild
WORKDIR /app
COPY frontend/package.json /app/package.json
COPY frontend/package-lock.json /app/package-lock.json
COPY frontend/vite.config.js /app/vite.config.js
COPY frontend/index.html /app/index.html
COPY frontend/src /app/src
RUN npm ci
RUN npm run build

# Stage 2: python runtime
FROM python:3.11-slim
WORKDIR /app

# Install pre-downloaded wheels (no network needed during build)
COPY ./backend/wheels /tmp/wheels
COPY ./backend/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir --no-index --find-links /tmp/wheels -r /tmp/requirements.txt \
    && rm -rf /tmp/wheels /tmp/requirements.txt

# Copy backend code
COPY ./backend /app

# Copy built frontend into static folder
COPY --from=nodebuild /app/dist /app/static

ENV FLASK_ENV=production
ENV PORT=8000

EXPOSE 8000
CMD ["gunicorn", "--bind", "0.0.0.0:8000", "app:app", "--workers", "2"]
