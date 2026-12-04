#!/usr/bin/env bash
# Demo de los controles de seguridad de la API contra un entorno LOCAL.
# Por cada control: el riesgo que mitiga, un caso válido que el sistema acepta, los intentos
# que debe rechazar o detectar, y sus limitaciones. En la consola de la API se ven los registros.
# Lo que no se puede demostrar en local se verifica con demo/evidencia.sh.
#
# Uso:
#   API=http://127.0.0.1:3000 DEMO_ADMIN_EMAIL=... DEMO_ADMIN_PASSWORD=... demo/seguridad.sh
#   PAUSA=1 demo/seguridad.sh   # espera Enter entre secciones, para presentarlo en vivo
#
# Requiere curl, jq, docker (base de datos local de docker-compose) y gitleaks.
# Nunca se debe apuntar a producción: crea cuentas, bloquea una y cambia estados.

set -uo pipefail

API=${API:-http://127.0.0.1:3000}
DB_CONTAINER=${DB_CONTAINER:-baja-valle-db}
APP_DB_PASSWORD=${APP_DB_PASSWORD:-app_local}
PAUSA=${PAUSA:-0}

case "$API" in
  http://127.0.0.1* | http://localhost*) ;;
  *) echo "Este demo solo corre contra una API local (API=$API)"; exit 1 ;;
esac
: "${DEMO_ADMIN_EMAIL:?Define DEMO_ADMIN_EMAIL con un admin local}"
: "${DEMO_ADMIN_PASSWORD:?Define DEMO_ADMIN_PASSWORD}"

B=$'\033[1m'; D=$'\033[2m'; R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; N=$'\033[0m'
PASS=0; FAIL=0
RUN=$(date +%s)
CLIENT_EMAIL="cliente.demo.$RUN@example.com"
CLIENT_PASSWORD="Viñedo-$RUN-seguro" # gitleaks:allow (cuenta de prueba local)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# seccion TÍTULO MECANISMO RIESGO
seccion() {
  echo
  echo "${B}${C}━━━ $1 ━━━${N}"
  echo "  ${B}Mecanismo:${N} $2"
  echo "  ${B}Riesgo que mitiga:${N} $3"
  if [ "$PAUSA" = "1" ]; then read -r -p "${D}(Enter para continuar)${N} " _; fi
}

valido() { echo; echo "${G}▶ Caso válido: $1${N}"; }
ataque() { echo; echo "${Y}▶ Intento sospechoso: $1${N}"; }
limitacion() { echo; echo "  ${R}Limitación:${N} $1"; }
consola() { echo "  ${D}En la consola de la API: $1${N}"; }

# req IP MÉTODO RUTA [JSON] [TOKEN]: deja el código en $CODE y el cuerpo en $BODY.
# Cada IP simulada (X-Forwarded-For) representa un cliente distinto para el rate limit.
req() {
  local ip=$1 method=$2 path=$3 data=${4:-} token=${5:-}
  local args=(-s -o "$TMP/body" -w '%{http_code}' -X "$method" -H "X-Forwarded-For: $ip")
  [ -n "$data" ] && args+=(-H 'Content-Type: application/json' --data-binary "$data")
  [ -n "$token" ] && args+=(-H "Authorization: Bearer $token")
  CODE=$(curl "${args[@]}" "$API$path")
  BODY=$(cat "$TMP/body")
}

mensaje() { jq -r '(.message | if type == "array" then join("; ") else . end) // empty' <<<"$BODY" 2>/dev/null; }

espera() {
  local esperado=$1 desc=$2
  if [ "$CODE" = "$esperado" ]; then
    PASS=$((PASS + 1)); echo "  ${G}✔${N} $desc → ${B}$CODE${N} ${D}$(mensaje)${N}"
  else
    FAIL=$((FAIL + 1)); echo "  ${R}✘${N} $desc → $CODE (se esperaba $esperado) ${D}$(mensaje)${N}"
  fi
}

