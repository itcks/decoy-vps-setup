#!/bin/bash
# ============================================================
#  decoy-vps-setup — автоустановка сервера-«прикрытия»
#  Схема (как в goVLESS Pro):
#    * 3x-ui (VLESS+TLS) на порту 443, fallback -> nginx:80
#    * nginx отдаёт страницу-заглушку (Synology DSM-логин, всегда 401)
#    * сертификат acme.sh (HTTP-01) + автокопирование для xray
#    * nftables: блок исходящего трафика к VK/Max/OK (AS_Network_List)
#    * fail2ban: джейл 3x-ipl (от установщика 3x-ui) + nginx-login
#    * cron: обновление списков, продление/копирование серта
#  Использование:
#    sudo bash install.sh <домен>
#  Опционально, для авто-создания инбаунда через API 3x-ui:
#    PANEL_USER=... PANEL_PASS=... sudo -E bash install.sh <домен>
# ============================================================
set -u

DOMAIN="${1:-}"
PANEL_USER="${PANEL_USER:-}"
PANEL_PASS="${PANEL_PASS:-}"
WEB_ROOT="/var/www/webdav"
CERT_DIR="/etc/xray-certs"
LIST_DIR="/opt/as-network-list"
NGINX_CONF="/etc/nginx/sites-available/webdav-decoy"
BASE_RAW="https://raw.githubusercontent.com/C24Be/AS_Network_List/main/blacklists_nftables"

# ── Проверки ────────────────────────────────────────────────
if [ "$(id -u)" -ne 0 ]; then echo "Запускайте от root: sudo bash $0 <домен>"; exit 1; fi
if [ -z "$DOMAIN" ]; then echo "Использование: sudo bash $0 <домен>"; exit 1; fi
. /etc/os-release
if [ "${ID:-}" != "ubuntu" ] && [ "${ID_LIKE:-}" != "debian" ]; then
    echo "Предупреждение: скрипт тестирован на Ubuntu/Debian, продолжаем."
fi

echo "==> Домен: $DOMAIN"
echo "==> Сервер: $(curl -s https://api.ipify.org || echo '?')"
read -rp "Продолжить? [y/N]: " ok
[ "${ok:-n}" = "y" ] || exit 1

# ── Шаг 0. Бэкап текущего состояния ─────────────────────────
BK="/root/backup-$(date +%F-%H%M)"
mkdir -p "$BK"
cp -r /etc/nginx "$BK/nginx" 2>/dev/null
cp -r /etc/fail2ban "$BK/fail2ban" 2>/dev/null
ss -tlnp > "$BK/ports-before.txt" 2>/dev/null
echo "==> Бэкап: $BK"

# ── Шаг 1. Пакеты ───────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y nginx fail2ban cron wget curl socat tar nftables
systemctl enable --now nginx fail2ban nftables 2>/dev/null

