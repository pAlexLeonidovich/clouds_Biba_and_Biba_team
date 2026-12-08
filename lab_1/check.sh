#!/bin/bash

echo "=== 1. Редирект HTTP (80) -> HTTPS (443) ==="
curl -I -s http://steam.local | head -n 9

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