verifica() {
  local ok=$1 desc=$2
  if [ "$ok" = "1" ]; then PASS=$((PASS + 1)); echo "  ${G}✔${N} $desc"; else FAIL=$((FAIL + 1)); echo "  ${R}✘${N} $desc"; fi
}

sql() { docker exec "$DB_CONTAINER" psql -U postgres -d baja_valle -tA -c "$1"; }
sql_app() { docker exec -e PGPASSWORD="$APP_DB_PASSWORD" "$DB_CONTAINER" psql -h 127.0.0.1 -U baja_valle_app -d baja_valle -tA -c "$1" 2>&1 | head -1; }

login() {
  req "$1" POST /auth/login "{\"email\":\"$2\",\"password\":\"$3\"}"
  jq -r '.accessToken // empty' <<<"$BODY"
}

echo "${B}Demo de seguridad de Baja Valle API${N} ${D}($API)${N}"
req 198.51.100.1 GET /
[ "$CODE" = "200" ] || { echo "${R}La API no responde en $API${N}"; exit 1; }

# ─────────────────────────────────────────────────────────────────────────────
seccion "C15 · Configuración segura de la API" \
  "Helmet (headers de seguridad), CORS con lista de orígenes y Swagger apagado en producción." \
  "Clickjacking, interpretación incorrecta del contenido y reconocimiento de la API por un atacante."

valido "un cliente consulta el catálogo y recibe los headers de seguridad"
HEADERS=$(curl -s -D - -o /dev/null "$API/categories")
verifica "$(grep -q ' 200' <<<"$(head -1 <<<"$HEADERS")" && echo 1 || echo 0)" "GET /categories → 200"
for h in content-security-policy x-frame-options x-content-type-options referrer-policy strict-transport-security; do
  verifica "$(grep -qi "^$h:" <<<"$HEADERS" && echo 1 || echo 0)" "header $h presente"
done
ataque "reconocimiento: buscar el framework y la documentación"
verifica "$(grep -qi '^x-powered-by:' <<<"$HEADERS" && echo 0 || echo 1)" "no se envía x-powered-by (no se revela que es Express)"
req 198.51.100.2 GET /docs
espera 404 "GET /docs (Swagger apagado)"
limitacion "CORS solo protege navegadores; las apps y los scripts no lo respetan, por eso la autorización real está en el servidor (C8)."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C2 · Validación de entradas y límite de tamaño" \
  "ValidationPipe global con DTOs: rechaza campos desconocidos, tipos y longitudes inválidas, y cuerpos de más de 100 KB." \
  "Inyección, asignación masiva de propiedades (por ejemplo, darse el rol ADMIN) y consumo excesivo de recursos."

valido "un mensaje de contacto bien formado"
req 198.51.100.3 POST /contact-requests "{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"message\":\"¿Tienen barricas de roble francés?\"}"
espera 201 "POST /contact-requests válido"
consola "[ContactRequestsService] No se pudo enviar el correo ... (en local el correo está apagado; el mensaje sí se guarda)"

ataque "asignación masiva: registrarse mandando role: \"ADMIN\""
req 198.51.100.4 POST /auth/register "{\"firstName\":\"Mal\",\"lastName\":\"Actor\",\"email\":\"admin.falso.$RUN@example.com\",\"password\":\"Contrasena-larga-$RUN\",\"role\":\"ADMIN\"}"
espera 400 "registro con role ADMIN"
consola "[HTTP] POST /auth/register - 400 ... property role should not exist"

ataque "cuerpo de 150 KB para consumir memoria"
head -c 153600 /dev/zero | tr '\0' 'a' | sed 's/.*/{"message":"&"}/' >"$TMP/grande.json"
CODE=$(curl -s -o "$TMP/body" -w '%{http_code}' -H 'Content-Type: application/json' -H 'X-Forwarded-For: 198.51.100.5' --data-binary @"$TMP/grande.json" "$API/contact-requests"); BODY=$(cat "$TMP/body")
espera 413 "cuerpo mayor a 100 KB"

