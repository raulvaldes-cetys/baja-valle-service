import { Body, Controller, Post } from '@nestjs/common';
import { OptionalUser, Public } from '../auth/auth.decorators';
import type { AuthUser } from '../auth/auth.types';
import { RateLimit } from '../common/rate-limit/rate-limit.policies';
import { ContactRequestsService } from './contact-requests.service';
import { CreateContactRequestDto } from './dto/create-contact-request.dto';

@Public()
@RateLimit('form')
@Controller('contact-requests')
export class ContactRequestsController {
  constructor(private readonly contactRequests: ContactRequestsService) {}

  @Post()
  create(
    @Body() dto: CreateContactRequestDto,
    @OptionalUser() user?: AuthUser,
  ) {
    return this.contactRequests.create(dto, user?.id);
  }
}
