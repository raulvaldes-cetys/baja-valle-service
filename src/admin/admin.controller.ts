import {
  Body,
  Controller,
  Get,
  Ip,
  Param,
  ParseUUIDPipe,
  Patch,
  Query,
} from '@nestjs/common';
import { Audit } from '../audit/audit.decorator';
import { CurrentUser, Roles } from '../auth/auth.decorators';
import type { AuthUser } from '../auth/auth.types';
import { Role } from '../generated/prisma/enums';
import { AdminService } from './admin.service';
import { PaginationDto } from './dto/pagination.dto';
import { QuotesQueryDto } from './dto/quotes-query.dto';
import { UpdateQuoteStatusDto } from './dto/update-quote-status.dto';
import { UpdateRoleDto } from './dto/update-role.dto';

@Roles(Role.ADMIN)
@Controller('admin')
export class AdminController {
  constructor(private readonly adminService: AdminService) {}

  @Get('stats')
  getStats() {
    return this.adminService.getStats();
  }

  @Audit('quote.list')
  @Get('quotes')
  listQuotes(@Query() query: QuotesQueryDto) {
    return this.adminService.listQuotes(query);
  }

  @Audit('quote.read')
  @Get('quotes/:id')
  getQuote(@Param('id', ParseUUIDPipe) id: string) {
    return this.adminService.getQuote(id);
  }

  // Se audita en el servicio para guardar el estado anterior y el nuevo
  @Patch('quotes/:id/status')
  updateQuoteStatus(
    @CurrentUser() user: AuthUser,
    @Param('id', ParseUUIDPipe) id: string,
    @Body() dto: UpdateQuoteStatusDto,
    @Ip() ip: string,
  ) {
    return this.adminService.updateQuoteStatus(user.id, id, dto.status, ip);
  }

  @Audit('contact_request.list')
  @Get('contact-requests')
  listContactRequests(@Query() query: PaginationDto) {
    return this.adminService.listContactRequests(query);
  }

  @Audit('user.list')
  @Get('users')
  listUsers(@Query() query: PaginationDto) {
    return this.adminService.listUsers(query);
  }

  @Get('audit-logs')
  listAuditLogs(@Query() query: PaginationDto) {
    return this.adminService.listAuditLogs(query);
  }

  // Se audita en el servicio para guardar el rol anterior y el nuevo
  @Patch('users/:id/role')
  updateRole(
    @CurrentUser() user: AuthUser,
    @Param('id', ParseUUIDPipe) id: string,
    @Body() dto: UpdateRoleDto,
    @Ip() ip: string,
  ) {
    return this.adminService.updateRole(user.id, id, dto.role, ip);
  }
}