ataque "cotización con 51 productos y con cantidad fuera de rango"
ITEMS=$(jq -cn '[range(51) | {productId: "1", quantity: 1}]')
req 198.51.100.6 POST /quotes "{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"location\":\"Ensenada\",\"items\":$ITEMS}"
espera 400 "51 artículos (máximo 50)"
req 198.51.100.6 POST /quotes "{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"location\":\"Ensenada\",\"items\":[{\"productId\":\"1\",\"quantity\":5000}]}"
espera 400 "cantidad 5000 (máximo 1000)"
limitacion "la validación cubre forma y tamaño; las reglas de negocio (por ejemplo, que el producto exista) se revisan en cada servicio."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C1 · Consultas parametrizadas" \
  "Prisma parametriza todas las consultas, ESLint prohíbe \$queryRawUnsafe y los ids se validan como números." \
  "Inyección SQL para leer, modificar o borrar la base de datos."

PID=$(curl -s "$API/products" | jq -r '.[0].id')
valido "consultar un producto por su id"
req 198.51.100.7 GET "/products/$PID"
espera 200 "GET /products/$PID"
ataque "inyección SQL clásica en el login y en el id"
req 198.51.100.7 POST /auth/login "{\"email\":\"' OR '1'='1' --\",\"password\":\"x\"}"
espera 400 "login con email = ' OR '1'='1' --"
req 198.51.100.7 GET "/products/1%20OR%201=1"
espera 400 "GET /products/1 OR 1=1"
req 198.51.100.7 GET "/products/1;DROP%20TABLE%20products"
espera 400 "GET /products/1;DROP TABLE products"
TOTAL=$(sql 'select count(*) from products')
verifica "$( [ "$TOTAL" -gt 0 ] && echo 1 || echo 0)" "la tabla products sigue intacta ($TOTAL productos)"
limitacion "no hay WAF delante de la API; la defensa depende de Prisma, la validación y el mínimo privilegio de la base (C20)."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C4 · Almacenamiento seguro de contraseñas" \
  "Mínimo 10 caracteres, lista de 2,311 contraseñas comunes y hash argon2id (19 MiB, 2 iteraciones) con sal aleatoria." \
  "Robo de credenciales si se filtra la base de datos y cuentas con contraseñas fáciles de adivinar."

valido "registro con una contraseña robusta"
req 198.51.100.8 POST /auth/register "{\"firstName\":\"Lucía\",\"lastName\":\"Hernández\",\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
espera 201 "registro aceptado"
CLIENT_ID=$(jq -r '.user.id' <<<"$BODY")
HASH=$(sql "select \"passwordHash\" from users where id = '$CLIENT_ID'")
echo "  ${D}passwordHash en la base: ${HASH:0:60}…${N}"
verifica "$( [[ $HASH == \$argon2id\$* ]] && echo 1 || echo 0)" "la contraseña se guarda como hash argon2id, nunca en texto plano"
ataque "registrarse con contraseñas débiles"
req 198.51.100.8 POST /auth/register "{\"firstName\":\"Ana\",\"lastName\":\"Débil\",\"email\":\"debil.$RUN@example.com\",\"password\":\"12345\"}"
espera 400 "contraseña de 5 caracteres"
req 198.51.100.9 POST /auth/register "{\"firstName\":\"Ana\",\"lastName\":\"Débil\",\"email\":\"debil.$RUN@example.com\",\"password\":\"password123\"}"
espera 400 "contraseña común (password123)"
limitacion "no hay segundo factor (MFA) ni consulta a bases de contraseñas filtradas; la lista de comunes es local."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C5 · Protección del inicio de sesión" \
  "Mismo mensaje exista o no el correo, hash de relleno, contador de intentos y bloqueo de 15 minutos tras 5 fallos." \
  "Fuerza bruta, credential stuffing y enumeración de usuarios."

