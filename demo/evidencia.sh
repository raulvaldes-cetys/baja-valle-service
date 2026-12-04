#!/usr/bin/env bash
# Evidencia técnica de los controles que no se pueden demostrar contra la API local.
# Todo es de solo lectura: consulta producción, Azure (az) y GitHub (gh) y muestra con qué
# comando se obtuvo cada dato, sin imprimir valores de secretos.
#
# Uso: demo/evidencia.sh   (requiere az login y gh auth login con acceso al proyecto)

set -uo pipefail
export AZURE_CORE_ONLY_SHOW_ERRORS=true

RG=${RG:-rg-bajavalle-prod}
API_APP=${API_APP:-ca-bajavalle-api}
KV=${KV:-kv-bajavalle-7kao6}
PG=${PG:-psql-bajavalle-7kao6}
OWNER=${OWNER:-raulvaldes-cetys}
REPOS=${REPOS:-"baja-valle-service baja-valle-app baja-valle-web"}
IDS_DIR=${IDS_DIR:-$(dirname "$0")/../ids/resultados}

B=$'\033[1m'; D=$'\033[2m'; R=$'\033[31m'; G=$'\033[32m'; C=$'\033[36m'; N=$'\033[0m'

seccion() { echo; echo "${B}${C}━━━ $1 ━━━${N}"; }
como() { echo "  ${D}\$ $1${N}"; }
dato() { echo "  $1"; }

API_HOST=$(az containerapp show -g "$RG" -n "$API_APP" --query properties.configuration.ingress.fqdn -o tsv)
API="https://$API_HOST"
echo "${B}Evidencia de controles en producción${N} ${D}($API)${N}"

seccion "C11 · Cifrado en tránsito"
como "curl -sv $API/  (versión de TLS negociada)"
dato "$(curl -sv -o /dev/null "$API/" 2>&1 | grep -m1 -oE 'SSL connection using [^ ]+|TLSv1\.[0-9]+ / [A-Z0-9_-]+' )"
como "curl -s -o /dev/null -w '%{http_code} %{redirect_url}' http://$API_HOST/"
dato "http:// → $(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "http://$API_HOST/")"
como "curl -sI $API/categories | grep strict-transport-security"
dato "$(curl -sI "$API/categories" | grep -i '^strict-transport-security' | tr -d '\r')"
como "az postgres flexible-server parameter show -n require_secure_transport / ssl_min_protocol_version"
dato "PostgreSQL require_secure_transport=$(az postgres flexible-server parameter show -g "$RG" -s "$PG" -n require_secure_transport --query value -o tsv), TLS mínimo $(az postgres flexible-server parameter show -g "$RG" -s "$PG" -n ssl_min_protocol_version --query value -o tsv)"

seccion "C15, C2, C3 y C8 en producción (peticiones que no cambian nada)"
como "curl -sI $API/categories"
HEADERS=$(curl -sI "$API/categories" | tr -d '\r')
for h in content-security-policy x-frame-options x-content-type-options x-ratelimit-limit-global; do
  dato "$(grep -i "^$h:" <<<"$HEADERS" | cut -c1-90)"
