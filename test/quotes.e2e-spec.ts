import { Logger } from '@nestjs/common';
import { NestExpressApplication } from '@nestjs/platform-express';
import { Test } from '@nestjs/testing';
import { randomBytes } from 'node:crypto';
import * as nodemailer from 'nodemailer';
import request from 'supertest';
import { AppModule } from '../src/app.module';
import { PrismaService } from '../src/prisma/prisma.service';
import { configureApp } from '../src/setup-app';

jest.mock('nodemailer', () => ({
  createTransport: jest.fn().mockReturnValue({ sendMail: jest.fn() }),
}));

const PASSWORD = `Cosecha-${randomBytes(6).toString('hex')}`;
const ENCRYPTED = /^v1\./;

describe('Quotes and contact requests (e2e)', () => {
  let app: NestExpressApplication;
  let prisma: PrismaService;
  let corcho: string;
  let barrica: string;
  const sendMail = jest.fn();

  const http = () => request(app.getHttpServer());
  // Cada envío desde otra IP para no topar con el límite del formulario
  let lastOctet = 0;
  const form = (path: string) =>
    http().post(path).set('X-Forwarded-For', `203.0.113.${++lastOctet}`);
  const register = async () =>
    (
      await http()
        .post('/auth/register')
        .send({
          firstName: customer.firstName,
          lastName: customer.lastName,
          email: customer.email,
          password: PASSWORD,
        })
        .expect(201)
    ).body as { accessToken: string; user: { id: string } };
  const customer = {
    firstName: 'Ana',
    lastName: 'García',
    email: 'ana@ejemplo.com',
    company: 'Viñedos del Valle',
    location: 'Ensenada',
  };

  beforeEach(async () => {
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    sendMail.mockReset().mockResolvedValue({});
    (nodemailer.createTransport as jest.Mock).mockReturnValue({ sendMail });

    const moduleFixture = await Test.createTestingModule({
      imports: [AppModule],
    }).compile();
    app = moduleFixture.createNestApplication<NestExpressApplication>();
    configureApp(app, {
      NODE_ENV: 'test',
      CORS_ORIGINS: [],
      SWAGGER_ENABLED: false,
    });
    await app.init();

    prisma = app.get(PrismaService);
    await prisma.quote.deleteMany();
    await prisma.contactRequest.deleteMany();
    await prisma.session.deleteMany();
    await prisma.user.deleteMany();
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();

    const category = await prisma.category.create({
      data: { name: 'Insumos' },
    });
    const created = await Promise.all(
      [
        ['Corcho natural', 12.5],
        ['Barrica de roble', 9800],
      ].map(([name, price]) =>
        prisma.product.create({
          data: {
            name: name as string,
            description: 'Producto',
            price: price as number,
            categoryId: category.id,
          },
        }),
      ),
    );
    [corcho, barrica] = created.map((product) => product.id.toString());
  });

  afterEach(async () => {
    await prisma.quote.deleteMany();
    await prisma.contactRequest.deleteMany();
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();
    await app.close();
    jest.restoreAllMocks();
  });

  describe('POST /quotes', () => {
    it('prices a guest quote from the catalog and stores it encrypted', async () => {
      const response = await form('/quotes')
        .send({
          ...customer,
          items: [
            { productId: corcho, quantity: 100, precio: 0.01 },
            { productId: Number(barrica), quantity: 2 },
          ],
        })
        .expect(400);
      expect(response.body).toMatchObject({ statusCode: 400 });

      const ok = await form('/quotes')
        .send({
          ...customer,
          items: [
            { productId: corcho, quantity: 100 },
            { productId: Number(barrica), quantity: 2 },
          ],
        })
        .expect(201);

      expect(ok.body).toMatchObject({
        folio: expect.stringMatching(/^COT-\d{8}-[0-9A-F]{6}$/) as string,
        subtotal: 20850,
        items: [
          { productId: corcho, unitPrice: 12.5, quantity: 100, total: 1250 },
          { productId: barrica, unitPrice: 9800, quantity: 2, total: 19600 },
        ],
      });

      const stored = await prisma.quote.findFirstOrThrow({
        include: { items: true },
      });
      expect(stored.userId).toBeNull();
      expect(stored.status).toBe('PENDING');
      expect(Number(stored.subtotal)).toBe(20850);
      for (const field of [
        stored.firstNameEnc,
        stored.lastNameEnc,
        stored.emailEnc,
        stored.companyEnc,
        stored.locationEnc,
      ]) {
        expect(field).toMatch(ENCRYPTED);
      }
      expect(stored.items.map((item) => Number(item.unitPrice))).toEqual([
        12.5, 9800,
      ]);
      expect(sendMail).toHaveBeenCalledTimes(1);
    });

    it('links the quote to the signed-in user', async () => {
      const { accessToken, user } = await register();

      await form('/quotes')
        .set({ Authorization: `Bearer ${accessToken}` })
        .send({ ...customer, items: [{ productId: corcho, quantity: 1 }] })
        .expect(201);

      const stored = await prisma.quote.findFirstOrThrow();
      expect(stored.userId).toBe(user.id);
    });

    it('rejects unknown products and invalid payloads', async () => {
      await form('/quotes')
        .send({ ...customer, items: [{ productId: '999999', quantity: 1 }] })
        .expect(400);
      await form('/quotes')
        .send({ ...customer, items: [] })
        .expect(400);
      await form('/quotes')
        .send({ ...customer, items: [{ productId: corcho, quantity: 1001 }] })
        .expect(400);
      await form('/quotes')
        .send({
          ...customer,
          email: 'no-es-correo',
          items: [{ productId: corcho, quantity: 1 }],
        })
        .expect(400);

      expect(await prisma.quote.count()).toBe(0);
    });

    it('keeps the quote when the email fails', async () => {
      sendMail.mockRejectedValue(new Error('smtp down'));

      await form('/quotes')
        .send({ ...customer, items: [{ productId: corcho, quantity: 1 }] })
        .expect(201);

      expect(await prisma.quote.count()).toBe(1);
    });
  });

  describe('POST /contact-requests', () => {
    const contact = {
      firstName: 'Luis',
      lastName: 'Pérez',
      email: 'luis@ejemplo.com',
      message: 'Quiero información de barricas',
    };

    it('stores a guest request encrypted and sends the email', async () => {
      await form('/contact-requests').send(contact).expect(201);

      const stored = await prisma.contactRequest.findFirstOrThrow();
      expect(stored.userId).toBeNull();
      expect(stored.messageEnc).toMatch(ENCRYPTED);
      expect(stored.emailEnc).toMatch(ENCRYPTED);
      expect(sendMail).toHaveBeenCalledTimes(1);
    });

    it('links the request to the signed-in user', async () => {
      const { accessToken, user } = await register();

      await form('/contact-requests')
        .set({ Authorization: `Bearer ${accessToken}` })
        .send(contact)
        .expect(201);

      expect((await prisma.contactRequest.findFirstOrThrow()).userId).toBe(
        user.id,
      );
    });

    it('rejects an invalid payload', async () => {
      await form('/contact-requests')
        .send({ ...contact, message: 'x'.repeat(2001) })
        .expect(400);
      expect(await prisma.contactRequest.count()).toBe(0);
    });
  });
});