valido "la dueña de la cuenta inicia sesión"
req 198.51.100.10 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
espera 200 "login con la contraseña correcta"
ataque "enumeración de usuarios: correo inexistente contra contraseña incorrecta"
req 198.51.100.11 POST /auth/login "{\"email\":\"no.existe.$RUN@example.com\",\"password\":\"Cualquier-cosa-1\"}"
NOEXISTE="$CODE $(mensaje)"
req 198.51.100.12 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"Incorrecta-000\"}"
EXISTE="$CODE $(mensaje)"
echo "  ${D}correo inexistente → $NOEXISTE${N}"
echo "  ${D}contraseña incorrecta → $EXISTE${N}"
verifica "$( [ "$NOEXISTE" = "$EXISTE" ] && echo 1 || echo 0)" "la respuesta es idéntica: no se puede saber qué correos existen"
ataque "fuerza bruta distribuida: 4 intentos más, cada uno desde otra IP (el rate limit por IP no lo frena)"
for i in 1 2 3 4; do
  req "203.0.113.$i" POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"Incorrecta-00$i\"}"
  espera 401 "intento $((i + 1)) desde 203.0.113.$i"
done
consola "[Auth] Login fallido (n/5) ... y [Auth] Cuenta bloqueada por 5 intentos fallidos"
ataque "el atacante por fin acierta la contraseña"
req 203.0.113.9 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
espera 401 "contraseña correcta con la cuenta bloqueada"
consola "[Auth] Login sobre cuenta bloqueada: usuario $CLIENT_ID"
LOCK=$(sql "select \"lockedUntil\" > now() from users where id = '$CLIENT_ID'")
verifica "$( [ "$LOCK" = "t" ] && echo 1 || echo 0)" "lockedUntil quedó 15 minutos en el futuro"
sql "update users set \"lockedUntil\" = null, \"failedLoginAttempts\" = 0 where id = '$CLIENT_ID'" >/dev/null
echo "  ${D}(el demo desbloquea la cuenta en la base para continuar)${N}"
limitacion "un atacante puede bloquear a propósito la cuenta de otra persona por 15 minutos; no hay CAPTCHA ni MFA."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C3 · Rate limiting" \
  "Login y registro: 5 por minuto; formularios: 3 por minuto y 20 por día; global: 100 por minuto. Responde 429 con Retry-After y lo registra." \
  "Denegación de servicio, fuerza bruta desde una sola IP y spam al buzón de la empresa."

ataque "ráfaga de 7 logins desde la misma IP: los primeros 5 se procesan, el resto se bloquea"
for i in 1 2 3 4 5 6 7; do
  req 192.0.2.77 POST /auth/login "{\"email\":\"rafaga.$RUN@example.com\",\"password\":\"Incorrecta-00$i\"}"
  if [ "$i" -le 5 ]; then espera 401 "intento $i (procesado: credenciales inválidas)"; else espera 429 "intento $i (bloqueado)"; fi
done
RETRY=$(curl -s -D - -o /dev/null -H 'X-Forwarded-For: 192.0.2.77' -H 'Content-Type: application/json' -d '{"email":"x@example.com","password":"y"}' "$API/auth/login" | grep -i '^retry-after:' | tr -d '\r')
verifica "$( [ -n "$RETRY" ] && echo 1 || echo 0)" "la respuesta indica cuándo reintentar (${RETRY:-sin Retry-After})"
consola "[RateLimit] 429 POST /auth/login tracker=ip:192.0.2.77 limit=5/60s retryAfter=..."
valido "otro cliente, desde otra IP, no se ve afectado"
req 192.0.2.78 GET /categories
espera 200 "GET /categories desde 192.0.2.78"
limitacion "los contadores viven en memoria: valen con una sola réplica y se reinician si la API se reinicia."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C6 · Gestión de sesiones" \
  "JWT de 15 minutos firmado, refresh token opaco guardado como hash que rota en cada uso, y validación de la sesión en cada petición." \
  "Robo, falsificación o reutilización de tokens de sesión."

