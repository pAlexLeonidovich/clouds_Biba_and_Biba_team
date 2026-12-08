# Лабораторная работа №2 — Docker

## Цель работы
Упаковать бэкенд сервиса из Лабы 0 в Docker-образ (сравнив «плохой» и «хороший» подходы к написанию `Dockerfile`), а также поднять весь стек приложения (фронтенд, бэкенд, PostgreSQL) через `docker compose` с сохранением данных в именованном томе и сетевой изоляцией БД от фронтенда.

---

## Часть 1. Сравнение «плохого» и «хорошего» Dockerfile

### Подготовка приложения к контейнеризации
В `lab_2/backend/main.py` блок раздачи статики фронтенда обёрнут в проверку `if os.path.exists(FRONTEND_DIR):`, чтобы бэкенд не падал при запуске в отдельном контейнере без папки `frontend` (в Docker за раздачу фронтенда отвечает отдельный сервис `nginx`).

---

### «Плохой» образ (`lab_2/backend/Dockerfile.bad`)

```dockerfile
# Bad practice 1: тяжёлый полный образ (~1 ГБ) вместо slim/alpine
FROM python:3.10

WORKDIR /app

# Bad practice 2: установка лишних пакетов без очистки apt-кеша
RUN apt-get update && apt-get install -y curl vim

# Bad practice 3: копируем весь код ДО установки зависимостей (ломает кеш слоёв)
COPY . .

# Bad practice 4: сохраняем кеш pip в образе (раздувает размер)
RUN pip install -r requirements.txt

# Bad practice 5: запуск от root (нет директивы USER) и нет HEALTHCHECK

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
```

#### Реализованные bad practices и их разбор:
1. **Использование `latest` / тяжёлого базового образа**: при первоначальной попытке с `FROM python:latest` сборка вообще сломалась, так как `latest` подтянул самую новую версию Python, несовместимую с версиями в `requirements.txt` (`pydantic==2.6.4`) — наглядный пример риска незафиксированных тегов. Замена на полный образ `python:3.10` позволила собрать образ, но раздула его до **1.76 GB** за счёт лишних системных утилит и компиляторов.
2. **Лишние пакеты и неочищенный кеш**: установка `curl` и `vim` с сохранением списков `apt` и кеша `pip` увеличивает размер образа и поверхность атаки.
3. **Неправильный порядок слоёв (`COPY . .` до `pip install`)**: любое изменение даже одной строки кода в `main.py` сбрасывает кеш и заставляет Docker заново скачивать и устанавливать все зависимости.
4. **Нет `.dockerignore` и `multi-stage build`**: в контекст сборки и итоговый образ попадает всё содержимое папки, включая ненужные файлы.
5. **Запуск от `root` и отсутствие `HEALTHCHECK`**: приложение внутри контейнера работает с правами суперпользователя, а Docker не отслеживает фактическую готовность API.

---

### «Хороший» образ (`lab_2/backend/Dockerfile` + `.dockerignore`)

**`.dockerignore`:**
```text
__pycache__/
*.pyc
*.pyo
.git/
.idea/
venv/
.venv/
Dockerfile*
*.md
```

**`Dockerfile`:**
```dockerfile
# Сборка зависимостей 
FROM python:3.10-slim AS builder

WORKDIR /app

# Создаём изолированное venv для библиотек
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

# Сначала копируем только requirements.txt — порядок слоёв под кеш!
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Финальный лёгкий образ 
# Зафиксированная минорная версия лёгкого базового образа
FROM python:3.10-slim

WORKDIR /app

# Забираем только готовые библиотеки из первого этапа
COPY --from=builder /opt/venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

# Создаём обычного пользователя (не root)
RUN useradd --create-home --uid 1000 appuser

# Код копируем самым последним слоем
COPY --chown=appuser:appuser main.py .

# Переключаемся на обычного пользователя
USER appuser

EXPOSE 8000

# Проверка здоровья сервиса
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/api/health')" || exit 1

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
```

#### Как исправлены плохие практики:
- **Зафиксированный лёгкий базовый образ**: `python:3.10-slim` вместо `latest` / полного `python:3.10`.
- **Multi-stage build**: зависимости устанавливаются в этапе `builder` с `--no-cache-dir`, а в финальный образ переносится только готовое окружение `/opt/venv`.
- **Отдельный пользователь**: создан пользователь `appuser` (`USER appuser`), приложение не работает от `root`.
- **`.dockerignore`**: исключены кэши Python, IDE-файлы, окружения и сами `Dockerfile`.
- **Порядок слоёв под кеш**: сначала `requirements.txt` и `pip install`, затем в самом конце — `COPY main.py .`.
- **`HEALTHCHECK`**: настроен опрос эндпоинта `/api/health` стандартным модулем Python (без установки `curl`).

---

### Сравнение образов по трём критериям

| Критерий | Плохой образ (`steam-backend:bad`) | Хороший образ (`steam-backend:good`) |
| :--- | :--- | :--- |
| **Размер** | **1.76 GB** (460 MB) | **245 MB** (58.6 MB) — меньше в ~7 раз |
| **Пользователь (`whoami`)** | `root` | `appuser` |
| **Пересборка после правки 1 строки кода** | **15.198 s** (`Building 14.3s`) | **1.415 s** (`Building 0.5s`) — быстрее в ~10 раз |

