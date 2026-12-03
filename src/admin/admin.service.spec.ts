import { BadRequestException, ConflictException } from '@nestjs/common';
import { Test, TestingModule } from '@nestjs/testing';
import { AuditService } from '../audit/audit.service';
import { EncryptionService } from '../common/crypto/encryption.service';
import { PrismaService } from '../prisma/prisma.service';
import { UsersService } from '../users/users.service';
import { AdminService } from './admin.service';

const mockPrismaService = {
  user: { groupBy: jest.fn() },
  category: { findMany: jest.fn() },
  quote: { groupBy: jest.fn(), aggregate: jest.fn() },
  contactRequest: { count: jest.fn() },
  $queryRaw: jest.fn(),
  $transaction: jest.fn(),
};

describe('AdminService', () => {
  let service: AdminService;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({
      providers: [
        AdminService,
        { provide: PrismaService, useValue: mockPrismaService },
        { provide: EncryptionService, useValue: {} },
        { provide: UsersService, useValue: {} },
        { provide: AuditService, useValue: { record: jest.fn() } },
      ],
    }).compile();

    service = module.get<AdminService>(AdminService);
    jest.clearAllMocks();
  });

  it('aggregates users, products, quotes and contact requests', async () => {
    mockPrismaService.user.groupBy.mockResolvedValue([
      { role: 'ADMIN', _count: { _all: 2 } },
      { role: 'CLIENT', _count: { _all: 5 } },
    ]);
    mockPrismaService.category.findMany.mockResolvedValue([
      { name: 'Corchos', _count: { products: 34 } },
    ]);
    mockPrismaService.quote.groupBy.mockResolvedValue([
      { status: 'PENDING', _count: { _all: 3 } },
      { status: 'ACCEPTED', _count: { _all: 1 } },
    ]);
    mockPrismaService.quote.aggregate.mockResolvedValue({
      _count: { _all: 4 },
      _sum: { subtotal: '1500.50' },
    });
    mockPrismaService.$queryRaw.mockResolvedValue([]);
    mockPrismaService.contactRequest.count
      .mockResolvedValueOnce(9)
      .mockResolvedValueOnce(2);

    const stats = await service.getStats();

    expect(stats).toMatchObject({
      users: { total: 7, admins: 2, clients: 5 },
      productsByCategory: [{ category: 'Corchos', products: 34 }],
      quotes: {
        total: 4,
        totalAmount: 1500.5,
        byStatus: { PENDING: 3, SENT: 0, ACCEPTED: 1, REJECTED: 0 },
      },
      contactRequests: { total: 9, last30Days: 2 },
    });
    expect(stats.quotes.perWeek).toHaveLength(8);
    expect(stats.quotes.perWeek.every((week) => week.quotes === 0)).toBe(true);
  });

  it('rejects an admin changing their own role', async () => {
    await expect(
      service.updateRole('u1', 'u1', 'CLIENT', null),
    ).rejects.toBeInstanceOf(BadRequestException);
    expect(mockPrismaService.$transaction).not.toHaveBeenCalled();
  });

  it('rejects demoting the last admin', async () => {
    const tx = {
      user: {
        findUnique: jest.fn().mockResolvedValue({ id: 'u2', role: 'ADMIN' }),
        count: jest.fn().mockResolvedValue(1),
        update: jest.fn(),
      },
    };
    mockPrismaService.$transaction.mockImplementation(
      (run: (client: typeof tx) => Promise<unknown>) => run(tx),
    );

    await expect(
      service.updateRole('u1', 'u2', 'CLIENT', null),
    ).rejects.toBeInstanceOf(ConflictException);
    expect(tx.user.update).not.toHaveBeenCalled();
  });
});