valido "una sesión legítima accede a su perfil y renueva su token"
req 198.51.100.13 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
ACCESS=$(jq -r .accessToken <<<"$BODY"); REFRESH1=$(jq -r .refreshToken <<<"$BODY")
req 198.51.100.13 GET /users/me "" "$ACCESS"
espera 200 "GET /users/me con el token correcto"
ataque "token alterado: firma modificada y rol cambiado a ADMIN"
req 198.51.100.13 GET /users/me "" "${ACCESS%?}x"
espera 401 "JWT con la firma modificada"
PAYLOAD=$(cut -d. -f2 <<<"$ACCESS" | tr '_-' '/+'); PAYLOAD=$(echo "$PAYLOAD$(printf '%*s' $(( (4 - ${#PAYLOAD} % 4) % 4 )) '' | tr ' ' '=')" | base64 -d 2>/dev/null)
FORJADO=$(jq -c '.role = "ADMIN"' <<<"$PAYLOAD" | base64 | tr -d '=\n' | tr '/+' '_-')
req 198.51.100.13 GET /admin/stats "" "$(cut -d. -f1 <<<"$ACCESS").$FORJADO.$(cut -d. -f3 <<<"$ACCESS")"
espera 401 "JWT con role ADMIN agregado a mano"
ataque "robo del refresh token: la víctima lo usa y después el atacante reutiliza el viejo"
req 198.51.100.13 POST /auth/refresh "{\"refreshToken\":\"$REFRESH1\"}"
espera 200 "la víctima renueva su sesión (el token rota)"
REFRESH2=$(jq -r .refreshToken <<<"$BODY")
echo "  ${D}esperando 11 s (margen de gracia para renovaciones simultáneas)…${N}"; sleep 11
req 203.0.113.50 POST /auth/refresh "{\"refreshToken\":\"$REFRESH1\"}"
espera 401 "el atacante reutiliza el refresh token viejo"
consola "[Auth] Reutilización de refresh token: familia ... revocada"
req 198.51.100.13 POST /auth/refresh "{\"refreshToken\":\"$REFRESH2\"}"
espera 401 "el token nuevo también quedó revocado: toda la familia cae"
ataque "usar un token después de cerrar sesión"
ACCESS=$(login 198.51.100.14 "$CLIENT_EMAIL" "$CLIENT_PASSWORD")
req 198.51.100.14 POST /auth/logout "" "$ACCESS"; espera 204 "logout"
req 198.51.100.14 GET /users/me "" "$ACCESS"; espera 401 "el mismo token después del logout"
limitacion "si roban el refresh token y la víctima no vuelve a usarlo, el atacante lo usa hasta que expire (7 días) o se cierre sesión en todos los dispositivos."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C8 · Control de acceso por roles" \
  "Guard global que niega por defecto, RolesGuard en rutas de administrador con el rol leído de la base en cada petición, y /users/me que toma el id del token." \
  "Acceso no autorizado, escalamiento de privilegios e IDOR (ver datos de otro usuario)."

