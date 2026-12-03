import {
  BadRequestException,
  ConflictException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { AuditService } from '../audit/audit.service';
import { EncryptionService } from '../common/crypto/encryption.service';
import { CONTACT_FIELD } from '../contact-requests/contact-request-fields';
import { QuoteStatus, Role } from '../generated/prisma/enums';
import { PrismaService } from '../prisma/prisma.service';
import { QUOTE_FIELD } from '../quotes/quote-fields';
import { UserProfile, UsersService } from '../users/users.service';
import { Page, PaginationDto } from './dto/pagination.dto';
import { QuotesQueryDto } from './dto/quotes-query.dto';

const WEEKS = 8;
const DAY_MS = 24 * 60 * 60 * 1000;
// Las semanas se cuentan en la hora local del negocio
const TIME_ZONE = 'America/Tijuana';

export interface AdminStats {
  users: { total: number; admins: number; clients: number };
  productsByCategory: { category: string; products: number }[];
  quotes: {
    total: number;
    totalAmount: number;
    byStatus: Record<QuoteStatus, number>;
    perWeek: { week: string; quotes: number; amount: number }[];
  };
  contactRequests: { total: number; last30Days: number };
}

const money = (value: { toString(): string } | null | undefined) =>
  value ? Number(value.toString()) : 0;

const paging = ({ page, pageSize }: PaginationDto) => ({
  skip: (page - 1) * pageSize,
  take: pageSize,
});

@Injectable()
export class AdminService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly encryption: EncryptionService,
    private readonly users: UsersService,
    private readonly audit: AuditService,
  ) {}

  // Solo agregados: nunca se leen ni se devuelven datos personales
  async getStats(): Promise<AdminStats> {
    const since = new Date(Date.now() - (WEEKS * 7 + 7) * DAY_MS);
    const [
      usersByRole,
      categories,
      quotesByStatus,
      quoteTotals,
      weekly,
      contactTotal,
      contactRecent,
    ] = await Promise.all([
      this.prisma.user.groupBy({ by: ['role'], _count: { _all: true } }),
      this.prisma.category.findMany({
        select: { name: true, _count: { select: { products: true } } },
        orderBy: { products: { _count: 'desc' } },
      }),
      this.prisma.quote.groupBy({ by: ['status'], _count: { _all: true } }),
      this.prisma.quote.aggregate({
        _count: { _all: true },
        _sum: { subtotal: true },
      }),
      this.prisma.$queryRaw<{ week: Date; quotes: bigint; amount: unknown }[]>`
        SELECT date_trunc('week', "createdAt" AT TIME ZONE 'UTC' AT TIME ZONE ${TIME_ZONE}) AS week,
               count(*) AS quotes,
               coalesce(sum("subtotal"), 0) AS amount
        FROM "quotes"
        WHERE "createdAt" >= ${since}
        GROUP BY 1`,
      this.prisma.contactRequest.count(),
      this.prisma.contactRequest.count({
        where: { createdAt: { gte: new Date(Date.now() - 30 * DAY_MS) } },
      }),
    ]);

    const countFor = (role: Role) =>
      usersByRole.find((group) => group.role === role)?._count._all ?? 0;
    const admins = countFor(Role.ADMIN);
    const clients = countFor(Role.CLIENT);

    const byStatus = Object.fromEntries(
      Object.values(QuoteStatus).map((status) => [
        status,
        quotesByStatus.find((group) => group.status === status)?._count._all ??
          0,
      ]),
    ) as Record<QuoteStatus, number>;

    return {
      users: { total: admins + clients, admins, clients },
      productsByCategory: categories.map((category) => ({
        category: category.name,
        products: category._count.products,
      })),
      quotes: {
        total: quoteTotals._count._all,
        totalAmount: money(quoteTotals._sum.subtotal),
        byStatus,
        perWeek: this.fillWeeks(weekly),
      },
      contactRequests: { total: contactTotal, last30Days: contactRecent },
    };
  }

  async listQuotes(query: QuotesQueryDto) {
    const where = query.status ? { status: query.status } : {};
    const [rows, total] = await Promise.all([
      this.prisma.quote.findMany({
        where,
        orderBy: { createdAt: 'desc' },
        ...paging(query),
        include: { _count: { select: { items: true } } },
      }),
      this.prisma.quote.count({ where }),
    ]);
    return this.page(
      query,
      total,
      rows.map((row) => ({
        id: row.id,
        folio: row.folio,
        status: row.status,
        ...this.quoteCustomer(row),
        subtotal: money(row.subtotal),
        items: row._count.items,
        userId: row.userId,
        createdAt: row.createdAt,
      })),
    );
  }

  async getQuote(id: string) {
    const quote = await this.prisma.quote.findUnique({
      where: { id },
      include: { items: { orderBy: { id: 'asc' } } },
    });
    if (!quote) {
      throw new NotFoundException('Cotización no encontrada');
    }
    return {
      id: quote.id,
      folio: quote.folio,
      status: quote.status,
      ...this.quoteCustomer(quote),
      subtotal: money(quote.subtotal),
      userId: quote.userId,
      createdAt: quote.createdAt,
      items: quote.items.map((item) => ({
        productId: item.productId?.toString() ?? null,
        name: item.productName,
        quantity: item.quantity,
        unitPrice: money(item.unitPrice),
        total: money(item.unitPrice) * item.quantity,
      })),
    };
  }

  async updateQuoteStatus(
    actorId: string,
    id: string,
    status: QuoteStatus,
    ip: string | null,
  ) {
    const current = await this.prisma.quote.findUnique({
      where: { id },
      select: { status: true },
    });
    if (!current) {
      throw new NotFoundException('Cotización no encontrada');
    }
    await this.prisma.quote.update({ where: { id }, data: { status } });
    await this.audit.record({
      actorId,
      action: 'quote.status.update',
      resource: 'quote',
      resourceId: id,
      ip,
      metadata: { from: current.status, to: status },
    });
    return { id, status };
  }

  async listContactRequests(query: PaginationDto) {
    const [rows, total] = await Promise.all([
      this.prisma.contactRequest.findMany({
        orderBy: { createdAt: 'desc' },
        ...paging(query),
      }),
      this.prisma.contactRequest.count(),
    ]);
    const dec = (value: string, field: string) =>
      this.encryption.decrypt(value, field);
    return this.page(
      query,
      total,
      rows.map((row) => ({
        id: row.id,
        firstName: dec(row.firstNameEnc, CONTACT_FIELD.firstName),
        lastName: dec(row.lastNameEnc, CONTACT_FIELD.lastName),
        email: dec(row.emailEnc, CONTACT_FIELD.email),
        message: dec(row.messageEnc, CONTACT_FIELD.message),
        userId: row.userId,
        createdAt: row.createdAt,
      })),
    );
  }

  async listUsers(query: PaginationDto): Promise<Page<UserProfile>> {
    const [rows, total] = await Promise.all([
      this.prisma.user.findMany({
        orderBy: { createdAt: 'desc' },
        ...paging(query),
      }),
      this.prisma.user.count(),
    ]);
    return this.page(
      query,
      total,
      rows.map((row) => this.users.toProfile(row)),
    );
  }

  async listAuditLogs(query: PaginationDto) {
    const [rows, total] = await Promise.all([
      this.prisma.auditLog.findMany({
        orderBy: { id: 'desc' },
        ...paging(query),
      }),
      this.prisma.auditLog.count(),
    ]);
    return this.page(
      query,
      total,
      rows.map((row) => ({
        id: row.id.toString(),
        actorId: row.actorId,
        action: row.action,
        resource: row.resource,
        resourceId: row.resourceId,
        ip: row.ip,
        metadata: row.metadata,
        createdAt: row.createdAt,
      })),
    );
  }

  async updateRole(
    actorId: string,
    targetId: string,
    role: Role,
    ip: string | null,
  ): Promise<UserProfile> {
    if (actorId === targetId) {
      throw new BadRequestException('No puedes cambiar tu propio rol');
    }

    const updated = await this.prisma.$transaction(async (tx) => {
      const target = await tx.user.findUnique({ where: { id: targetId } });
      if (!target) {
        throw new NotFoundException('Usuario no encontrado');
      }
      if (target.role === Role.ADMIN && role !== Role.ADMIN) {
        const admins = await tx.user.count({ where: { role: Role.ADMIN } });
        if (admins <= 1) {
          throw new ConflictException('No se puede quitar al último admin');
        }
      }
      const user = await tx.user.update({
        where: { id: targetId },
        data: { role },
      });
      return { user, from: target.role };
    });

    await this.audit.record({
      actorId,
      action: 'user.role.update',
      resource: 'user',
      resourceId: targetId,
      ip,
      metadata: { from: updated.from, to: role },
    });
    return this.users.toProfile(updated.user);
  }

  private quoteCustomer(row: {
    firstNameEnc: string;
    lastNameEnc: string;
    emailEnc: string;
    companyEnc: string | null;
    locationEnc: string;
  }) {
    const dec = (value: string, field: string) =>
      this.encryption.decrypt(value, field);
    return {
      firstName: dec(row.firstNameEnc, QUOTE_FIELD.firstName),
      lastName: dec(row.lastNameEnc, QUOTE_FIELD.lastName),
      email: dec(row.emailEnc, QUOTE_FIELD.email),
      company: row.companyEnc ? dec(row.companyEnc, QUOTE_FIELD.company) : null,
      location: dec(row.locationEnc, QUOTE_FIELD.location),
    };
  }

  private page<T>(query: PaginationDto, total: number, items: T[]): Page<T> {
    return { items, page: query.page, pageSize: query.pageSize, total };
  }

  private fillWeeks(
    rows: { week: Date; quotes: bigint; amount: unknown }[],
  ): AdminStats['quotes']['perWeek'] {
    const key = (date: Date) => date.toISOString().slice(0, 10);
    const byWeek = new Map(rows.map((row) => [key(row.week), row]));

    // Lunes de la semana actual en la zona del negocio
    const local = new Date(
      new Date().toLocaleString('en-US', { timeZone: TIME_ZONE }),
    );
    const monday = Date.UTC(
      local.getFullYear(),
      local.getMonth(),
      local.getDate() - ((local.getDay() + 6) % 7),
    );

    return Array.from({ length: WEEKS }, (_, index) => {
      const week = key(new Date(monday - (WEEKS - 1 - index) * 7 * DAY_MS));
      const row = byWeek.get(week);
      return {
        week,
        quotes: Number(row?.quotes ?? 0),
        amount: money(row?.amount as { toString(): string } | undefined),
      };
    });
  }
}
