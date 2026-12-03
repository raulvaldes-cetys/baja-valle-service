import { Body, Controller, Post } from '@nestjs/common';
import { OptionalUser, Public } from '../auth/auth.decorators';
import type { AuthUser } from '../auth/auth.types';
import { RateLimit } from '../common/rate-limit/rate-limit.policies';
import { CreateQuoteDto } from './dto/create-quote.dto';
import { QuotesService } from './quotes.service';

@Public()
@RateLimit('form')
@Controller('quotes')
export class QuotesController {
  constructor(private readonly quotesService: QuotesService) {}

  @Post()
  create(@Body() dto: CreateQuoteDto, @OptionalUser() user?: AuthUser) {
    return this.quotesService.create(dto, user?.id);
  }
}
