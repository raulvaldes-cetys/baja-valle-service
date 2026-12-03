import { Injectable, Logger } from '@nestjs/common';
import { EncryptionService } from '../common/crypto/encryption.service';
import { MailService } from '../mail/mail.service';
import { PrismaService } from '../prisma/prisma.service';
import { CONTACT_FIELD } from './contact-request-fields';
import { CreateContactRequestDto } from './dto/create-contact-request.dto';

@Injectable()
export class ContactRequestsService {
  private readonly logger = new Logger(ContactRequestsService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly encryption: EncryptionService,
    private readonly mail: MailService,
  ) {}

  async create(
    dto: CreateContactRequestDto,
    userId?: string,
  ): Promise<{ id: string }> {
    const enc = (value: string, field: string) =>
      this.encryption.encrypt(value, field);
    const { id } = await this.prisma.contactRequest.create({
      data: {
        userId: userId ?? null,
        firstNameEnc: enc(dto.firstName, CONTACT_FIELD.firstName),
        lastNameEnc: enc(dto.lastName, CONTACT_FIELD.lastName),
        emailEnc: enc(dto.email, CONTACT_FIELD.email),
        messageEnc: enc(dto.message, CONTACT_FIELD.message),
      },
      select: { id: true },
    });

    try {
      await this.mail.sendContact({
        nombre: dto.firstName,
        apellido: dto.lastName,
        correo: dto.email,
        mensaje: dto.message,
      });
    } catch {
      this.logger.warn(`No se pudo enviar el correo de contacto ${id}`);
    }

    return { id };
  }
}
