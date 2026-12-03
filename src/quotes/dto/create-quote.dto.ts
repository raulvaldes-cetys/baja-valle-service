import { Transform, Type } from 'class-transformer';
import {
  ArrayMaxSize,
  ArrayMinSize,
  IsArray,
  IsEmail,
  IsInt,
  IsNotEmpty,
  IsOptional,
  IsString,
  Matches,
  Max,
  MaxLength,
  Min,
  ValidateNested,
} from 'class-validator';

export class QuoteItemDto {
  // Los ids de producto se serializan como texto (BigInt)
  @Transform(({ value }) =>
    typeof value === 'number' ? String(value) : (value as unknown),
  )
  @IsString()
  @Matches(/^[1-9]\d{0,17}$/, { message: 'productId no es válido' })
  productId: string;

  @IsInt()
  @Min(1)
  @Max(1000)
  quantity: number;
}

export class CreateQuoteDto {
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(50)
  @ValidateNested({ each: true })
  @Type(() => QuoteItemDto)
  items: QuoteItemDto[];

  @IsString()
  @IsNotEmpty()
  @MaxLength(80)
  firstName: string;

  @IsString()
  @IsNotEmpty()
  @MaxLength(80)
  lastName: string;

  @IsEmail()
  @MaxLength(254)
  email: string;

  @IsOptional()
  @IsString()
  @IsNotEmpty()
  @MaxLength(120)
  company?: string;

  @IsString()
  @IsNotEmpty()
  @MaxLength(120)
  location: string;
}
