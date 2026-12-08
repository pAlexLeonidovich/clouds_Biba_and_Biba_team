# Лабораторная работа №3 — CI/CD

## Цель работы
Построить автоматизированный CI/CD пайплайн в **GitHub Actions** для сервиса из предыдущих лабораторных работ, реализующий принцип: *плохой и уязвимый код блокируется автоматически, а качественный и проверенный код самостоятельно собирается, сканируется, публикуется и доезжает до продакшена*.

---

## 1. Сравнение пайплайнов и разбор практик

### «Плохой» пайплайн (`lab_3/bad-ci.yml`)

```yaml
name: Bad CI/CD Pipeline

on: [push]

# Bad practice 1: секреты и пароли захардкожены в открытом виде 
env:
  DOCKER_USER: "myuser"
  DOCKER_PASSWORD: "SuperSecretPassword123"

jobs:
  build-and-deploy:
    runs-on: ubuntu-latest
    steps:
      # Bad practice 2: незафиксированная версия экшена (@main вместо @v4)
      - uses: actions/checkout@main

      # Bad practice 3: нет стадий проверки кода (lint / test) и нет security-скана (Trivy)
      # Bad practice 4: нет кеширования Docker-слоёв и тег только :latest
      - name: Build and push without checks
        run: |
          echo "${{ env.DOCKER_PASSWORD }}" | docker login -u "${{ env.DOCKER_USER }}" --password-stdin
          docker build -t myapp:latest ./lab_2/backend
          docker push myapp:latest
```

#### Разбор bad practices:
1. **Хардкод секретов в открытом виде в YAML**: логины, токены и пароли записаны прямо в коде пайплайна/
2. **Незафиксированные версии экшенов (`@main`)**: использование плавающей ветки вместо конкретного тега (`@v4`) грозит внезапной поломкой пайплайна при обновлении внешнего репозитория авторами экшена.
3. **Отсутствие проверок качества и безопасности**: код деплоится «вслепую» — нет стадий линтинга, юнит-тестов и сканирования контейнеров на известные CVE.
4. **Отсутствие кеширования и тег только `:latest`**: каждый прогон собирает образ с нуля, тратя время и трафик, а тег `:latest` перезаписывает предыдущие сборки, делая невозможным откат (rollback) на конкретную версию.

---

### «Хороший» пайплайн (`.github/workflows/ci-cd.yml`)

Реализует полный цикл из 6 стадий:
**проверка кода (lint/test) → сборка образа → скан образа (Trivy) → публикация (push в GHCR) → деплой (на Self-Hosted Runner) → проверка живого сервиса (curl)**.

