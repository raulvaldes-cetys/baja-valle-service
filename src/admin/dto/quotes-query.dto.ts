import { IsEnum, IsOptional } from 'class-validator';
import { QuoteStatus } from '../../generated/prisma/enums';
import { PaginationDto } from './pagination.dto';

export class QuotesQueryDto extends PaginationDto {
  @IsOptional()
  @IsEnum(QuoteStatus)
  status?: QuoteStatus;
}