done
dato "GET /docs → $(curl -s -o /dev/null -w '%{http_code}' "$API/docs") (Swagger apagado)"
dato "POST /products sin sesión → $(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"name":"x","price":1}' "$API/products")"
dato "POST /auth/register con role ADMIN → $(curl -s -w ' %{http_code}' -H 'Content-Type: application/json' -d '{"firstName":"a","lastName":"b","email":"evidencia@example.com","password":"Contrasena-larga-1","role":"ADMIN"}' "$API/auth/register" | jq -Rr 'split(" ") | "\(.[-1]) \((.[:-1] | join(" ") | fromjson? | .message) // "")"')"

seccion "C12 · Gestión de secretos e identidades de servicio"
como "az keyvault secret list --vault-name $KV --query '[].name'   (solo nombres)"
dato "$(az keyvault secret list --vault-name "$KV" --query '[].name' -o tsv | tr '\n' ' ')"
API_PRINCIPAL=$(az containerapp show -g "$RG" -n "$API_APP" --query 'identity.userAssignedIdentities.*.principalId | [0]' -o tsv)
como "az role assignment list --all --assignee <identidad de la API>"
az role assignment list --all --assignee "$API_PRINCIPAL" --query "[].[roleDefinitionName, scope]" -o tsv |
  while IFS=$'\t' read -r rol alcance; do dato "$rol → ${alcance##*/providers/Microsoft.}"; done
dato "${D}La API solo puede leer sus propios secretos, uno por uno, y bajar imágenes; no tiene acceso al resto de la suscripción.${N}"
como "az identity federated-credential list --identity-name id-bajavalle-github"
dato "OIDC: $(az identity federated-credential list -g "$RG" --identity-name id-bajavalle-github --query '[].subject' -o tsv | tr '\n' ' ')"
dato "${D}GitHub solo puede desplegar desde la rama principal de ese repositorio; no hay secretos de Azure guardados en GitHub.${N}"

seccion "C13 · Secret scanning y push protection de GitHub"
for r in $REPOS; do
  como "gh api repos/$OWNER/$r --jq .security_and_analysis"
  dato "$(gh api "repos/$OWNER/$r" --jq '"\(.name): secret scanning \(.security_and_analysis.secret_scanning.status), push protection \(.security_and_analysis.secret_scanning_push_protection.status)"')"
done

seccion "C16 · Detección de intrusos (prueba de laboratorio con Suricata)"
como "wc -l ids/resultados/*/fast.log"
dato "tráfico normal: $(wc -l <"$IDS_DIR/normal/fast.log" | tr -d ' ') alertas · tráfico sospechoso: $(wc -l <"$IDS_DIR/sospechosa/fast.log" | tr -d ' ') alertas"
sed -E 's/^[^[]*\[\*\*\] \[[0-9:]+\] ([^[]+)\[\*\*\].*/  • \1/' "$IDS_DIR/sospechosa/fast.log"
dato "${D}Se obtuvo con ids/prueba.sh: Suricata 7 captura el tráfico hacia la API local con las reglas de ids/local.rules.${N}"

seccion "C17 y C18 · Análisis en el CI y dependencias vulnerables"
for r in $REPOS; do
  BRANCH=$(gh api "repos/$OWNER/$r" --jq .default_branch)
  como "gh run list -R $OWNER/$r --branch $BRANCH --limit 1"
  dato "$(gh run list -R "$OWNER/$r" --branch "$BRANCH" --workflow ci.yml --limit 1 --json conclusion,displayTitle,createdAt --jq '.[0] | "\(.conclusion) · \(.createdAt[:10]) · \(.displayTitle)"' 2>/dev/null)"
  dato "Dependabot abiertas: $(gh api "repos/$OWNER/$r/dependabot/alerts?state=open&per_page=100" --jq '[.[].security_advisory.severity] | group_by(.) | map("\(.[0]) \(length)") | join(", ")' 2>/dev/null)"
done

seccion "C20 · Red de la base de datos"
como "az postgres flexible-server firewall-rule list"
az postgres flexible-server firewall-rule list -g "$RG" --server-name "$PG" --query "[].{n:name,ini:startIpAddress,fin:endIpAddress}" -o tsv | sed 's/^/  /'
dato "${D}AllowAzureServices (0.0.0.0) es el riesgo aceptado; la regla del administrador solo existe mientras dura una tarea.${N}"

seccion "C21 · Respaldos"
como "az postgres flexible-server show --query backup"
read -r DIAS DESDE GEO < <(az postgres flexible-server show -g "$RG" -n "$PG" --query '[backup.backupRetentionDays, backup.earliestRestoreDate, backup.geoRedundantBackup]' -o tsv | tr '\n' ' ')
dato "retención de $DIAS días, se puede restaurar desde ${DESDE:0:10}, respaldo geo-redundante: $GEO"
dato "${R}Pendiente:${N} todavía no se ha probado una restauración."

seccion "C22 · Protección de la rama principal"
for r in $REPOS; do
  ID=$(gh api "repos/$OWNER/$r/rulesets" --jq '.[0].id')
  como "gh api repos/$OWNER/$r/rulesets/$ID"
  dato "$(gh api "repos/$OWNER/$r/rulesets/$ID" --jq '"\(.name) (\(.enforcement)): \([.rules[].type] | join(", "))"')"
done
dato "${R}Pendiente:${N} no se exige aprobación de otra persona ni checks en verde, y el administrador puede saltarse la regla."
echo
