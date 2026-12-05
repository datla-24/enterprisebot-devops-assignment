# --- build stage: compile bytecode so the runtime stage needs nothing else
FROM python:3.12.16-slim-trixie AS build
WORKDIR /src
COPY app.py .
RUN python -m compileall -q app.py

# --- runtime stage
FROM python:3.12.16-slim-trixie
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app
WORKDIR /app
COPY --from=build /src/app.py .
USER 10001:10001
EXPOSE 8080
CMD ["python", "app.py"]
