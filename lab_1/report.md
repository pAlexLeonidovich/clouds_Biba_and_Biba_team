# Лабораторная работа №1 — nginx

## Цель работы
Настроить **nginx** в качестве единой точки входа (reverse proxy) и балансировщика нагрузки перед сервисом из Лабы 0, обеспечив работу по HTTPS, раздачу статики, виртуальные хосты, ограничение частоты запросов, базовую авторизацию и отказоустойчивость при падении одного из инстансов бэкенда.

---

## Что было настроено

1. **HTTPS и принудительный редирект с HTTP**
   - Сгенерирован самоподписанный SSL-сертификат (`steam.crt` и `steam.key`) с помощью `openssl`.
   - Настроено перенаправление всех запросов с порта `80` на `443` (`return 301 https://$host$request_uri;`).
2. **Разделение статики и API на одном хосте (`steam.local`)**
   - Статические файлы фронтенда (`index.html` и ресурсы) отдаются напрямую силами `nginx`.
   - Запросы на `/api/` проксируются на upstream бэкенда.
3. **Балансировка нагрузки (`upstream`) и отказоустойчивость**
   - Подняты 2 копии FastAPI-бэкенда на портах `8001` (`INSTANCE_ID=backend-1`) и `8002` (`INSTANCE_ID=backend-2`).
   - В `nginx` настроен `upstream backend_api` с параметрами `max_fails=1 fail_timeout=5s` и директивой `proxy_next_upstream error timeout http_502 http_503 http_504;`.
   - Каждый бэкенд возвращает свой идентификатор в заголовке `X-Backend-Server` и в теле `/api/health`.
4. **Псевдоним пути (`alias`)**
   - Путь `/docs/` настроен через `alias` на отдельную директорию `lab_0/docs/`.
5. **Виртуальные хосты**
   - В `hosts` прописаны домены `steam.local` и `second.local`.
   - Для `second.local` создан отдельный `server`-блок со своей статикой (`lab_0/second_site/`) без доступа к `/api/`, `/docs/` и `/admin`.
6. **Ограничение частоты запросов (`limit_req`)**
   - На уровне `http` объявлена зона `api_limit` (`rate=2r/s`), в `location /api/` применено ограничение `burst=3 nodelay` и `limit_req_status 429;`.
7. **Своя страница 404**
   - Настроена директива `error_page 404 /404.html;` с кастомной HTML-страницей `lab_0/frontend/404.html`.
8. **Базовая авторизация (`auth_basic`)**
   - Путь `/admin` закрыт через `auth_basic` и файл `.htpasswd` (пользователь `admin`, хеш `{SHA}`).

---

## Процесс настройки и запуска

### 1. Генерация SSL-сертификата и файла паролей `.htpasswd`
Самоподписанный сертификат создан командой `openssl req -x509 ...`, файл `.htpasswd` сгенерирован с SHA-1 хешем пароля.

> <img width="747" height="308" alt="image" src="https://github.com/user-attachments/assets/f356b02f-c8f0-491e-86de-4e2e13c4add6" />


### 2. Проверка конфигурации и запуск nginx
После настройки `C:\nginx\conf\nginx.conf` выполнена проверка синтаксиса (`nginx.exe -t`), запуск `nginx` и проверка 301-редиректа через `curl -I http://steam.local`.

> <img width="598" height="123" alt="image" src="https://github.com/user-attachments/assets/4bd51883-bc1c-4003-851f-af8d8ff15170" />

> <img width="305" height="268" alt="image" src="https://github.com/user-attachments/assets/f8b793ec-4ac2-4cdc-9fbe-d0f2fc57c82e" />


### 3. Запуск двух инстансов бэкенда
Запущены два процесса `uvicorn` на портах `8001` (`backend-1`) и `8002` (`backend-2`), оба успешно подключились к общей базе PostgreSQL.

> <img width="1174" height="372" alt="image" src="https://github.com/user-attachments/assets/4289c598-0f35-4bbe-98f7-5880cd52a666" />

