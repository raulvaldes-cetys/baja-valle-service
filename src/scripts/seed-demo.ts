import { NestFactory } from '@nestjs/core';
import { randomBytes } from 'node:crypto';
import { AppModule } from '../app.module';
import { PasswordService } from '../auth/password.service';
import { EncryptionService } from '../common/crypto/encryption.service';
import { CONTACT_FIELD } from '../contact-requests/contact-request-fields';
import { QuoteStatus } from '../generated/prisma/enums';
import { PrismaService } from '../prisma/prisma.service';
import { QUOTE_FIELD } from '../quotes/quote-fields';
import { UsersService } from '../users/users.service';

const DAY_MS = 24 * 60 * 60 * 1000;
const CLIENTS = 24;
const QUOTES = 72;
const CONTACTS = 22;
const MARKER_EMAIL = 'cliente.demo01@example.com';

const FIRST_NAMES = [
  'Ana',
  'Luis',
  'María',
  'Jorge',
  'Sofía',
  'Carlos',
  'Lucía',
  'Diego',
  'Valeria',
  'Andrés',
  'Fernanda',
  'Ricardo',
  'Paula',
  'Miguel',
  'Daniela',
  'Héctor',
  'Camila',
  'Raúl',
  'Elena',
  'Tomás',
];
const LAST_NAMES = [
  'García',
  'Martínez',
  'López',
  'Hernández',
  'González',
  'Pérez',
  'Ramírez',
  'Torres',
  'Flores',
  'Rivera',
  'Gómez',
  'Díaz',
  'Morales',
  'Ortiz',
  'Castillo',
  'Vargas',
];
const COMPANIES = [
  'Viñedos Santa Lucía',
  'Bodegas El Encino',
  'Casa Vinícola Los Robles',
  'Rancho La Cañada',
  'Vinícola Piedra Azul',
  'Cava del Arroyo',
  'Viñedo Tres Colinas',
  'Bodega Sol del Valle',
];
const LOCATIONS = [
  'Valle de Guadalupe',
  'Ensenada',
  'Tecate',
  'San Vicente',
  'Valle de Santo Tomás',
  'Ojos Negros',
  'Tijuana',
  'Mexicali',
];
const MESSAGES = [
  '¿Tienen disponibilidad de barricas de roble francés para la próxima vendimia?',
  'Me interesa una cotización de corchos naturales para 5,000 botellas.',
  '¿Hacen envíos a Valle de Santo Tomás? Necesito insumos para embotellado.',
  'Quisiera agendar una visita para conocer sus productos de filtración.',
  '¿Manejan precios de mayoreo para cápsulas y etiquetas?',
  'Necesito asesoría para elegir levaduras para un tinto joven.',
  '¿Cuál es el tiempo de entrega de los tanques de acero inoxidable?',
  'Buen día, ¿pueden enviarme su catálogo actualizado?',
];

const FALLBACK_CATALOG: Record<string, [string, number][]> = {
  Barricas: [
    ['Barrica de roble francés 225 L', 18500],
    ['Barrica de roble americano 225 L', 11200],
  ],
  Corchos: [
    ['Corcho natural 45 mm', 9.5],
    ['Corcho técnico 1+1', 4.2],
  ],
  Enología: [
    ['Levadura seleccionada 500 g', 890],
    ['Clarificante bentonita 1 kg', 310],
  ],
};

// PRNG con semilla fija: el mismo seed produce los mismos datos
let state = 20261203;
const random = () => {
  state = (state * 1103515245 + 12345) % 2 ** 31;
  return state / 2 ** 31;
};
const pick = <T>(list: T[]) => list[Math.floor(random() * list.length)];
const between = (min: number, max: number) =>
  min + Math.floor(random() * (max - min + 1));

function statusFor(ageDays: number): QuoteStatus {
  if (ageDays < 7)
    return random() < 0.75 ? QuoteStatus.PENDING : QuoteStatus.SENT;
  const roll = random();
  if (roll < 0.15) return QuoteStatus.PENDING;
  if (roll < 0.45) return QuoteStatus.SENT;
  if (roll < 0.8) return QuoteStatus.ACCEPTED;
  return QuoteStatus.REJECTED;
}

// Más cotizaciones en las semanas recientes
const ageInDays = (maxDays: number) =>
  Math.floor(maxDays * (1 - Math.sqrt(random())));