# ── Шаг 2. 3x-ui (официальный установщик, fail2ban=yes) ─────
if ! command -v x-ui >/dev/null 2>&1; then
    echo "==> Установка 3x-ui..."
    printf 'y\n' | bash <(curl -Ls https://raw.githubusercontent.com/MHSanaei/3x-ui/master/install.sh) \
        || { echo "ОШИБКА: установка 3x-ui не удалась"; exit 1; }
else
    echo "==> 3x-ui уже установлен, пропускаю (джейл 3x-ipl проверяем отдельно)"
fi
# Гарантированно донастраиваем IP Limit, если инсталлятор не спросил fail2ban
if ! fail2ban-client status 3x-ipl >/dev/null 2>&1; then
    printf 'y\n' | x-ui install >/dev/null 2>&1 || true
fi

# ── Шаг 3. Сайт-заглушка ────────────────────────────────────
echo "==> Развёртывание сайта-заглушки..."
mkdir -p "$WEB_ROOT"
cat > "$WEB_ROOT/index.html" << 'HTMLEOF'
<!DOCTYPE html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="description" content="DiskStation provides a full-featured network attached storage (NAS) solution to help you manage, backup and share data among Windows, Mac and Linux easily.">
<title id="page-title">Synology DiskStation</title>
<style>
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body { height: 100%; }
body {
  font-family: Verdana, Arial, "Segoe UI", sans-serif;
  color: #414b55;
  overflow: hidden;
}
.wallpaper {
  position: fixed; inset: 0;
  background: url("/login_background.jpg") center/cover no-repeat, linear-gradient(135deg,#2f7bd4,#164a86);
}
.wallpaper::after {
  content: ""; position: absolute; inset: 0;
  background: rgba(34,38,42,.3);
}
.login-wrap {
  position: fixed; inset: 0; z-index: 1;
  display: flex; align-items: center; justify-content: flex-end;
  padding-right: 14vw;
}
.card { position: relative; width: 400px; min-height: 478px;
  background: #fff; border-radius: 6px;
  box-shadow: 0 10px 20px rgba(0,0,0,.2);
  padding: 0 40px 22px;
  display: none;
}
.card.active { display: block; }
.content-section { display: flex; flex-direction: column; min-height: 343px; }
.remain { display: flex; flex-direction: column; flex: 1 1 auto; justify-content: flex-end; }
.tab-label {
  display: block; height: 48px; line-height: 45px; padding: 0 8px;
  font-size: 13px; border-top: 3px solid #057feb;
  margin-bottom: 0; white-space: nowrap; overflow: hidden;
  text-overflow: ellipsis; width: 54px; box-sizing: content-box;
  color: rgba(0,0,0,0); cursor: default;
}
.field-title { font-size: 22px; font-weight: 700; color: #057feb; margin: 26px 0; }
.field-title.dark { font-size: 18px; color: #414b55; line-height: 28px; margin-bottom: 22px; }
.user-line { display: flex; align-items: center; gap: 10px; margin: 12px 0 22px; cursor: pointer; }
.user-line svg { flex-shrink: 0; }
.user-line span { font-size: 15px; color: #000; }
.textfield { position: relative; margin-bottom: 22px; }
.textfield input {
  width: 100%; border: 0; outline: 0; background: none;
  font-size: 15px; line-height: 24px; color: #000; padding: 12px 0 14px;
}
.textfield input::placeholder { color: rgba(65,75,85,.4); }
.textfield .border { position: absolute; bottom: 0; height: 1px; width: 100%; background: rgba(48,56,78,.1); }
.textfield .aborder { position: absolute; bottom: 0; height: 3px; width: 100%; background: #057feb; opacity: 0; transition: opacity .2s; }
.textfield:focus-within .aborder { opacity: 1; }
.checkbox { display: flex; align-items: center; gap: 8px; margin: 4px 0 0; font-size: 13px; color: rgba(65,75,85,.8); cursor: pointer; user-select: none; }
.checkbox .box {
  width: 20px; height: 20px; border: 2px solid #c6d4e0; border-radius: 3px;
  display: inline-flex; align-items: center; justify-content: center; background: #fff;
  transition: border-color .15s;
}
.checkbox input { display: none; }
.checkbox input:checked + .box { border-color: #057feb; background: #057feb; }
.checkbox input:checked + .box::after {
  content: ""; width: 10px; height: 5px; border: 2px solid #fff; border-top: 0; border-right: 0;
  transform: rotate(-45deg) translateY(-2px);
}
.msg {
  display: none; margin-top: 14px; padding: 8px 8px 8px 14px; border-radius: 2px;
  background: rgba(230,64,64,.1); color: #e64040; font-size: 13px; line-height: 20px;
}
.msg.show { display: block; }
.go {
  position: absolute; width: 72px; height: 72px; border-radius: 50%;
  background: #057feb; border: none; cursor: pointer; z-index: 2;
  box-shadow: 0 5px 14px rgba(5,127,235,.34);
  display: flex; align-items: center; justify-content: center;
}
.go:hover { background: #0075db; }
.go:disabled { opacity: .6; cursor: default; }
.fieldrow { position: relative; }
.fieldrow .go { right: -6px; top: 50%; transform: translateY(-50%); }
.back { display: none; }
.foot-link { margin-top: 24px; text-align: center; }
.foot-link a { font-size: 13px; color: rgba(65,75,85,.6); text-decoration: underline; cursor: pointer; }
@media (max-width: 800px) {
  .login-wrap { padding: 0 16px; justify-content: center; }
  .fieldrow .go { right: 0; }
}
</style>
</head>
<body role="application">
<div class="wallpaper"></div>
<div class="login-wrap">
  <div class="card step1 active" id="step1">
    <div class="tab-label" id="tab1"></div>
    <div class="content-section">
      <div class="field-title">Войти</div>
      <div class="fieldrow">
        <div class="textfield">
          <input type="text" id="u" name="username" placeholder="Имя пользователя" autocomplete="username">
          <div class="aborder"></div><div class="border"></div>
        </div>
        <button class="go" type="button" id="go1" aria-label="Продолжить">
          <svg width="38" height="22" viewBox="0 0 38 22"><path d="M2 11h30M25 4l8 7-8 7" stroke="#fff" stroke-width="3" fill="none" stroke-linecap="round" stroke-linejoin="round"/></svg>
        </button>
      </div>
    </div>
  </div>
  <div class="card step2" id="step2">
    <div class="tab-label" id="tab2"></div>
    <div class="content-section">
      <div class="user-line" id="back" role="button" tabindex="0">
        <svg width="34" height="34" viewBox="0 0 34 34"><circle cx="17" cy="17" r="16" fill="none" stroke="#057feb" stroke-width="2"/><circle cx="17" cy="13" r="5" fill="#057feb"/><path d="M7 28c2-5 6-7 10-7s8 2 10 7" stroke="#057feb" stroke-width="2.5" fill="none" stroke-linecap="round"/></svg>
        <span id="who"></span>
      </div>
      <div class="field-title dark">Введите пароль</div>
      <div class="fieldrow">
        <div class="textfield">
          <input type="password" id="p" name="password" placeholder="Пароль" autocomplete="current-password">
          <div class="aborder"></div><div class="border"></div>
        </div>
        <button class="go" type="button" id="go2" aria-label="Войти">
          <svg width="38" height="22" viewBox="0 0 38 22"><path d="M2 11h30M25 4l8 7-8 7" stroke="#fff" stroke-width="3" fill="none" stroke-linecap="round" stroke-linejoin="round"/></svg>
        </button>
      </div>
      <label class="checkbox"><input type="checkbox" id="stay"><span class="box"></span>Не выходить</label>
      <div class="remain">
        <div class="msg" id="err">Неверное имя пользователя или пароль.</div>
        <div class="foot-link"><a href="https://sy.to/resetadminpwd" target="_blank" rel="noopener">Забыли свой пароль?</a></div>
      </div>
    </div>
  </div>
</div>
<script>
const host = location.hostname;
document.title = host + ' - Synology DiskStation';
document.getElementById('tab1').textContent = host;
document.getElementById('tab2').textContent = host;
const s1 = document.getElementById('step1'), s2 = document.getElementById('step2');
const u = document.getElementById('u'), p = document.getElementById('p');
const err = document.getElementById('err');
document.getElementById('go1').addEventListener('click', () => {
  if (!u.value.trim()) { u.focus(); return; }
  document.getElementById('who').textContent = u.value.trim();
  s1.classList.remove('active'); s2.classList.add('active'); p.focus();
});
document.getElementById('back').addEventListener('click', () => {
  s2.classList.remove('active'); s1.classList.add('active'); u.focus();
});
async function tryLogin() {
  const btn = document.getElementById('go2');
  btn.disabled = true;
  err.classList.remove('show');
  const params = new URLSearchParams({
    api: 'SYNO.API.Auth', version: '6', method: 'login',
    account: document.getElementById('who').textContent,
    passwd: p.value, session: 'FileStation', format: 'sid'
  });
  const wait = new Promise(r => setTimeout(r, 500 + Math.random() * 700));
  try {
    await Promise.all([
      fetch('/webapi/entry.cgi', {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: params.toString(), cache: 'no-store'
      }),
      wait
    ]);
  } catch (_) {}
  err.classList.add('show');
  btn.disabled = false; p.value = '';
}
p.addEventListener('keydown', e => { if (e.key === 'Enter') tryLogin(); });
document.getElementById('go2').addEventListener('click', tryLogin);
</script>
</body>
</html>
HTMLEOF
chmod 644 "$WEB_ROOT"/*
# Имя на странице-заглушке: спрашиваем, по умолчанию — домен
LOGIN_NAME="${LOGIN_NAME:-}"
if [ -z "$LOGIN_NAME" ]; then
    read -rp "Имя на странице входа (Enter — использовать домен $DOMAIN): " LOGIN_NAME
    LOGIN_NAME="${LOGIN_NAME:-$DOMAIN}"
fi
sed -i "s|const host = location.hostname;|const host = \"$LOGIN_NAME\";|" "$WEB_ROOT/index.html"
echo "==> Имя на странице: $LOGIN_NAME"
# Фон-обои для страницы-заглушки: случайный из набора (репозиторий assets/wallpapers)
WP_ASSETS="https://raw.githubusercontent.com/itcks/decoy-vps-setup/main/assets/wallpapers"
WP_LIST="wp_1015 wp_1016 wp_1018 wp_1019 wp_1036 wp_1039 wp_1043 wp_1044 wp_1050 wp_1057 wp_1060 wp_1069"
WP_PICK=$(printf '%s\n' $WP_LIST | shuf -n1 2>/dev/null || printf '%s\n' $WP_LIST | head -1)
if wget -q "$WP_ASSETS/$WP_PICK.jpg" -O "$WEB_ROOT/login_background.jpg" 2>/dev/null && [ -s "$WEB_ROOT/login_background.jpg" ]; then
    echo "==> Обои страницы: $WP_PICK"
else
    # фолбэк: фото с вашего NAS
    wget -q "https://raw.githubusercontent.com/itcks/decoy-vps-setup/main/assets/login_background.jpg" \
        -O "$WEB_ROOT/login_background.jpg" 2>/dev/null \
        || echo "Предупреждение: обои не скачались, страница использует градиент-фолбэк"
fi

# ── Шаг 4. Конфиг nginx (порт 80 + rate limit) ──────────────
cat > "$NGINX_CONF" << NGEOF
limit_req_zone \$binary_remote_addr zone=loginlimit:10m rate=10r/m;

server {
    listen 80;
    server_name ${DOMAIN};

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/html;
        allow all;
    }

    root ${WEB_ROOT};
    index index.html;

    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "DENY" always;
    add_header Referrer-Policy "no-referrer" always;

    # Форма DSM отправляет авторизацию сюда — как на настоящей Synology
    location = /webapi/entry.cgi {
        limit_req zone=loginlimit burst=5 nodelay;
        if (\$request_method = POST) { return 401; }
        return 404;
    }

    # Совместимость со старой формой
    location = /login {
        limit_req zone=loginlimit burst=5 nodelay;
        if (\$request_method = POST) { return 401; }
        return 404;
    }

    location = /robots.txt {
        return 200 "User-agent: *\nDisallow: /\n";
    }

    location / {
        try_files \$uri \$uri/ =404;
    }

    location ~ /\. { deny all; }
}
NGEOF
ln -sf "$NGINX_CONF" /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default
nginx -t && systemctl restart nginx \
    || { echo "ОШИБКА: nginx не стартует — конфиг в $NGINX_CONF"; exit 1; }

# ── Шаг 5. Сертификат acme.sh (HTTP-01) ─────────────────────
CERT_HOME="/root/.acme.sh"
ECC_DIR="$CERT_HOME/${DOMAIN}_ecc"
if [ ! -f "$ECC_DIR/fullchain.cer" ]; then
    echo "==> Выпуск сертификата через acme.sh..."
    [ -f "$CERT_HOME/acme.sh" ] || curl -s https://get.acme.sh | sh -s -- email=admin@${DOMAIN}
    "$CERT_HOME/acme.sh" --issue -d "$DOMAIN" -w /var/www/html --keylength ec-256 \
        || { echo "ОШИБКА: выпуск сертификата не удался (проверьте DNS A-запись)"; exit 1; }
fi
mkdir -p "$CERT_DIR"
cp "$ECC_DIR/fullchain.cer" "$ECC_DIR/${DOMAIN}.key" "$CERT_DIR/" 2>/dev/null \
    || cp "$ECC_DIR/fullchain.cer" "$ECC_DIR/$DOMAIN.key" "$CERT_DIR/"
chmod 644 "$CERT_DIR"/*

# cron: копирование серта + рестарт x-ui (каждый цикл обновления acme)
( crontab -l 2>/dev/null | grep -v "xray-certs" ;
  echo "30 0,6,12,18 * * * cp $ECC_DIR/fullchain.cer $ECC_DIR/${DOMAIN}.key $CERT_DIR/ && systemctl restart x-ui" ) | crontab -

# ── Шаг 6. nftables: блок VK/Max/OK (AS_Network_List) ───────
echo "==> Загрузка nftables-списков VK..."
mkdir -p "$LIST_DIR"
cd "$LIST_DIR" || exit 1
for f in blacklist-vk.nft blacklist-vk-v4.nft blacklist-vk-v6.nft; do
    wget -q "$BASE_RAW/$f" -O "$f" || { echo "ОШИБКА: не скачался $f"; exit 1; }
    nft -f "$f" || { echo "ОШИБКА: не загрузился $f"; exit 1; }
done
# цепочка output: создать, только если её ещё нет
nft list tables | grep -q "table inet filter" \
  && nft list chain inet filter output >/dev/null 2>&1 \
  || nft add chain inet filter output '{ type filter hook output priority 0; policy accept; }'
nft add rule inet filter output ip daddr @blacklist_vk_v4 counter reject 2>/dev/null
nft add rule inet filter output ip6 daddr @blacklist_vk_v6 counter reject 2>/dev/null
nft list ruleset > /etc/nftables.conf
systemctl enable nftables >/dev/null 2>&1

# cron: ежедневное обновление списков
( crontab -l 2>/dev/null | grep -v "as-network-list" ;
  echo "0 6 * * * $LIST_DIR/update.sh" ) | crontab -
cat > "$LIST_DIR/update.sh" << UPEOF
#!/bin/bash
cd $LIST_DIR
BASE="$BASE_RAW"
{
wget -q "\$BASE/blacklist-vk.nft" -O blacklist-vk.nft &&
wget -q "\$BASE/blacklist-vk-v4.nft" -O blacklist-vk-v4.nft &&
wget -q "\$BASE/blacklist-vk-v6.nft" -O blacklist-vk-v6.nft &&
nft -f blacklist-vk.nft && nft -f blacklist-vk-v4.nft && nft -f blacklist-vk-v6.nft
} && echo "\$(date '+%F %T') OK" >> /var/log/as-network-list.log \\
  || echo "\$(date '+%F %T') FAILED" >> /var/log/as-network-list.log
UPEOF
chmod +x "$LIST_DIR/update.sh"
"$LIST_DIR/update.sh"

# ── Шаг 7. fail2ban: джейл против перебора формы ────────────
cat > /etc/fail2ban/jail.d/nginx-login.conf << F2BEOF
[nginx-login]
enabled = true
port = http,https
filter = nginx-login
logpath = /var/log/nginx/access.log
maxretry = 10
findtime = 60
bantime = 3600
F2BEOF
cat > /etc/fail2ban/filter.d/nginx-login.conf << F2BFILTER
[Definition]
failregex = ^<HOST> .* "(POST /login|POST /webapi/entry\.cgi) .* 401
ignoreregex =
F2BFILTER
systemctl restart fail2ban

# ── Шаг 8. Инбаунд через API 3x-ui (опционально) ────────────
create_inbound_api() {
    local cookie=$(mktemp)
    local login=$(curl -sk -c "$cookie" -X POST "https://127.0.0.1:$(x-ui settings 2>/dev/null | grep -oP '(?<=port: )\d+' | head -1 || echo 2053)/login" \
        -d "username=$PANEL_USER&password=$PANEL_PASS" 2>/dev/null)
    echo "$login" | grep -q '"success":true' || { echo "API: не удалось войти — создайте инбаунд вручную"; rm -f "$cookie"; return 1; }
    echo "API: вход выполнен, создание инбаунда не автоматизировано в этой версии — создайте вручную:"
    echo "  VLESS / 443 / tcp / TLS(SNI=$DOMAIN, /etc/xray-certs/) / fallback dest=80"
    rm -f "$cookie"
}
if [ -n "$PANEL_USER" ] && [ -n "$PANEL_PASS" ]; then
    create_inbound_api
fi

# ── Итог ────────────────────────────────────────────────────
echo ""
echo "════════ Установка завершена ════════"
echo "Сайт-заглушка : https://$DOMAIN (nginx:80, fallback)"
echo "Сертификат    : $ECC_DIR -> $CERT_DIR (cron-копирование настроено)"
echo "Блок VK/OK/Max: nftables output + cron-обновление (update.sh)"
echo "fail2ban      : джейлы 3x-ipl и nginx-login"
echo ""
echo "ОСТАЛОСЬ ВРУЧНУЮ (панель 3x-ui):"
echo "  1. Inbounds -> Add Inbound: VLESS, порт 443, transport tcp"
echo "  2. Поток -> RAW, Безопасность -> TLS: SNI=$DOMAIN,"
echo "     сертификат: /etc/xray-certs/fullchain.cer + $CERT_DIR/${DOMAIN}.key,"
echo "     ALPN: http/1.1 (только!), rejectUnknownSni = вкл"
echo "  3. Fallbacks (вкладка Протокол): dest = 80, path пусто"
echo "  4. Проверка: curl -sk https://$DOMAIN -w '%{http_code}'  (ожидается 200)"
echo "Бэкап для отката: $BK"