ADMIN_TOKEN=$(login 198.51.100.15 "$DEMO_ADMIN_EMAIL" "$DEMO_ADMIN_PASSWORD")
[ -n "$ADMIN_TOKEN" ] || { echo "  ${R}No se pudo iniciar sesión con DEMO_ADMIN_EMAIL${N}"; exit 1; }
CLIENT_TOKEN=$(login 198.51.100.16 "$CLIENT_EMAIL" "$CLIENT_PASSWORD")
valido "el ADMIN accede a las rutas de administración"
req 198.51.100.15 GET /admin/stats "" "$ADMIN_TOKEN"; espera 200 "ADMIN → GET /admin/stats"
req 198.51.100.15 GET "/admin/users?pageSize=5" "" "$ADMIN_TOKEN"; espera 200 "ADMIN → GET /admin/users"
ataque "los mismos recursos sin sesión y con una sesión de CLIENT"
req 198.51.100.17 GET /admin/stats; espera 401 "sin sesión → GET /admin/stats"
req 198.51.100.16 GET /admin/stats "" "$CLIENT_TOKEN"; espera 403 "CLIENT → GET /admin/stats"
req 198.51.100.16 GET "/admin/users?pageSize=5" "" "$CLIENT_TOKEN"; espera 403 "CLIENT → GET /admin/users"
req 198.51.100.16 PATCH "/admin/users/$CLIENT_ID/role" '{"role":"ADMIN"}' "$CLIENT_TOKEN"; espera 403 "CLIENT intenta hacerse ADMIN"
req 198.51.100.16 DELETE "/products/$PID" "" "$CLIENT_TOKEN"; espera 403 "CLIENT intenta borrar un producto"
ataque "IDOR: el CLIENT pide el perfil de otro usuario por parámetro"
req 198.51.100.16 GET "/users/me?id=$(sql "select id from users where role = 'ADMIN' limit 1")" "" "$CLIENT_TOKEN"
RESP_ID=$(jq -r '.id // empty' <<<"$BODY")
verifica "$( [ "$CODE" != "200" ] || [ "$RESP_ID" = "$CLIENT_ID" ] && echo 1 || echo 0)" "/users/me ignora el id ajeno y devuelve solo el perfil propio → $CODE $(jq -r '.firstName // empty' <<<"$BODY") $(mensaje)"
limitacion "solo existen dos roles (CLIENT y ADMIN); un ADMIN tiene todos los permisos de administración, sin separación más fina."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C10 · Cifrado de datos personales en reposo" \
  "AES-256-GCM a nivel aplicación para nombre, apellido y correo; índice ciego HMAC-SHA256 para buscar por correo; llaves con versión fuera de la base." \
  "Exposición de datos personales si alguien obtiene acceso a la base de datos o a un respaldo."

ataque "alguien con acceso directo a la base lee la fila de la usuaria"
sql "select \"firstNameEnc\", \"emailEnc\", \"emailHash\" from users where id = '$CLIENT_ID'" | tr '|' '\n' | while read -r v; do echo "  ${D}${v:0:72}…${N}"; done
ENC=$(sql "select \"firstNameEnc\" || \"emailEnc\" from users where id = '$CLIENT_ID'")
verifica "$(grep -q 'Lucía\|example.com' <<<"$ENC" && echo 0 || echo 1)" "en la base no aparece ni el nombre ni el correo en claro"
valido "la propia usuaria consulta su perfil: la API lo descifra con su llave"
CLIENT_TOKEN=$(login 198.51.100.18 "$CLIENT_EMAIL" "$CLIENT_PASSWORD")
req 198.51.100.18 GET /users/me "" "$CLIENT_TOKEN"
verifica "$( [ "$(jq -r .firstName <<<"$BODY")" = "Lucía" ] && echo 1 || echo 0)" "GET /users/me → $(jq -r '"\(.firstName) \(.lastName) <\(.email)>"' <<<"$BODY")"
valido "el ADMIN ve una cotización: en la base está cifrada y la API la descifra"
QID=$(sql "select id from quotes order by \"createdAt\" desc limit 1")
echo "  ${D}en la base: $(sql "select \"firstNameEnc\" from quotes where id = '$QID'" | cut -c1-60)…${N}"
req 198.51.100.15 GET "/admin/quotes/$QID" "" "$ADMIN_TOKEN"
verifica "$( [ "$CODE" = "200" ] && [ -n "$(jq -r '.firstName // empty' <<<"$BODY")" ] && echo 1 || echo 0)" "GET /admin/quotes/:id → $(jq -r '"\(.folio): \(.firstName) \(.lastName) <\(.email)>"' <<<"$BODY")"
echo "  ${D}(datos de demostración; las llaves están en el .env local y en Key Vault en producción, nunca en la base)${N}"
limitacion "si alguien obtiene la llave y la base a la vez, puede descifrar; por eso la llave vive en Key Vault con acceso solo para la API (C12)."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C24 · Precios calculados en el servidor" \
  "POST /quotes toma el precio de cada producto del catálogo; el DTO no acepta precios." \
  "Manipulación del precio de una cotización desde la app o con un script."