```yaml
name: Good CI/CD Pipeline

on:
  push:
    branches: [ main ]

env:
  IMAGE_NAME: ghcr.io/palexleonidovich/steam-backend

jobs:
  # Стадия 1: Проверка кода (lint + unit tests)
  lint-and-test:
    name: 1. Lint & Test
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Set up Python 3.10 (with pip cache)
        uses: actions/setup-python@v5
        with:
          python-version: '3.10'
          cache: 'pip'
          cache-dependency-path: 'lab_2/backend/requirements.txt'

      - name: Install dependencies and linters
        run: |
          python -m pip install --upgrade pip
          pip install -r lab_2/backend/requirements.txt pytest "httpx<0.28.0" ruff

      - name: Run Ruff linter
        run: ruff check lab_2/backend --select F --ignore F401

      - name: Run Pytest
        run: |
          export PYTHONPATH=$PYTHONPATH:$(pwd)/lab_2/backend
          pytest lab_2/backend -v

  # Стадии 2, 3, 4: Сборка -> Скан безопасности (Trivy) -> Публикация (push)
  build-scan-push:
    name: 2-4. Build, Trivy Scan & Push
    needs: lint-and-test
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@v3

      - name: Log in to GitHub Container Registry
        uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - name: Build Docker image (with GHA layer cache)
        uses: docker/build-push-action@v6
        with:
          context: ./lab_2/backend
          file: ./lab_2/backend/Dockerfile
          push: false
          load: true
          tags: |
            ${{ env.IMAGE_NAME }}:${{ github.sha }}
            ${{ env.IMAGE_NAME }}:latest
          cache-from: type=gha
          cache-to: type=gha,mode=max

      - name: Trivy scan (full report for table)
        run: |
          docker run --rm \
            -v /var/run/docker.sock:/var/run/docker.sock \
            -v /tmp/trivy-cache:/root/.cache/ \
            aquasec/trivy:0.58.1 image \
            --format table --exit-code 0 \
            --severity CRITICAL,HIGH,MEDIUM,LOW \
            ${{ env.IMAGE_NAME }}:${{ github.sha }}

      - name: Trivy Security Gate (fail on CRITICAL)
        run: |
          docker run --rm \
            -v /var/run/docker.sock:/var/run/docker.sock \
            -v /tmp/trivy-cache:/root/.cache/ \
            aquasec/trivy:0.58.1 image \
            --format table --exit-code 1 \
            --severity CRITICAL \
            ${{ env.IMAGE_NAME }}:${{ github.sha }}

      - name: Push verified image to GHCR
        uses: docker/build-push-action@v6
        with:
          context: ./lab_2/backend
          file: ./lab_2/backend/Dockerfile
          push: true
          tags: |
            ${{ env.IMAGE_NAME }}:${{ github.sha }}
            ${{ env.IMAGE_NAME }}:latest
          cache-from: type=gha

  # Стадии 5 и 6: Деплой на локальную машину -> Проверка живого сервиса (curl)
  deploy-and-verify:
    name: 5-6. Deploy & Smoke Check
    needs: build-scan-push
    runs-on: self-hosted
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Log in to GHCR and pull new image
        shell: powershell
        run: |
          "${{ secrets.GITHUB_TOKEN }}" | docker login ghcr.io -u "${{ github.actor }}" --password-stdin
          docker pull ${{ env.IMAGE_NAME }}:${{ github.sha }}

      - name: Deploy stack with Docker Compose
        shell: powershell
        env:
          BACKEND_IMAGE: ${{ env.IMAGE_NAME }}:${{ github.sha }}
        run: |
          docker rm -f lab2_backend lab2_frontend lab2_db 2>$null
          docker compose -f lab_2/docker-compose.yml up -d --no-build

      - name: Verify live service with curl
        shell: powershell
        run: |
          Write-Host "Waiting for service to become healthy..."
          Start-Sleep -Seconds 5
          for ($i = 1; $i -le 15; $i++) {
            try {
              $resp = Invoke-WebRequest -Uri "http://localhost/api/health" -UseBasicParsing -TimeoutSec 2
              if ($resp.StatusCode -eq 200) { break }
            } catch {}
            Start-Sleep -Seconds 2
          }
          Write-Host "=== /api/health ==="
          curl.exe -i -s http://localhost/api/health
          Write-Host "`n=== /api/comments ==="
          curl.exe -i -s http://localhost/api/comments
