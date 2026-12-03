# decoy-vps-setup

Автоматическая установка VPN-сервера с сайтом-«прикрытием» на Ubuntu/Debian.
Схема воспроизводит подход goVLESS Pro: один домен, один порт 443 — сайт-заглушка для всех, VLESS-прокси для своих.

## Что устанавливается

| Компонент | Роль |
|---|---|
| 3x-ui + Xray | VLESS+TLS на 443 (fallback → nginx:80) |
| nginx | Сайт-заглушка «Synology DSM-логин» на 80, POST /webapi/entry.cgi → 401, rate limit |
| acme.sh | Сертификат Let's Encrypt (HTTP-01) + cron-копирование для xray |
| nftables | Блок исходящего трафика к сетям VK/Max/OK ([AS_Network_List](https://github.com/C24Be/AS_Network_List)) с ежедневным обновлением |
| fail2ban | Джейл `3x-ipl` (IP Limit панели) + `nginx-login` (защита формы) |

## Установка

Требования: свежий VPS (Ubuntu 24.04/Debian 12), домен с A-записью на IP сервера, порты 80 и 443 свободны.

```bash
sudo bash install.sh dc.example.ru
```

Опционально можно передать учётные данные панели для проверки API:

```bash
PANEL_USER=admin PANEL_PASS=secret sudo -E bash install.sh dc.example.ru
```

После установки остаётся одна ручная операция — создать инбаунд в веб-панели 3x-ui
(VLESS / 443 / RAW / TLS с SNI домена и путями к `/etc/xray-certs/` / fallback dest 80).
Скрипт напечатает точную памятку по завершении.

## Проверка после установки

```bash
ss -tlnp | grep -E ':443|:80'          # xray на 443, nginx на 80
curl -sk https://dc.example.ru -o /dev/null -w "%{http_code}\n"     # 200
curl -sk -X POST https://dc.example.ru/login -d "u=a&p=b" -o /dev/null -w "%{http_code}\n"  # 401
fail2ban-client status nginx-login
nft list ruleset | grep blacklist_vk
```

## Откат

Все изменённые файлы сохраняются перед началом в `/root/backup-<дата>/`:

```bash
rm -f /etc/nginx/sites-enabled/webdav-decoy
rm -rf /etc/nginx && cp -r /root/backup-<дата>/nginx /etc/nginx
nginx -t && systemctl restart nginx
```

Инбаунд отключается через веб-панель; джейл `nginx-login` удаляется файлом
`/etc/fail2ban/jail.d/nginx-login.conf` + `systemctl restart fail2ban`.

## Принципы безопасности

- Пароль из формы заглушки никуда не сохраняется и не передаётся — nginx всегда отвечает `401`.
- Активное зондирование домена получает настоящий сайт с валидным сертификатом.
- Списки VK обновляются ежедневно из репозитория AS_Network_List; их поддержкой занимается автор проекта, используйте на свой риск.

## Структура

```
install.sh      — основной установщик (идемпотентен: повторный запуск не ломает)
```

## Авторы и лицензия

Схема портала основана на идеях [goVLESS](https://github.com/) и [3x-ui](https://github.com/MHSanaei/3x-ui).
MIT.