> <img width="1297" height="1271" alt="image" src="https://github.com/user-attachments/assets/5b0b6d43-69d6-4478-a87b-d0de337b4368" />


**Объяснение разницы в скорости пересборки (кеш слоёв):**
После добавления одной строки комментария в `main.py` были выполнены замеры `time docker build ...`:
- В плохом образе изменение `main.py` произошло на шаге `COPY . .` (до `pip install`), из-за чего кеш следующего слоя сбросился и `RUN pip install -r requirements.txt` заново скачивал и устанавливал все пакеты (`15.198 s`).
- В хорошем образе `requirements.txt` не изменился, поэтому весь этап `builder` и установка зависимостей взялись из кеша (`CACHED`), а пересобрался только последний слой `COPY --chown=appuser:appuser main.py .` (`1.415 s`).

> <img width="1262" height="894" alt="image" src="https://github.com/user-attachments/assets/c4442372-c370-40a8-974f-215aeb7b3126" />


---

## Часть 2. Стек приложения в `docker-compose`

### Конфигурация `nginx` для контейнера фронтенда (`lab_2/nginx.conf`)

```nginx
server {
    listen 80;
    server_name localhost;

    # Запросы к API проксируются на контейнер backend по внутренней сети Docker
    location /api/ {
        proxy_pass http://backend:8000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }

    # Статика фронтенда отдаётся самим nginx
    location / {
        root /usr/share/nginx/html;
        index index.html;
        try_files $uri $uri/ =404;
    }
}
```

### Файл `lab_2/docker-compose.yml`

```yaml
services:
  db:
    image: postgres:16-alpine
    container_name: lab2_db
    environment:
      POSTGRES_DB: steam_db
      POSTGRES_USER: postgres
      POSTGRES_PASSWORD: postgres
    volumes:
      - postgres_data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres -d steam_db"]
      interval: 3s
      timeout: 3s
      retries: 10
    networks:
      - backend_net

  backend:
    build: ./backend
    image: steam-backend:good
    container_name: lab2_backend
    environment:
      DB_HOST: db
      DB_PORT: 5432
      DB_NAME: steam_db
      DB_USER: postgres
      DB_PASSWORD: postgres
      INSTANCE_ID: docker-backend-1
    depends_on:
      db:
        condition: service_healthy
    networks:
      - backend_net
      - frontend_net

  frontend:
    image: nginx:1.27-alpine
    container_name: lab2_frontend
    ports:
      - "80:80"
    volumes:
      - ../lab_0/frontend:/usr/share/nginx/html:ro
      - ./nginx.conf:/etc/nginx/conf.d/default.conf:ro
    depends_on:
      - backend
    networks:
      - frontend_net

volumes:
  postgres_data:

networks:
  frontend_net:
  backend_net:
```

### Запуск всего стека
Командой `docker compose up -d --build` подняты все три сервиса (`lab2_db`, `lab2_backend`, `lab2_frontend`), созданы две изолированные сети и именованный том `lab_2_postgres_data`.

> <img width="1161" height="740" alt="image" src="https://github.com/user-attachments/assets/a7375880-a54a-4d40-a4a1-51298ce58bf9" />

---

## Проверки работы стека

### 1. Сохранение данных в именованном томе (`postgres_data`)
1. Через API добавлен тестовый комментарий (`{"author":"DockerTest","text":"works"}`).
2. Контейнер БД принудительно удалён командой `docker rm -f lab2_db`.
3. Стек снова поднят командой `docker compose up -d`.
4. Повторный запрос `GET /api/comments` вернул сохранённую запись:
   `[{"id":1,"author":"DockerTest","text":"works","date":"08.12.2026 15:30"}]`.

> <img width="1214" height="456" alt="image" src="https://github.com/user-attachments/assets/21734ee3-22fc-4ede-a843-090410b4fb6a" />

### 2. Сетевая изоляция (фронт не имеет доступа к БД)
В `docker-compose.yml` настроены две раздельные сети: `frontend_net` (связывает `frontend` и `backend`) и `backend_net` (связывает `backend` и `db`).
- Попытка подключиться к `db:5432` из контейнера **`backend`** прошла успешно (`OK: backend connected to db`).
- Попытка подключиться к `db:5432` из контейнера **`frontend`** завершилась ошибкой (`nc: bad address 'db'`).

> <img width="1367" height="281" alt="image" src="https://github.com/user-attachments/assets/2fec4c36-e46d-401b-94c5-8f4bf7eb41ff" />

**Вывод:** Приложение упаковано в оптимизированный multi-stage Docker-образ (размер уменьшен в ~7 раз, пересборка по кешу ускорена в ~10 раз, запуск от обычного пользователя), весь стек поднимается одной командой `docker compose up -d`, данные БД надёжно сохраняются в именованном томе, а фронтенд сетевым образом изолирован от базы данных.
