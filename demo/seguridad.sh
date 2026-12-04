#!/usr/bin/env bash
# Demo de los controles de seguridad de la API contra un entorno LOCAL.
# Cada sección simula un comportamiento sospechoso y verifica cómo responde la API;
# en la consola de la API se ven los registros de lo que pasa por detrás.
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

seccion() {
  echo
  echo "${B}${C}━━━ $1 ━━━${N}"
  echo "${D}$2${N}"
  if [ "$PAUSA" = "1" ]; then read -r -p "${D}(Enter para continuar)${N} " _; fi
}

ataque() { echo; echo "${Y}▶ $1${N}"; }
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
  "Helmet agrega headers de seguridad, no se revela el framework y la documentación no se expone."

ataque "Reconocimiento: un atacante revisa los headers y busca la documentación de la API"
HEADERS=$(curl -s -D - -o /dev/null "$API/categories")
for h in content-security-policy x-frame-options x-content-type-options referrer-policy strict-transport-security; do
  verifica "$(grep -qi "^$h:" <<<"$HEADERS" && echo 1 || echo 0)" "header $h presente"
done
verifica "$(grep -qi '^x-powered-by:' <<<"$HEADERS" && echo 0 || echo 1)" "no se envía x-powered-by (no se revela que es Express)"
req 198.51.100.2 GET /docs
espera 404 "GET /docs (Swagger deshabilitado)"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C2 · Validación de entradas y límite de tamaño" \
  "Todo cuerpo se valida contra un DTO: campos desconocidos, tipos, longitudes y tamaño máximo."

ataque "Asignación masiva: registrarse mandando role: \"ADMIN\""
req 198.51.100.3 POST /auth/register "{\"firstName\":\"Mal\",\"lastName\":\"Actor\",\"email\":\"admin.falso.$RUN@example.com\",\"password\":\"Contrasena-larga-$RUN\",\"role\":\"ADMIN\"}"
espera 400 "registro con role ADMIN"
consola "[HTTP] POST /auth/register - 400 ... property role should not exist"

ataque "Cuerpo de 150 KB para consumir memoria"
head -c 153600 /dev/zero | tr '\0' 'a' | sed 's/.*/{"message":"&"}/' >"$TMP/grande.json"
CODE=$(curl -s -o "$TMP/body" -w '%{http_code}' -H 'Content-Type: application/json' -H 'X-Forwarded-For: 198.51.100.4' --data-binary @"$TMP/grande.json" "$API/contact-requests"); BODY=$(cat "$TMP/body")
espera 413 "cuerpo mayor a 100 KB"

ataque "Cotización con 51 productos y cantidades fuera de rango"
ITEMS=$(jq -cn '[range(51) | {productId: "1", quantity: 1}]')
req 198.51.100.5 POST /quotes "{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"location\":\"Ensenada\",\"items\":$ITEMS}"
espera 400 "51 artículos (máximo 50)"
req 198.51.100.5 POST /quotes "{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"location\":\"Ensenada\",\"items\":[{\"productId\":\"1\",\"quantity\":5000}]}"
espera 400 "cantidad 5000 (máximo 1000)"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C1 · Consultas parametrizadas (inyección SQL)" \
  "Prisma parametriza todas las consultas y la validación rechaza los payloads antes de llegar a la base."

ataque "Inyección SQL clásica en el login y en un id"
req 198.51.100.6 POST /auth/login "{\"email\":\"' OR '1'='1' --\",\"password\":\"x\"}"
espera 400 "login con email = ' OR '1'='1' --"
req 198.51.100.6 GET "/products/1%20OR%201=1"
espera 400 "GET /products/1 OR 1=1"
req 198.51.100.6 GET "/products/1;DROP%20TABLE%20products"
espera 400 "GET /products/1;DROP TABLE products"
verifica "$( [ "$(sql 'select count(*) from products')" -gt 0 ] && echo 1 || echo 0)" "la tabla products sigue intacta ($(sql 'select count(*) from products') productos)"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C4 · Almacenamiento seguro de contraseñas" \
  "Mínimo 10 caracteres, lista de contraseñas comunes y hash argon2id con sal aleatoria."

ataque "Registrarse con contraseñas débiles"
req 198.51.100.7 POST /auth/register "{\"firstName\":\"Ana\",\"lastName\":\"Débil\",\"email\":\"debil.$RUN@example.com\",\"password\":\"12345\"}"
espera 400 "contraseña de 5 caracteres"
req 198.51.100.7 POST /auth/register "{\"firstName\":\"Ana\",\"lastName\":\"Débil\",\"email\":\"debil.$RUN@example.com\",\"password\":\"password123\"}"
espera 400 "contraseña común (password123)"