PRODUCT=$(curl -s "$API/products" | jq -c '.[0] | {id, name, price}')
PRICE=$(jq -r .price <<<"$PRODUCT")
QUOTE="{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"location\":\"Ensenada\",\"items\":[{\"productId\":\"$PID\",\"quantity\":2,\"price\":1}]}"
ataque "cotizar $(jq -r .name <<<"$PRODUCT") (\$$PRICE) mandando price: 1"
req 198.51.100.19 POST /quotes "$QUOTE"
espera 400 "cotización con price en el cuerpo"
valido "la misma cotización sin precio"
req 198.51.100.19 POST /quotes "${QUOTE/,\"price\":1/}"
espera 201 "cotización aceptada (folio $(jq -r .folio <<<"$BODY"))"
SUBTOTAL=$(jq -r .subtotal <<<"$BODY")
verifica "$(jq -n --arg s "$SUBTOTAL" --arg p "$PRICE" '($s|tonumber) == ($p|tonumber) * 2' | grep -q true && echo 1 || echo 0)" "subtotal = 2 × \$$PRICE del catálogo = \$$SUBTOTAL"
consola "[QuotesService] No se pudo enviar el correo ... (correo apagado en local; la cotización sí se guarda)"
limitacion "el endpoint anterior POST /mail/cart sigue existiendo y acepta precios del cliente; la app ya no lo usa y está pendiente retirarlo."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C9 · Bitácora de auditoría" \
  "Tabla audit_logs de solo inserción: cada consulta o cambio de datos de clientes por un ADMIN guarda quién, qué, cuándo y desde qué IP." \
  "Amenaza interna sin rastro de quién accedió a qué información."

valido "un ADMIN consulta cotizaciones y cambia el estado de una"
req 198.51.100.15 GET "/admin/quotes?pageSize=5" "" "$ADMIN_TOKEN"; espera 200 "lista de cotizaciones"
req 198.51.100.15 GET "/admin/quotes/$QID" "" "$ADMIN_TOKEN"; espera 200 "detalle de una cotización"
req 198.51.100.15 PATCH "/admin/quotes/$QID/status" '{"status":"SENT"}' "$ADMIN_TOKEN"; espera 200 "cambio de estado a SENT"
echo
echo "  ${B}Últimas entradas de audit_logs:${N}"
sql "select to_char(a.\"createdAt\", 'HH24:MI:SS'), a.action, coalesce(a.\"resourceId\", '-'), a.ip from audit_logs a order by a.\"createdAt\" desc limit 4" |
  while IFS='|' read -r t a r ip; do printf "  ${D}%s${N}  %-22s %-38s %s\n" "$t" "$a" "$r" "$ip"; done
ataque "un insider con la credencial de la API intenta borrar su rastro"
OUT=$(sql_app "update audit_logs set action = 'nada' where true")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "UPDATE audit_logs → ${OUT}"
OUT=$(sql_app "delete from audit_logs")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "DELETE FROM audit_logs → ${OUT}"
limitacion "solo se registran las peticiones exitosas (los intentos rechazados quedan en los logs de la API, no en la bitácora) y el dueño de la base (usuario de migraciones) sí podría modificarla."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C20 · Mínimo privilegio en la base de datos" \
  "La API usa baja_valle_app, que solo puede leer y escribir datos (DML); los cambios de estructura (DDL) solo los hace el job de migraciones." \
  "Que una inyección o una credencial filtrada permita borrar tablas o tomar control de la base."