> <img width="1166" height="1191" alt="image" src="https://github.com/user-attachments/assets/d735f5b1-6764-4f26-a12a-bc8319b46f2e" />


---

## Конфигурация `nginx.conf`

```nginx
worker_processes  1;

events {
    worker_connections  1024;
}

http {
    include       mime.types;
    default_type  application/octet-stream;
    sendfile      on;

    limit_req_zone $binary_remote_addr zone=api_limit:10m rate=2r/s;

    upstream backend_api {
        server 127.0.0.1:8001 max_fails=1 fail_timeout=5s;
        server 127.0.0.1:8002 max_fails=1 fail_timeout=5s;
    }

    server {
        listen 80;
        server_name steam.local second.local;
        return 301 https://$host$request_uri;
    }

    server {
        listen 443 ssl;
        server_name steam.local;

        ssl_certificate     ssl/steam.crt;
        ssl_certificate_key ssl/steam.key;

        # Своя страница 404
        error_page 404 /404.html;
        location = /404.html {
            root C:/Users/User/PycharmProjects/devOPS/lab_0/frontend;
            internal;
        }

        location /admin {
            auth_basic "Restricted Admin Area";
            auth_basic_user_file .htpasswd;
            root C:/Users/User/PycharmProjects/devOPS/lab_0/admin_root;
            index index.html;
        }

        location = /docs {
            return 301 https://$host/docs/;
        }
        location /docs/ {
            alias C:/Users/User/PycharmProjects/devOPS/lab_0/docs/;
            index index.html;
        }

        location /api/ {
            limit_req zone=api_limit burst=3 nodelay;
            limit_req_status 429;

            proxy_pass http://backend_api;
            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $scheme;

            proxy_next_upstream error timeout http_502 http_503 http_504;
        }

        location / {
            root C:/Users/User/PycharmProjects/devOPS/lab_0/frontend;
            index index.html;
            try_files $uri $uri/ =404;
        }
    }

    server {
        listen 443 ssl;
        server_name second.local;

        ssl_certificate     ssl/steam.crt;
        ssl_certificate_key ssl/steam.key;

        location / {
            root C:/Users/User/PycharmProjects/devOPS/lab_0/second_site;
            index index.html;
            try_files $uri $uri/ =404;
        }
    }
}

```

---

## Скрипт проверок `check.sh` и результаты

```bash
#!/bin/bash

echo "=== 1. Редирект HTTP (80) -> HTTPS (443) ==="
curl -I -s http://steam.local | head -n 6

echo -e "\n=== 2. Балансировка /api/health (чередование backend-1 и backend-2) ==="
for i in 1 2 3 4; do
  echo -n "Запрос $i: "
  curl -sk -D - https://steam.local/api/health -o /dev/null | grep -i "X-Backend-Server"
  sleep 1
done

echo -e "\n=== 3. Проверка alias (/docs/) ==="
curl -sk https://steam.local/docs/

echo -e "\n\n=== 4. Проверка /admin (без пароля -> 401, с паролем -> 200) ==="
echo -n "Без пароля: HTTP "
curl -sk -o /dev/null -w "%{http_code}\n" https://steam.local/admin
echo -n "С паролем (admin:secret123): HTTP "
curl -sk -u admin:secret123 -o /dev/null -w "%{http_code}\n" https://steam.local/admin/
curl -sk -u admin:secret123 https://steam.local/admin/

echo -e "\n\n=== 5. Флуд запросами на /api (limit_req -> 429) ==="
for i in {1..10}; do
  code=$(curl -sk -o /dev/null -w "%{http_code}" https://steam.local/api/comments)
  echo "Запрос $i -> HTTP $code"
done

echo -e "\n=== 6. Виртуальные хосты (чужой Host не отдает лишнего) ==="
echo -n "Запрос на second.local: "
curl -sk https://second.local/ | grep -o "<h1>.*</h1>"
echo -n "Попытка дернуть /api/comments с Host second.local: HTTP "
curl -sk -o /dev/null -w "%{http_code}\n" -H "Host: second.local" https://steam.local/api/comments

echo -e "\n=== 7. Кастомная страница 404 ==="
curl -sk -i https://steam.local/nonexistent_page | grep -E "HTTP/|404"
```

