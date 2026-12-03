import { Test, TestingModule } from '@nestjs/testing';
import { PrismaService } from '../prisma/prisma.service';
import { AdminService } from './admin.service';

const mockPrismaService = {
  user: { groupBy: jest.fn() },
  category: { findMany: jest.fn() },
};

describe('AdminService', () => {
  let service: AdminService;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({
      providers: [
        AdminService,
        { provide: PrismaService, useValue: mockPrismaService },
      ],
    }).compile();

    service = module.get<AdminService>(AdminService);
    jest.clearAllMocks();
  });

  it('aggregates users per role and products per category', async () => {
    mockPrismaService.user.groupBy.mockResolvedValue([
      { role: 'ADMIN', _count: { _all: 2 } },
      { role: 'CLIENT', _count: { _all: 5 } },
    ]);
    mockPrismaService.category.findMany.mockResolvedValue([
      { name: 'Corchos', _count: { products: 34 } },
      { name: 'Barricas', _count: { products: 0 } },
    ]);

    await expect(service.getStats()).resolves.toEqual({
      users: { total: 7, admins: 2, clients: 5 },
      productsByCategory: [
        { category: 'Corchos', products: 34 },
        { category: 'Barricas', products: 0 },
      ],
    });
  });

  it('reports zero for roles without users', async () => {
    mockPrismaService.user.groupBy.mockResolvedValue([
      { role: 'ADMIN', _count: { _all: 1 } },
    ]);
    mockPrismaService.category.findMany.mockResolvedValue([]);

    await expect(service.getStats()).resolves.toEqual({
      users: { total: 1, admins: 1, clients: 0 },
      productsByCategory: [],
    });
  });
});
