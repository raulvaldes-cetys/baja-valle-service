import {
  CallHandler,
  ExecutionContext,
  Injectable,
  NestInterceptor,
} from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { concatMap, from, map, Observable } from 'rxjs';
import { AuthenticatedRequest } from '../auth/auth.types';
import { AUDIT_ACTION } from './audit.decorator';
import { AuditService } from './audit.service';

const idOf = (value: unknown): string | null => {
  const id = (value as { id?: unknown } | null)?.id;
  return typeof id === 'string' ||
    typeof id === 'number' ||
    typeof id === 'bigint'
    ? String(id)
    : null;
};

// Escribe la entrada solo si la petición termina bien; un error no deja rastro
@Injectable()
export class AuditInterceptor implements NestInterceptor {
  constructor(
    private readonly reflector: Reflector,
    private readonly audit: AuditService,
  ) {}

  intercept(context: ExecutionContext, next: CallHandler): Observable<unknown> {
    const action = this.reflector.get<string | undefined>(
      AUDIT_ACTION,
      context.getHandler(),
    );
    if (!action) {
      return next.handle();
    }

    const req = context.switchToHttp().getRequest<AuthenticatedRequest>();

    return next.handle().pipe(
      concatMap((body: unknown) =>
        from(
          this.audit.record({
            actorId: req.user?.id ?? null,
            action,
            resource: action.split('.')[0],
            resourceId: idOf(req.params) ?? idOf(body),
            ip: req.ip ?? null,
          }),
        ).pipe(map(() => body)),
      ),
    );
  }
}
