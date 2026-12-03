import { Logger } from '@nestjs/common';
import { NestExpressApplication } from '@nestjs/platform-express';
import { Test } from '@nestjs/testing';
import { randomBytes } from 'node:crypto';
import request from 'supertest';
import { AppModule } from '../src/app.module';
import { PrismaService } from '../src/prisma/prisma.service';
import { configureApp } from '../src/setup-app';

jest.mock('nodemailer', () => ({
  createTransport: jest.fn().mockReturnValue({
    sendMail: jest.fn().mockResolvedValue({}),
  }),
}));

const PASSWORD = `Cosecha-${randomBytes(6).toString('hex')}`;

type Session = { accessToken: string; user: { id: string } };

describe('Admin records and roles (e2e)', () => {
  let app: NestExpressApplication;
  let prisma: PrismaService;
  let admin: Session;
  let client: Session;
  let lastOctet = 0;

  const http = () => request(app.getHttpServer());
  const as = (session: Session) => ({
    Authorization: `Bearer ${session.accessToken}`,
  });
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
    ).body as Session;
  const auditOf = (action: string) =>
    prisma.auditLog.findMany({
      where: { actorId: admin.user.id, action },
    });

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
    await prisma.quote.deleteMany();
    await prisma.contactRequest.deleteMany();
    await prisma.session.deleteMany();
    await prisma.user.deleteMany();
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();

    admin = await register('admin@ejemplo.com');
    client = await register('cliente@ejemplo.com');
    await prisma.user.update({
      where: { id: admin.user.id },
      data: { role: 'ADMIN' },
    });

    const category = await prisma.category.create({
      data: { name: 'Corchos' },
    });
    const product = await prisma.product.create({
      data: {
        name: 'Corcho natural',
        description: 'Corcho',
        price: 10,
        categoryId: category.id,
      },
    });
    for (const quantity of [3, 5]) {
      await http()
        .post('/quotes')
        .set('X-Forwarded-For', `198.51.100.${++lastOctet}`)
        .send({
          firstName: 'Luis',
          lastName: 'Pérez',
          email: 'luis@ejemplo.com',
          company: 'Viñedo Norte',
          location: 'Tecate',
          items: [{ productId: product.id.toString(), quantity }],
        })
        .expect(201);
    }
    await http()
      .post('/contact-requests')
      .set('X-Forwarded-For', `198.51.100.${++lastOctet}`)
      .send({
        firstName: 'Eva',
        lastName: 'Ruiz',
        email: 'eva@ejemplo.com',
        message: 'Hola',
      })
      .expect(201);
  });

  afterEach(async () => {
    await prisma.quote.deleteMany();
    await prisma.contactRequest.deleteMany();
    await prisma.product.deleteMany();
    await prisma.category.deleteMany();
    await app.close();
    jest.restoreAllMocks();
  });

  it('only lets an ADMIN read records', async () => {
    for (const path of [
      '/admin/quotes',
      '/admin/contact-requests',
      '/admin/users',
      '/admin/audit-logs',
    ]) {
      await http().get(path).expect(401);
      await http().get(path).set(as(client)).expect(403);
      await http().get(path).set(as(admin)).expect(200);
    }
  });

  it('returns the quote and contact aggregates in the stats', async () => {
    const response = await http()
      .get('/admin/stats')
      .set(as(admin))
      .expect(200);
    const body = response.body as {
      quotes: { perWeek: { quotes: number }[] };
    };

    expect(body).toMatchObject({
      quotes: {
        total: 2,
        totalAmount: 80,
        byStatus: { PENDING: 2, SENT: 0, ACCEPTED: 0, REJECTED: 0 },
      },
      contactRequests: { total: 1, last30Days: 1 },
    });
    const weeks = body.quotes.perWeek;
    expect(weeks).toHaveLength(8);
    expect(weeks[7].quotes).toBe(2);
  });

  it('lists quotes newest first, paginated and audited', async () => {
    const response = await http()
      .get('/admin/quotes?pageSize=1')
      .set(as(admin))
      .expect(200);

    expect(response.body).toMatchObject({
      page: 1,
      pageSize: 1,
      total: 2,
      items: [
        {
          firstName: 'Luis',
          company: 'Viñedo Norte',
          subtotal: 50,
          items: 1,
          status: 'PENDING',
        },
      ],
    });
    expect(await auditOf('quote.list')).toHaveLength(1);

    await http().get('/admin/quotes?pageSize=51').set(as(admin)).expect(400);
  });

  it('returns a quote detail and audits it', async () => {
    const quote = await prisma.quote.findFirstOrThrow();

    const response = await http()
      .get(`/admin/quotes/${quote.id}`)
      .set(as(admin))
      .expect(200);

    expect(response.body).toMatchObject({
      folio: quote.folio,
      email: 'luis@ejemplo.com',
      items: [{ name: 'Corcho natural', unitPrice: 10 }],
    });
    const entries = await auditOf('quote.read');
    expect(entries).toHaveLength(1);
    expect(entries[0].resourceId).toBe(quote.id);

    await http()
      .get('/admin/quotes/00000000-0000-4000-8000-000000000000')
      .set(as(admin))
      .expect(404);
  });

  it('filters quotes by status and updates the status with an audit entry', async () => {
    const quote = await prisma.quote.findFirstOrThrow();

    await http()
      .patch(`/admin/quotes/${quote.id}/status`)
      .set(as(client))
      .send({ status: 'ACCEPTED' })
      .expect(403);
    await http()
      .patch(`/admin/quotes/${quote.id}/status`)
      .set(as(admin))
      .send({ status: 'WON' })
      .expect(400);
    await http()
      .patch(`/admin/quotes/${quote.id}/status`)
      .set(as(admin))
      .send({ status: 'ACCEPTED' })
      .expect(200);

    const accepted = await http()
      .get('/admin/quotes?status=ACCEPTED')
      .set(as(admin))
      .expect(200);
    expect(accepted.body).toMatchObject({
      total: 1,
      items: [{ id: quote.id, status: 'ACCEPTED' }],
    });
    await http().get('/admin/quotes?status=WON').set(as(admin)).expect(400);

    const entries = await auditOf('quote.status.update');
    expect(entries).toHaveLength(1);
    expect(entries[0]).toMatchObject({
      resourceId: quote.id,
      metadata: { from: 'PENDING', to: 'ACCEPTED' },
    });
  });

  it('decrypts contact requests and users for the admin', async () => {
    const contacts = await http()
      .get('/admin/contact-requests')
      .set(as(admin))
      .expect(200);
    expect(contacts.body).toMatchObject({
      total: 1,
      items: [{ firstName: 'Eva', message: 'Hola' }],
    });

    const users = await http().get('/admin/users').set(as(admin)).expect(200);
    expect(users.body).toMatchObject({
      total: 2,
      items: [
        { email: 'cliente@ejemplo.com', role: 'CLIENT' },
        { role: 'ADMIN' },
      ],
    });
    expect(JSON.stringify(users.body)).not.toContain('passwordHash');

    expect(await auditOf('contact_request.list')).toHaveLength(1);
    expect(await auditOf('user.list')).toHaveLength(1);
  });

  describe('PATCH /admin/users/:id/role', () => {
    const changeRole = (session: Session, id: string, role: string) =>
      http().patch(`/admin/users/${id}/role`).set(as(session)).send({ role });

    it('promotes and demotes a user and audits each change', async () => {
      await changeRole(admin, client.user.id, 'ADMIN')
        .expect(200)
        .expect(({ body }) => expect(body).toMatchObject({ role: 'ADMIN' }));
      await changeRole(admin, client.user.id, 'CLIENT').expect(200);

      const entries = await prisma.auditLog.findMany({
        where: { action: 'user.role.update', actorId: admin.user.id },
        orderBy: { id: 'asc' },
      });
      expect(entries.map((entry) => entry.metadata)).toEqual([
        { from: 'CLIENT', to: 'ADMIN' },
        { from: 'ADMIN', to: 'CLIENT' },
      ]);
      expect(entries[0]).toMatchObject({
        actorId: admin.user.id,
        resourceId: client.user.id,
      });
    });

    it('rejects changing your own role', async () => {
      await changeRole(admin, admin.user.id, 'CLIENT').expect(400);
    });

    it('keeps at least one admin', async () => {
      await changeRole(admin, client.user.id, 'ADMIN').expect(200);
      await changeRole(client, admin.user.id, 'CLIENT').expect(200);

      // El único admin que queda no puede degradarse a sí mismo
      await changeRole(client, client.user.id, 'CLIENT').expect(400);
      expect(await prisma.user.count({ where: { role: 'ADMIN' } })).toBe(1);
    });

    it('rejects an invalid role', async () => {
      await changeRole(admin, client.user.id, 'ROOT').expect(400);
    });
  });
});
