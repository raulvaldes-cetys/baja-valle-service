import { Injectable } from '@nestjs/common';
import { Role } from '../generated/prisma/enums';
import { PrismaService } from '../prisma/prisma.service';

export interface AdminStats {
  users: { total: number; admins: number; clients: number };
  productsByCategory: { category: string; products: number }[];
}

@Injectable()
export class AdminService {
  constructor(private readonly prisma: PrismaService) {}

  // Solo agregados: nunca se leen ni se devuelven datos personales
  async getStats(): Promise<AdminStats> {
    const [usersByRole, categories] = await Promise.all([
      this.prisma.user.groupBy({ by: ['role'], _count: { _all: true } }),
      this.prisma.category.findMany({
        select: { name: true, _count: { select: { products: true } } },
        orderBy: { products: { _count: 'desc' } },
      }),
    ]);

    const countFor = (role: Role) =>
      usersByRole.find((group) => group.role === role)?._count._all ?? 0;
    const admins = countFor(Role.ADMIN);
    const clients = countFor(Role.CLIENT);

    return {
      users: { total: admins + clients, admins, clients },
      productsByCategory: categories.map((category) => ({
        category: category.name,
        products: category._count.products,
      })),
    };
  }
}
