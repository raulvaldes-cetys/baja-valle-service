import { Logger } from '@nestjs/common';
import { NestExpressApplication } from '@nestjs/platform-express';
import { Test } from '@nestjs/testing';
import { randomBytes } from 'node:crypto';
import request from 'supertest';
import { AppModule } from '../src/app.module';
import { PrismaService } from '../src/prisma/prisma.service';
import { configureApp } from '../src/setup-app';

jest.mock('nodemailer', () => ({
  createTransport: jest.fn().mockReturnValue({ sendMail: jest.fn() }),
}));

const PASSWORD = `Cosecha-${randomBytes(6).toString('hex')}`;

describe('Admin stats (e2e)', () => {
  let app: NestExpressApplication;
  let prisma: PrismaService;

  const http = () => request(app.getHttpServer());

  const register = async (email: string) =>
    (
      await http()
        .post('/auth/register')
        .send({
          firstName: 'Ana',
          lastName: 'García',
          email,
          password: PASSWORD,
        })
        .expect(201)
    ).body as { accessToken: string; user: { id: string } };

  beforeEach(async () => {
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);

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
    await prisma.session.deleteMany();
    await prisma.user.deleteMany();
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();
  });

  afterEach(async () => {
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();
    await app.close();
    jest.restoreAllMocks();
  });

  it('requires a session', async () => {
    await http().get('/admin/stats').expect(401);
  });

  it('forbids a CLIENT', async () => {
    const { accessToken } = await register('cliente@ejemplo.com');

    await http()
      .get('/admin/stats')
      .set({ Authorization: `Bearer ${accessToken}` })
      .expect(403);
  });

  it('returns the aggregates stored in the database to an ADMIN', async () => {
    const admin = await register('admin@ejemplo.com');
    await register('cliente1@ejemplo.com');
    await register('cliente2@ejemplo.com');
    await prisma.user.update({
      where: { id: admin.user.id },
      data: { role: 'ADMIN' },
    });
    const corchos = await prisma.category.create({ data: { name: 'Corchos' } });
    await prisma.category.create({ data: { name: 'Barricas' } });
    await prisma.product.createMany({
      data: [1, 2].map((n) => ({
        name: `Corcho ${n}`,
        description: 'Corcho natural',
        price: 10,
        categoryId: corchos.id,
      })),
    });

    const response = await http()
      .get('/admin/stats')
      .set({ Authorization: `Bearer ${admin.accessToken}` })
      .expect(200);

    expect(response.body).toMatchObject({
      users: { total: 3, admins: 1, clients: 2 },
      productsByCategory: [
        { category: 'Corchos', products: 2 },
        { category: 'Barricas', products: 0 },
      ],
    });
  });
});