```

#### Реализованные Best Practices:
- **Безопасность секретов**: аутентификация в реестре пакетов осуществляется через встроенный одноразовый токен `${{ secrets.GITHUB_TOKEN }}` без открытых паролей в коде.
- **Фиксация версий**: все экшены зафиксированы по мажорным релизам (`@v4`, `@v5`, `@v6`), образ Trivy зафиксирован версией `0.58.1`.
- **Двухуровневое кеширование**: настроен кеш зависимостей `pip` (`actions/setup-python`) и кеш слоёв Docker через GitHub Actions Cache (`type=gha`).
- **Версионирование образов**: каждый образ тегируется SHA-хешем коммита (`${{ github.sha }}`) и `:latest`.
- **Self-Hosted Runner**: автоматический деплой на локальную машину с последующим smoke-тестом эндпоинтов.

---

## 2. Результаты работы пайплайна

### Демонстрация 1. Пайплайн ловит плохой код
При обнаружении ошибок линтером `ruff` или падении автотестов пайплайн завершается с ошибкой на первой стадии (`1. Lint & Test`), блокируя сборку, публикацию и деплой.

> <img width="1698" height="1132" alt="image" src="https://github.com/user-attachments/assets/0550cd81-0568-482a-9e84-0cbf10b4b0e3" />

> <img width="1692" height="1289" alt="image" src="https://github.com/user-attachments/assets/93ddf7ce-0695-4cc0-b568-4090fcc32c50" />

---

### Демонстрация 2. Работа Security-gate (сканирование Trivy)
В `Dockerfile` был временно установлен старый «жирный» базовый образ (`python:3.8-buster`), содержащий устаревшие системные библиотеки (`openssh-client`, `zlib1g`, `python2.7`, `linux-libc-dev`).

- Стадия `Trivy Security Gate` обнаружила уязвимости уровня **CRITICAL** и завершилась с кодом 1, заблокировав публикацию и деплой уязвимого контейнера.
- После возврата к актуальному лёгкому образу `python:3.10-slim` критические уязвимости были полностью устранены, и security-gate позеленел.

#### Таблица Trivy (до и после исправления):

| Базовый образ | CRITICAL | HIGH | MEDIUM | LOW | Итог Security Gate |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **До:** `python:3.8-buster` (устаревший полный) | **17** | **399** | **572** | **108** | **FAILED** (деплой заблокирован) |
| **После:** `python:3.10-slim` (актуальный slim) | **0** | **57** | **109** | **91** | **PASSED** (допущен к деплою) |

---

### Демонстрация 3. Хороший код доезжает сам
После устранения ошибок линтера и возврата чистого базового образа пайплайн успешно выполнил все стадии:
1. `Lint & Test` — 30s;
2. `Build, Trivy Scan & Push` — 43s (образ собран, проверен Trivy и опубликован в `ghcr.io`);
3. `Deploy & Smoke Check` — 59s (раннер на ПК скачал новый образ, перезапустил стек и подтвердил работоспособность через `curl`).

> <img width="1691" height="1010" alt="image" src="https://github.com/user-attachments/assets/a075c302-bb6e-4504-97b3-1d77ffa677f1" />

#### Вывод живого задеплоенного сервиса (`curl` из логов шага `Verify live service with curl`):

> <img width="744" height="506" alt="image" src="https://github.com/user-attachments/assets/a002e1cc-2df4-43a8-82e9-56c3da0aa3b0" />

```text
Waiting for service to become healthy...
=== /api/health ===
HTTP/1.1 200 OK
Server: nginx/1.27.5
Date: Tue, 08 Dec 2026 17:56:13 GMT
Content-Type: application/json
Content-Length: 61
Connection: keep-alive
x-backend-server: docker-backend-1

{"status":"ok","backend":"docker-backend-1","db":"connected"}
=== /api/comments ===
HTTP/1.1 200 OK
Server: nginx/1.27.5
Date: Tue, 08 Dec 2026 17:56:13 GMT
Content-Type: application/json
Content-Length: 73
Connection: keep-alive
x-backend-server: docker-backend-1

[{"id":1,"author":"DockerTest","text":"works","date":"08.12.2026 15:30"}]
```

---

## Вывод
В ходе работы был спроектирован надёжный production-ready CI/CD пайплайн в GitHub Actions:
- Прочитан текст про Васю
- Пожелели себя пока делали хороший CI/CD 12 раз
- Исключены критические bad practices (открытые секреты, незафиксированные экшены, отсутствие проверок);
- Внедрён автоматический контроль качества кода (линтер Ruff + автотесты pytest);
- Реализован Security Gate на базе Trivy, блокирующий продвижение образов с уязвимостями уровня `CRITICAL`;
- Настроен безопасный деплой на собственный раннер (Self-Hosted Runner) с автоматической проверкой работоспособности сервиса после релиза.