ataque "Registro legítimo y lo que queda guardado en la base"
req 198.51.100.7 POST /auth/register "{\"firstName\":\"Lucía\",\"lastName\":\"Hernández\",\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
espera 201 "registro con contraseña robusta"
CLIENT_ID=$(jq -r '.user.id' <<<"$BODY")
HASH=$(sql "select \"passwordHash\" from users where id = '$CLIENT_ID'")
echo "  ${D}passwordHash en la base: ${HASH:0:60}…${N}"
verifica "$( [[ $HASH == \$argon2id\$* ]] && echo 1 || echo 0)" "la contraseña se guarda como hash argon2id, nunca en texto plano"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C10 · Cifrado de datos personales en reposo" \
  "Nombre, apellido y correo se cifran con AES-256-GCM; el correo se busca con un índice ciego HMAC."

ataque "Alguien con acceso a la base de datos lee la fila del usuario recién creado"
sql "select \"firstNameEnc\", \"emailEnc\", \"emailHash\" from users where id = '$CLIENT_ID'" | tr '|' '\n' | while read -r v; do echo "  ${D}${v:0:70}…${N}"; done
ENC=$(sql "select \"firstNameEnc\" || \"emailEnc\" from users where id = '$CLIENT_ID'")
verifica "$(grep -q 'Lucía\|example.com' <<<"$ENC" && echo 0 || echo 1)" "no aparece ni el nombre ni el correo en claro"
Q=$(sql "select \"firstNameEnc\" from quotes order by \"createdAt\" desc limit 1")
verifica "$( [[ $Q == v[0-9]*.* ]] && echo 1 || echo 0)" "las cotizaciones también guardan los datos del cliente cifrados (${Q:0:28}…)"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C5 · Protección del inicio de sesión" \
  "Mismo mensaje exista o no el correo, contador de intentos y bloqueo de 15 minutos tras 5 fallos."

ataque "Enumeración de usuarios: correo inexistente contra contraseña incorrecta"
req 198.51.100.8 POST /auth/login "{\"email\":\"no.existe.$RUN@example.com\",\"password\":\"Cualquier-cosa-1\"}"
NOEXISTE="$CODE $(mensaje)"
req 198.51.100.9 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"Incorrecta-000\"}"
EXISTE="$CODE $(mensaje)"
echo "  ${D}correo inexistente → $NOEXISTE${N}"
echo "  ${D}contraseña incorrecta → $EXISTE${N}"
verifica "$( [ "$NOEXISTE" = "$EXISTE" ] && echo 1 || echo 0)" "la respuesta es idéntica: no se puede saber qué correos existen"

ataque "Fuerza bruta distribuida: 4 intentos más desde IPs distintas (el rate limit por IP no basta)"
for i in 1 2 3 4; do
  req "203.0.113.$i" POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"Incorrecta-00$i\"}"
  espera 401 "intento $((i + 1)) desde 203.0.113.$i"
done
consola "[Auth] Login fallido (n/5) ... y [Auth] Cuenta bloqueada por 5 intentos fallidos"

ataque "El atacante por fin acierta la contraseña"
req 203.0.113.9 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
espera 401 "contraseña correcta con la cuenta bloqueada"
consola "[Auth] Login sobre cuenta bloqueada: usuario $CLIENT_ID"
LOCK=$(sql "select \"lockedUntil\" > now() from users where id = '$CLIENT_ID'")
verifica "$( [ "$LOCK" = "t" ] && echo 1 || echo 0)" "lockedUntil quedó 15 minutos en el futuro"
sql "update users set \"lockedUntil\" = null, \"failedLoginAttempts\" = 0 where id = '$CLIENT_ID'" >/dev/null
echo "  ${D}(el demo desbloquea la cuenta en la base para seguir con las siguientes secciones)${N}"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C3 · Rate limiting" \
  "Login y registro: 5 por minuto por cliente. Formularios: 3 por minuto. Global: 100 por minuto. Responde 429 con Retry-After."

ataque "Ráfaga de 7 logins desde la misma IP"
for i in 1 2 3 4 5 6 7; do
  req 192.0.2.77 POST /auth/login "{\"email\":\"rafaga.$RUN@example.com\",\"password\":\"Incorrecta-00$i\"}"
  if [ "$i" -le 5 ]; then espera 401 "intento $i"; else espera 429 "intento $i"; fi
done
RETRY=$(curl -s -D - -o /dev/null -H 'X-Forwarded-For: 192.0.2.77' -H 'Content-Type: application/json' -d '{"email":"x@example.com","password":"y"}' "$API/auth/login" | grep -i '^retry-after:' | tr -d '\r')
verifica "$( [ -n "$RETRY" ] && echo 1 || echo 0)" "la respuesta indica cuándo reintentar (${RETRY:-sin Retry-After})"
consola "[RateLimit] 429 POST /auth/login tracker=ip:192.0.2.77 limit=5/60s retryAfter=..."