valido "la credencial de la API lee datos con normalidad"
OUT=$(sql_app "select count(*) from products")
verifica "$( [[ $OUT =~ ^[0-9]+$ ]] && echo 1 || echo 0)" "SELECT count(*) FROM products → $OUT"
ataque "con la misma credencial (lo que obtendría una inyección exitosa) se intenta destruir la base"
OUT=$(sql_app "drop table products")
verifica "$(grep -q 'must be owner\|permission denied' <<<"$OUT" && echo 1 || echo 0)" "DROP TABLE products → ${OUT}"
OUT=$(sql_app "create table puerta_trasera (x int)")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "CREATE TABLE → ${OUT}"
OUT=$(sql_app "alter role baja_valle_app superuser")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "ALTER ROLE ... SUPERUSER → ${OUT}"
limitacion "en Azure el firewall de PostgreSQL admite cualquier servicio de Azure, no solo nuestra API (riesgo aceptado para no pagar una red privada)."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C13 · Prevención de fuga de secretos" \
  "Gitleaks en el pre-commit y en el CI de los tres repositorios, más secret scanning y push protection de GitHub." \
  "Publicar credenciales o llaves en el repositorio."

valido "un archivo sin secretos pasa la revisión"
mkdir -p "$TMP/limpio" "$TMP/repo"
printf 'export const API_URL = process.env.API_URL;\n' >"$TMP/limpio/config.ts"
gitleaks dir "$TMP/limpio" --no-banner >/dev/null 2>&1
verifica "$( [ $? -eq 0 ] && echo 1 || echo 0)" "gitleaks no encuentra nada y deja continuar"
ataque "un desarrollador está por subir un token de GitHub en el código"
printf 'const token = "ghp_%s";\n' "$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)" >"$TMP/repo/config.ts"
gitleaks dir "$TMP/repo" --no-banner --redact --verbose 2>&1 | grep -E 'RuleID|Line:|leaks found' | sed "s/^/  ${D}/;s/$/${N}/"
gitleaks dir "$TMP/repo" --no-banner >/dev/null 2>&1
verifica "$( [ $? -ne 0 ] && echo 1 || echo 0)" "gitleaks detecta el secreto y termina con error (el commit no se crea)"
limitacion "solo detecta patrones conocidos; un secreto con formato propio podría pasar, por eso además los secretos reales solo viven en Key Vault."

# ─────────────────────────────────────────────────────────────────────────────
echo
echo "${B}━━━ Controles pendientes o con evidencia fuera de este demo ━━━${N}"
cat <<EOF
  ${B}Se verifican con demo/evidencia.sh (Azure y GitHub, solo lectura):${N}
  C11 cifrado en tránsito · C12 Key Vault e identidades · C13 secret scanning de GitHub
  C16 detección de intrusos (resultados de Suricata) · C17/C18 análisis y dependencias en el CI
  C20 firewall de la base · C21 respaldos · C22 protección de la rama principal
  ${B}Pendientes:${N}
  C7  tokens en SecureStore: implementado, falta la prueba en un dispositivo físico
  C11 SMTP con STARTTLS que todavía no es obligatorio
  C16 Suricata probado en laboratorio, no desplegado en producción
  C18 vulnerabilidades altas abiertas en dependencias de la app
  C19 sin escaneo de malware de la imagen del contenedor
  C21 no se ha probado una restauración de respaldo
  C22 todavía no se exige aprobación de otra persona ni checks en verde para integrar
  C24 retirar el endpoint heredado POST /mail/cart
EOF

echo
echo "${B}━━━ Resultado ━━━${N}"
echo "  ${G}$PASS verificaciones correctas${N}, ${R}$FAIL fallidas${N}"
[ "$FAIL" -eq 0 ]
