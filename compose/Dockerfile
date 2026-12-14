FROM python:3.12-slim AS base
WORKDIR /coursework
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1

FROM base AS api
COPY app/api/requirements.txt requirements.txt
RUN pip install --no-cache-dir -r requirements.txt
COPY app/api/ app/api/
CMD ["python", "-m", "uvicorn", "app.api.main:app", "--host", "0.0.0.0"]

FROM base AS ui
COPY app/ui/requirements.txt requirements.txt
RUN pip install --no-cache-dir -r requirements.txt
COPY app/ui/ app/ui/
CMD ["python", "-m", "streamlit", "run", "app/ui/main.py", "--server.address", "0.0.0.0", "--browser.gatherUsageStats", "false"]

FROM postgres:18 AS db
COPY db/migrations/ /coursework/db/migrations/
COPY db/seeds/ /coursework/db/seeds/
COPY --chmod=0644 compose/init-db.sh /docker-entrypoint-initdb.d/10-coursework.sh

FROM dpage/pgadmin4:9.20 AS pgadmin
COPY --chmod=0644 compose/pgadmin-servers.json /pgadmin4/servers.json