# ─────────────────────────────────────────────────────────────────────────────
seccion "C6 · Gestión de sesiones" \
  "Access token JWT de 15 minutos y refresh token opaco que rota en cada uso; reutilizarlo revoca toda la familia."

ataque "Token alterado: se cambia la firma del JWT"
req 198.51.100.10 POST /auth/login "{\"email\":\"$CLIENT_EMAIL\",\"password\":\"$CLIENT_PASSWORD\"}"
ACCESS=$(jq -r .accessToken <<<"$BODY"); REFRESH1=$(jq -r .refreshToken <<<"$BODY")
req 198.51.100.10 GET /users/me "" "${ACCESS%?}x"
espera 401 "JWT con la firma modificada"
PAYLOAD=$(cut -d. -f2 <<<"$ACCESS" | tr '_-' '/+'); PAYLOAD=$(echo "$PAYLOAD$(printf '%*s' $(( (4 - ${#PAYLOAD} % 4) % 4 )) '' | tr ' ' '=')" | base64 -d 2>/dev/null)
FORJADO=$(jq -c '.role = "ADMIN"' <<<"$PAYLOAD" | base64 | tr -d '=\n' | tr '/+' '_-')
req 198.51.100.10 GET /admin/stats "" "$(cut -d. -f1 <<<"$ACCESS").$FORJADO.$(cut -d. -f3 <<<"$ACCESS")"
espera 401 "JWT con role cambiado a ADMIN (firma inválida)"

ataque "Robo del refresh token: la víctima lo usa y después el atacante reutiliza el viejo"
req 198.51.100.10 POST /auth/refresh "{\"refreshToken\":\"$REFRESH1\"}"
espera 200 "la víctima renueva su sesión (el token rota)"
REFRESH2=$(jq -r .refreshToken <<<"$BODY")
echo "  ${D}esperando 11 s (margen de gracia para renovaciones simultáneas)…${N}"; sleep 11
req 203.0.113.50 POST /auth/refresh "{\"refreshToken\":\"$REFRESH1\"}"
espera 401 "el atacante reutiliza el refresh token viejo"
consola "[Auth] Reutilización de refresh token: familia ... revocada"
req 198.51.100.10 POST /auth/refresh "{\"refreshToken\":\"$REFRESH2\"}"
espera 401 "el token nuevo también quedó revocado: toda la familia cae"

ataque "Cierre de sesión: el access token deja de servir de inmediato"
ACCESS=$(login 198.51.100.11 "$CLIENT_EMAIL" "$CLIENT_PASSWORD")
req 198.51.100.11 GET /users/me "" "$ACCESS"; espera 200 "antes del logout"
req 198.51.100.11 POST /auth/logout "" "$ACCESS"; espera 204 "logout"
req 198.51.100.11 GET /users/me "" "$ACCESS"; espera 401 "el mismo token después del logout"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C8 · Control de acceso por roles" \
  "Guard global que niega por defecto; las rutas de administrador exigen ADMIN, leído de la base en cada petición."

ataque "Sin sesión y con sesión de cliente contra rutas protegidas"
req 198.51.100.12 POST /products '{"name":"Producto pirata","price":1}'
espera 401 "crear un producto sin sesión"
CLIENT_TOKEN=$(login 198.51.100.13 "$CLIENT_EMAIL" "$CLIENT_PASSWORD")
req 198.51.100.13 GET /admin/stats "" "$CLIENT_TOKEN"
espera 403 "un CLIENT pide las estadísticas de administrador"
req 198.51.100.13 GET /admin/users "" "$CLIENT_TOKEN"
espera 403 "un CLIENT pide la lista de usuarios"
req 198.51.100.13 PATCH "/admin/users/$CLIENT_ID/role" '{"role":"ADMIN"}' "$CLIENT_TOKEN"
espera 403 "un CLIENT intenta hacerse ADMIN"
req 198.51.100.13 DELETE /products/1 "" "$CLIENT_TOKEN"
espera 403 "un CLIENT intenta borrar un producto"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C24 · Precios calculados en el servidor" \
  "La cotización toma el precio del catálogo; el cliente no puede mandar precios."