### Вывод скрипта проверок:

> <img width="1561" height="729" alt="image" src="https://github.com/user-attachments/assets/1f618187-18b0-4b99-812a-bc4222b2b587" />


```text
=== 1. Редирект HTTP (80) -> HTTPS (443) ===
HTTP/1.1 301 Moved Permanently
Server: nginx/1.30.8
Date: Tue, 08 Dec 2026 11:39:11 GMT
Content-Type: text/html
Content-Length: 169
Connection: keep-alive
Location: https://steam.local/


=== 2. Балансировка /api/health (чередование backend-1 и backend-2) ===
Запрос 1: x-backend-server: backend-2
Запрос 2: x-backend-server: backend-1
Запрос 3: x-backend-server: backend-2
Запрос 4: x-backend-server: backend-1

=== 3. Проверка alias (/docs/) ===
<!DOCTYPE html><html lang="ru"><meta charset="UTF-8"><body><h1>Docs via alias</h1></body></html>


=== 4. Проверка /admin (без пароля -> 401, с паролем -> 200) ===
Без пароля: HTTP 401
С паролем (admin:secret123): HTTP 200
<!DOCTYPE html><html lang="ru"><meta charset="UTF-8"><body><h1>Admin Panel - Access Granted!</h1></body></html>


=== 5. Флуд запросами на /api (limit_req -> 429) ===
Запрос 1 -> HTTP 200
Запрос 2 -> HTTP 200
Запрос 3 -> HTTP 200
Запрос 4 -> HTTP 200
Запрос 5 -> HTTP 429
Запрос 6 -> HTTP 200
Запрос 7 -> HTTP 429
Запрос 8 -> HTTP 429
Запрос 9 -> HTTP 429
Запрос 10 -> HTTP 429

=== 6. Виртуальные хосты (чужой Host не отдает лишнего) ===
Запрос на second.local: <h1>Second Virtual Host (second.local)</h1>
Попытка дернуть /api/comments с Host second.local: HTTP 404

=== 7. Кастомная страница 404 ===
HTTP/1.1 404 Not Found
<!DOCTYPE html><html lang="ru"><meta charset="UTF-8"><body style="background:#171a21;color:#fff;font-family:sans-serif;text-align:center;padding:50px;"><h1>404 - Страница не найдена (Custom 404)</h1></body></html>
```

---

## Проверка отказоустойчивости (падение одного из бэкендов)

Второй инстанс бэкенда (`backend-2`, порт `8002`) был остановлен сочетанием `Ctrl + C`. После этого выполнена серия запросов к `/api/health`:

```bash
for i in 1 2 3 4; do curl -sk -i https://steam.local/api/health | grep -E "HTTP/|x-backend-server|status"; done
```

### Результат:

> <img width="1333" height="449" alt="image" src="https://github.com/user-attachments/assets/7187a5ab-4a02-4bd7-98b5-8d74808282ee" />

```text
HTTP/1.1 200 OK
x-backend-server: backend-1
{"status":"ok","backend":"backend-1","db":"connected"}
HTTP/1.1 200 OK
x-backend-server: backend-1
{"status":"ok","backend":"backend-1","db":"connected"}
HTTP/1.1 200 OK
x-backend-server: backend-1
{"status":"ok","backend":"backend-1","db":"connected"}
HTTP/1.1 200 OK
x-backend-server: backend-1
{"status":"ok","backend":"backend-1","db":"connected"}
```

**Вывод:** При падении половины бэкенда (`backend-2`) `nginx` автоматически перенаправил весь трафик на оставшийся живой инстанс `backend-1` — сервис продолжил стабильно отвечать `200 OK` без потери доступности.