async function main() {
  if (process.env.SEED_DEMO_CONFIRM !== 'si') {
    throw new Error(
      'Define SEED_DEMO_CONFIRM=si para cargar los datos de demostración',
    );
  }

  const app = await NestFactory.createApplicationContext(AppModule, {
    logger: ['error', 'warn'],
  });
  try {
    const prisma = app.get(PrismaService);
    const users = app.get(UsersService);
    const encryption = app.get(EncryptionService);
    const passwords = app.get(PasswordService);

    if (await users.findByEmail(MARKER_EMAIL)) {
      console.log('Los datos de demostración ya existen; no se cambió nada');
      return;
    }

    if ((await prisma.product.count()) === 0) {
      for (const [name, products] of Object.entries(FALLBACK_CATALOG)) {
        await prisma.category.create({
          data: {
            name,
            products: {
              create: products.map(([productName, price]) => ({
                name: productName,
                description: productName,
                price,
              })),
            },
          },
        });
      }
    }
    const products = await prisma.product.findMany({
      select: { id: true, name: true, price: true },
    });

    // Contraseña aleatoria que no se guarda: las cuentas demo no inician sesión
    const passwordHash = await passwords.hash(
      randomBytes(24).toString('base64url'),
    );
    const clients: {
      id: string;
      firstName: string;
      lastName: string;
      email: string;
    }[] = [];
    for (let n = 1; n <= CLIENTS; n++) {
      const firstName = pick(FIRST_NAMES);
      const lastName = pick(LAST_NAMES);
      const email = `cliente.demo${String(n).padStart(2, '0')}@example.com`;
      const user = await users.create({
        email,
        firstName,
        lastName,
        passwordHash,
      });
      await prisma.user.update({
        where: { id: user.id },
        data: { createdAt: new Date(Date.now() - ageInDays(70) * DAY_MS) },
      });
      clients.push({ id: user.id, firstName, lastName, email });
    }

    const enc = (value: string, field: string) =>
      encryption.encrypt(value, field);
    for (let n = 0; n < QUOTES; n++) {
      const age = ageInDays(56);
      const createdAt = new Date(
        Date.now() - age * DAY_MS - between(0, 600) * 60_000,
      );
      const client = random() < 0.6 ? pick(clients) : null;
      const firstName = client?.firstName ?? pick(FIRST_NAMES);
      const lastName = client?.lastName ?? pick(LAST_NAMES);
      const email =
        client?.email ??
        `${firstName}.${lastName}${between(1, 99)}@example.com`
          .normalize('NFD')
          .replace(/[̀-ͯ]/g, '')
          .toLowerCase();

      const chosen = [...products]
        .sort(() => random() - 0.5)
        .slice(0, between(1, 4));
      const items = chosen.map((product) => {
        const price = Number(product.price.toString());
        const quantity =
          price > 1000
            ? between(1, 6)
            : price > 50
              ? between(2, 30)
              : between(100, 2000);
        return { product, quantity, unitCents: Math.round(price * 100) };
      });
      const subtotalCents = items.reduce(
        (sum, item) => sum + item.unitCents * item.quantity,
        0,
      );
      const date = createdAt.toISOString().slice(0, 10).replaceAll('-', '');

      await prisma.quote.create({
        data: {
          folio: `COT-${date}-${randomBytes(3).toString('hex').toUpperCase()}`,
          userId: client?.id ?? null,
          status: statusFor(age),
          firstNameEnc: enc(firstName, QUOTE_FIELD.firstName),
          lastNameEnc: enc(lastName, QUOTE_FIELD.lastName),
          emailEnc: enc(email, QUOTE_FIELD.email),
          companyEnc:
            random() < 0.8 ? enc(pick(COMPANIES), QUOTE_FIELD.company) : null,
          locationEnc: enc(pick(LOCATIONS), QUOTE_FIELD.location),
          subtotal: subtotalCents / 100,
          createdAt,
          items: {
            create: items.map((item) => ({
              productId: item.product.id,
              productName: item.product.name,
              quantity: item.quantity,
              unitPrice: item.unitCents / 100,
            })),
          },
        },
      });
    }

    for (let n = 0; n < CONTACTS; n++) {
      const client = random() < 0.4 ? pick(clients) : null;
      const firstName = client?.firstName ?? pick(FIRST_NAMES);
      const lastName = client?.lastName ?? pick(LAST_NAMES);
      await prisma.contactRequest.create({
        data: {
          userId: client?.id ?? null,
          firstNameEnc: enc(firstName, CONTACT_FIELD.firstName),
          lastNameEnc: enc(lastName, CONTACT_FIELD.lastName),
          emailEnc: enc(
            client?.email ?? `contacto${n + 1}@example.com`,
            CONTACT_FIELD.email,
          ),
          messageEnc: enc(pick(MESSAGES), CONTACT_FIELD.message),
          createdAt: new Date(Date.now() - ageInDays(45) * DAY_MS),
        },
      });
    }

    console.log(
      `Datos de demostración cargados: ${CLIENTS} clientes, ${QUOTES} cotizaciones, ${CONTACTS} solicitudes de contacto`,
    );
  } finally {
    await app.close();
  }
}

main().catch((error: Error) => {
  console.error(error.message);
  process.exit(1);
});