PRODUCT=$(curl -s "$API/products" | jq -c '.[0] | {id, name, price}')
PID=$(jq -r .id <<<"$PRODUCT"); PRICE=$(jq -r .price <<<"$PRODUCT")
ataque "Manipular el precio: cotizar $(jq -r .name <<<"$PRODUCT") (\$$PRICE) mandando price: 1"
QUOTE="{\"firstName\":\"Ana\",\"lastName\":\"López\",\"email\":\"ana.$RUN@example.com\",\"location\":\"Ensenada\",\"items\":[{\"productId\":\"$PID\",\"quantity\":2,\"price\":1}]}"
req 198.51.100.14 POST /quotes "$QUOTE"
espera 400 "cotización con price en el cuerpo"
req 198.51.100.14 POST /quotes "${QUOTE/,\"price\":1/}"
espera 201 "la misma cotización sin price"
SUBTOTAL=$(jq -r .subtotal <<<"$BODY")
verifica "$(jq -n --arg s "$SUBTOTAL" --arg p "$PRICE" '($s|tonumber) == ($p|tonumber) * 2' | grep -q true && echo 1 || echo 0)" "subtotal = 2 × \$$PRICE del catálogo = \$$SUBTOTAL (folio $(jq -r .folio <<<"$BODY"))"
consola "[QuotesService] No se pudo enviar el correo ... (en local el correo está apagado; la cotización sí se guarda)"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C9 · Bitácora de auditoría" \
  "Cada consulta de datos de clientes por un administrador queda registrada con quién, qué, cuándo y desde qué IP."

ataque "Un administrador consulta cotizaciones y cambia el estado de una"
ADMIN_TOKEN=$(login 198.51.100.15 "$DEMO_ADMIN_EMAIL" "$DEMO_ADMIN_PASSWORD")
[ -n "$ADMIN_TOKEN" ] || { echo "  ${R}No se pudo iniciar sesión con DEMO_ADMIN_EMAIL${N}"; exit 1; }
req 198.51.100.15 GET "/admin/quotes?pageSize=5" "" "$ADMIN_TOKEN"; espera 200 "lista de cotizaciones"
QID=$(jq -r '.items[0].id' <<<"$BODY")
req 198.51.100.15 GET "/admin/quotes/$QID" "" "$ADMIN_TOKEN"; espera 200 "detalle de una cotización (datos personales descifrados)"
req 198.51.100.15 PATCH "/admin/quotes/$QID/status" '{"status":"SENT"}' "$ADMIN_TOKEN"; espera 200 "cambio de estado a SENT"
req 198.51.100.15 GET "/admin/users?pageSize=5" "" "$ADMIN_TOKEN"; espera 200 "lista de usuarios"
echo
echo "  ${B}Últimas entradas de audit_logs:${N}"
sql "select to_char(a.\"createdAt\", 'HH24:MI:SS'), a.action, coalesce(a.\"resourceId\", '-'), a.ip from audit_logs a order by a.\"createdAt\" desc limit 5" |
  while IFS='|' read -r t a r ip; do printf "  ${D}%s${N}  %-22s %-38s %s\n" "$t" "$a" "$r" "$ip"; done

ataque "Un insider con la credencial de la API intenta borrar su rastro"
OUT=$(sql_app "update audit_logs set action = 'nada' where true")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "UPDATE audit_logs → ${OUT}"
OUT=$(sql_app "delete from audit_logs")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "DELETE FROM audit_logs → ${OUT}"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C20 · Mínimo privilegio en la base de datos" \
  "La API se conecta con baja_valle_app, que solo puede leer y escribir datos; no puede cambiar la estructura."

ataque "Con la credencial de la API (lo que obtendría una inyección exitosa) se intenta destruir la base"
OUT=$(sql_app "drop table products")
verifica "$(grep -q 'must be owner\|permission denied' <<<"$OUT" && echo 1 || echo 0)" "DROP TABLE products → ${OUT}"
OUT=$(sql_app "create table puerta_trasera (x int)")
verifica "$(grep -q 'permission denied' <<<"$OUT" && echo 1 || echo 0)" "CREATE TABLE → ${OUT}"
OUT=$(sql_app "alter role baja_valle_app superuser")
verifica "$(grep -q 'permission denied\|must be superuser\|Only roles with' <<<"$OUT" && echo 1 || echo 0)" "ALTER ROLE ... SUPERUSER → ${OUT}"

# ─────────────────────────────────────────────────────────────────────────────
seccion "C13 · Prevención de fuga de secretos" \
  "Gitleaks corre en el pre-commit y en el CI; GitHub además bloquea el push con secret scanning."

ataque "Un desarrollador está por subir un token de GitHub en el código"
mkdir -p "$TMP/repo"
printf 'const token = "ghp_%s";\n' "$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)" >"$TMP/repo/config.ts"
gitleaks dir "$TMP/repo" --no-banner --redact --verbose 2>&1 | grep -E 'RuleID|File:|Line:|leaks found' | sed "s/^/  ${D}/;s/$/${N}/"
gitleaks dir "$TMP/repo" --no-banner >/dev/null 2>&1
verifica "$( [ $? -ne 0 ] && echo 1 || echo 0)" "gitleaks detecta el secreto y termina con error (el commit no se crea)"

# ─────────────────────────────────────────────────────────────────────────────
echo
echo "${B}━━━ Resultado ━━━${N}"
echo "  ${G}$PASS verificaciones correctas${N}, ${R}$FAIL fallidas${N}"
[ "$FAIL" -eq 0 ]
