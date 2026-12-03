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

describe('Audit log (e2e)', () => {
  let app: NestExpressApplication;
  let prisma: PrismaService;
  let admin: { accessToken: string; user: { id: string } };

  const http = () => request(app.getHttpServer());
  const entriesBy = (actorId: string) =>
    prisma.auditLog.findMany({ where: { actorId } });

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

    admin = (
      await http()
        .post('/auth/register')
        .send({
          firstName: 'Ana',
          lastName: 'García',
          email: 'admin@ejemplo.com',
          password: PASSWORD,
        })
        .expect(201)
    ).body as typeof admin;
    await prisma.user.update({
      where: { id: admin.user.id },
      data: { role: 'ADMIN' },
    });
  });

  afterEach(async () => {
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();
    await app.close();
    jest.restoreAllMocks();
  });

  it('records exactly one entry for a successful catalog change', async () => {
    const response = await http()
      .post('/categories')
      .set({ Authorization: `Bearer ${admin.accessToken}` })
      .send({ name: 'Corchos' })
      .expect(201);
    const { id } = response.body as { id: number };

    const entries = await entriesBy(admin.user.id);
    expect(entries).toHaveLength(1);
    expect(entries[0]).toMatchObject({
      action: 'category.create',
      resource: 'category',
      resourceId: String(id),
      metadata: null,
    });
    expect(entries[0].ip).toBeTruthy();
  });

  it('records nothing when the request fails', async () => {
    await http()
      .post('/categories')
      .set({ Authorization: `Bearer ${admin.accessToken}` })
      .send({})
      .expect(400);
    await http()
      .delete('/categories/999999')
      .set({ Authorization: `Bearer ${admin.accessToken}` })
      .expect(404);

    expect(await entriesBy(admin.user.id)).toHaveLength(0);
  });

  it('does not let the application edit or delete entries', async () => {
    await http()
      .post('/categories')
      .set({ Authorization: `Bearer ${admin.accessToken}` })
      .send({ name: 'Barricas' })
      .expect(201);

    await expect(
      prisma.auditLog.updateMany({
        where: { actorId: admin.user.id },
        data: { action: 'tampered' },
      }),
    ).rejects.toThrow();
    await expect(
      prisma.auditLog.deleteMany({ where: { actorId: admin.user.id } }),
    ).rejects.toThrow();
    expect(await entriesBy(admin.user.id)).toHaveLength(1);
  });
});
