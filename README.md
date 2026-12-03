# Baja Valle Service

API REST de Baja Valle: catálogo de productos y categorías, cuentas de usuario y envío de formularios de contacto y cotización por correo. En producción corre en Azure (ver [`infra/`](infra/README.md)).

**Stack:** NestJS 11 · Prisma 7 (PostgreSQL) · nodemailer · exceljs · pnpm · Terraform (Azure)

## Requisitos

- Node.js 24 (≥ 24.7, por `crypto.argon2`; con nvm: `nvm use`)
- pnpm (versión fijada en `packageManager`; con `corepack enable` se usa la correcta)
- Docker (Postgres local)
- [gitleaks](https://github.com/gitleaks/gitleaks#installing): **obligatorio**, el hook de pre-commit no deja hacer commit sin él
  - macOS: `brew install gitleaks`
  - Windows: `winget install gitleaks`

## Configuración local

```bash
corepack enable
pnpm install                # también instala el hook de pre-commit (husky)
cp .env.example .env        # apunta a la BD local; completa las variables MAIL_*
pnpm -s crypto:keys >> .env # genera ENCRYPTION_KEYS, BLIND_INDEX_KEY y JWT_ACCESS_SECRET
pnpm db:up                  # Postgres 17 en 127.0.0.1:5432
pnpm db:migrate             # migraciones + permisos y RLS (prisma/sql/grants.sql)
pnpm start:dev
```

- API: http://localhost:3000
- Documentación (Swagger): http://localhost:3000/docs (solo con `SWAGGER_ENABLED=true`, que viene en `.env.example`; apagada por defecto)

Si falta una variable de entorno o tiene un formato inválido, la API no arranca y muestra cuál es (ver `src/config/env.ts`).

## Scripts

| Script | Qué hace |
|---|---|
| `pnpm start:dev` | API en modo watch |
| `pnpm db:up` / `pnpm db:down` | Levanta / detiene el Postgres local |
| `pnpm db:migrate` | `prisma migrate deploy` + `pnpm db:grants` |
| `pnpm db:grants` | Aplica permisos de mínimo privilegio y RLS (idempotente) |
| `pnpm crypto:keys` | Genera llaves nuevas de cifrado, índice ciego y JWT |
| `pnpm crypto:reencrypt` | Re-cifra los datos personales con la versión más alta de `ENCRYPTION_KEYS` |
| `pnpm db:seed-admin` | Crea el primer admin (`SEED_ADMIN_EMAIL`, `SEED_ADMIN_PASSWORD`) o promueve a ADMIN un usuario existente |
| `pnpm db:seed-demo` | Carga clientes, cotizaciones y solicitudes de contacto de demostración (`SEED_DEMO_CONFIRM=si`); solo corre una vez por base de datos |
| `pnpm lint:check` / `pnpm typecheck` | Verificaciones sin modificar archivos (las mismas del CI) |
| `pnpm test` / `pnpm test:e2e` | Pruebas unitarias / end-to-end |
| `pnpm db:test:create` / `pnpm db:test:prepare` | Crea (una vez) y migra la BD `baja_valle_test`, que usan los e2e de auth |

## Infraestructura

La infraestructura de Azure (Terraform) está en [`infra/`](infra/README.md).

## Seguridad

### Base de datos: mínimo privilegio

| Rol | Variable | Permisos |
|---|---|---|
| `baja_valle_migrator` | `DIRECT_URL` | Dueño del esquema; solo para migraciones |
| `baja_valle_app` | `DATABASE_URL` | Solo `SELECT/INSERT/UPDATE/DELETE`; sin DDL ni acceso a `_prisma_migrations` |

Todas las tablas tienen **RLS** activado con una política solo para `baja_valle_app`.

Después de **cada** migración hay que correr `pnpm db:grants` (o usar `pnpm db:migrate`, que ya lo incluye).

En Azure, el rol de la app y los grants se crearon una vez con `prisma/sql/create-app-role.sql` y `pnpm db:grants`. Desde entonces, el job de migraciones aplica `grants.sql` después de cada `prisma migrate deploy` (ver [`infra/README.md`](infra/README.md)).

`prisma/sql/supabase-lockdown.sql` solo aplica a Supabase, que se usó antes de migrar a Azure: revoca los privilegios de los roles `anon` y `authenticated`, incluido `TRUNCATE`, que RLS no controla.

### Autenticación y roles

- **Roles:** invitado (sin sesión), `CLIENT` y `ADMIN`. Todas las rutas requieren sesión salvo las marcadas con `@Public()`; las de admin usan `@Roles(Role.ADMIN)`.
- **Registro:** siempre crea `CLIENT`. El primer admin se crea con `pnpm db:seed-admin`:
  ```bash
  read -s SEED_ADMIN_PASSWORD && export SEED_ADMIN_PASSWORD
  SEED_ADMIN_EMAIL=admin@ejemplo.com pnpm db:seed-admin
  ```
- **Contraseñas:** argon2id nativo de Node, mínimo 10 caracteres. Se rechazan las contraseñas comunes y las que contienen el correo.
- **Login:** respuesta genérica ante cualquier error. Bloqueo de 15 minutos tras 5 intentos fallidos.
- **Access token:** JWT HS256 de 15 minutos (`Authorization: Bearer`). Lleva el id de sesión, que se valida en cada petición, así que un logout corta el acceso de inmediato.
- **Refresh token:** opaco, de 7 días, guardado como SHA-256. Rota en cada `/auth/refresh`; si se reutiliza uno ya usado, se cierra toda la familia de sesiones.
- **Perfil (`/users/me`):** cambiar correo o contraseña y borrar la cuenta piden la contraseña actual. Cambiar la contraseña cierra las demás sesiones.

### Cifrado de datos personales

Los datos personales se cifran en la aplicación antes de guardarse (`src/common/crypto/encryption.service.ts`):

- **AES-256-GCM**, IV aleatorio por valor. Formato `v<versión>.<iv>.<tag>.<ciphertext>`.
- Cada valor se cifra ligado a su campo (por ejemplo `users.email`), así que no se puede mover a otra columna.
- Para buscar por igualdad (por ejemplo el correo) se guarda un **índice ciego** HMAC-SHA256 con una llave distinta (`BLIND_INDEX_KEY`).
- No se guardan datos de pago.

**Rotación de la llave de cifrado**
1. Agregar una versión nueva a `ENCRYPTION_KEYS` (`1:<llave>,2:<llave nueva>`). Se cifra siempre con la versión más alta, y las anteriores se siguen pudiendo descifrar.
2. `pnpm crypto:reencrypt`.
3. Quitar la versión anterior de `ENCRYPTION_KEYS`.

`BLIND_INDEX_KEY` no tiene versiones: cambiarla obliga a recalcular todos los índices.

### Políticas verificadas automáticamente

- **Secretos:** gitleaks en pre-commit y en CI. Los falsos positivos revisados van en `.gitleaksignore`.
- **SQL Injection:** ESLint prohíbe `$queryRawUnsafe` y `$executeRawUnsafe`. Para SQL crudo usa `` $queryRaw`...` `` con parámetros.
- **Dependencias:** `pnpm audit --audit-level high` en CI y Dependabot semanal. Las excepciones aceptadas están documentadas en `pnpm-workspace.yaml` (`auditConfig.ignoreGhsas`).
- **HTTP:** headers de seguridad (helmet), CORS solo para `CORS_ORIGINS`, límite de body de 100 kb y validación estricta de DTOs e ids.
- **Rate limiting:** 100 peticiones/min por IP en toda la API. Los formularios de contacto y cotización comparten un límite de 3/min y 20/día por cliente. Se responde 429 con `Retry-After` y cada bloqueo queda en el log. Los límites se ajustan con las variables `THROTTLE_*` (ver `src/config/env.ts`).
