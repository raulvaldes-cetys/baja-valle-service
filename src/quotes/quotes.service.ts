import { BadRequestException, Injectable, Logger } from '@nestjs/common';
import { randomBytes } from 'node:crypto';
import { EncryptionService } from '../common/crypto/encryption.service';
import { MailService } from '../mail/mail.service';
import { PrismaService } from '../prisma/prisma.service';
import { CreateQuoteDto } from './dto/create-quote.dto';
import { QUOTE_FIELD } from './quote-fields';

export interface CreatedQuote {
  folio: string;
  subtotal: number;
  items: {
    productId: string;
    name: string;
    quantity: number;
    unitPrice: number;
    total: number;
  }[];
}

const toCents = (amount: { toString(): string }) =>
  Math.round(Number(amount.toString()) * 100);

const newFolio = () => {
  const date = new Date().toISOString().slice(0, 10).replaceAll('-', '');
  return `COT-${date}-${randomBytes(3).toString('hex').toUpperCase()}`;
};

@Injectable()
export class QuotesService {
  private readonly logger = new Logger(QuotesService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly encryption: EncryptionService,
    private readonly mail: MailService,
  ) {}

  async create(dto: CreateQuoteDto, userId?: string): Promise<CreatedQuote> {
    const ids = [...new Set(dto.items.map((item) => BigInt(item.productId)))];
    const products = await this.prisma.product.findMany({
      where: { id: { in: ids } },
      select: { id: true, name: true, price: true },
    });
    if (products.length !== ids.length) {
      throw new BadRequestException('Uno o más productos no existen');
    }

    // Los precios siempre salen del catálogo, nunca del cliente
    const byId = new Map(products.map((product) => [product.id, product]));
    const lines = dto.items.map((item) => {
      const product = byId.get(BigInt(item.productId))!;
      const unitCents = toCents(product.price);
      return {
        product,
        quantity: item.quantity,
        unitCents,
        totalCents: unitCents * item.quantity,
      };
    });
    const subtotalCents = lines.reduce((sum, line) => sum + line.totalCents, 0);

    const enc = (value: string, field: string) =>
      this.encryption.encrypt(value, field);
    const quote = await this.prisma.quote.create({
      data: {
        folio: newFolio(),
        userId: userId ?? null,
        firstNameEnc: enc(dto.firstName, QUOTE_FIELD.firstName),
        lastNameEnc: enc(dto.lastName, QUOTE_FIELD.lastName),
        emailEnc: enc(dto.email, QUOTE_FIELD.email),
        companyEnc: dto.company ? enc(dto.company, QUOTE_FIELD.company) : null,
        locationEnc: enc(dto.location, QUOTE_FIELD.location),
        subtotal: subtotalCents / 100,
        items: {
          create: lines.map((line) => ({
            productId: line.product.id,
            productName: line.product.name,
            quantity: line.quantity,
            unitPrice: line.unitCents / 100,
          })),
        },
      },
    });

    // La cotización ya quedó guardada: si el correo falla, ventas la ve en el panel
    try {
      await this.mail.sendCart(
        {
          nombre: dto.firstName,
          apellido: dto.lastName,
          correo: dto.email,
          ubicacion: dto.location,
          items: lines.map((line) => ({
            nombre: line.product.name,
            cantidad: line.quantity,
            precio: line.unitCents / 100,
          })),
        },
        quote.folio,
      );
    } catch {
      this.logger.warn(`No se pudo enviar el correo de ${quote.folio}`);
    }

    return {
      folio: quote.folio,
      subtotal: subtotalCents / 100,
      items: lines.map((line) => ({
        productId: line.product.id.toString(),
        name: line.product.name,
        quantity: line.quantity,
        unitPrice: line.unitCents / 100,
        total: line.totalCents / 100,
      })),
    };
  }
}
